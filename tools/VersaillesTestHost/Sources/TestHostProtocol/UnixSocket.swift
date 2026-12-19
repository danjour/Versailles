import Darwin
import Foundation

/// Low-level errors raised by Unix domain socket helpers.
public enum UnixSocketError: Error, CustomStringConvertible {
    case pathTooLong(String)
    case systemCallFailed(String, Int32)
    case peerRejected(uid: UInt32, expected: UInt32)
    case lineTooLong
    case closed

    public var description: String {
        switch self {
        case let .pathTooLong(path):
            return "Unix socket path exceeds sun_path limit: \(path)"
        case let .systemCallFailed(call, code):
            return "\(call) failed with errno \(code) (\(String(cString: strerror(code))))"
        case let .peerRejected(uid, expected):
            return "Rejected peer UID \(uid) (expected \(expected))."
        case .lineTooLong:
            return "NDJSON line exceeded maximum allowed size."
        case .closed:
            return "Socket closed."
        }
    }
}

/// Helper utilities for creating, connecting, reading, and writing NDJSON over `AF_UNIX` sockets.
public enum UnixSocket {
    public static func makeAddress(path: String) throws -> sockaddr_un {
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        let maxBytes = MemoryLayout.size(ofValue: addr.sun_path) - 1
        guard bytes.count <= maxBytes else {
            throw UnixSocketError.pathTooLong(path)
        }
        addr.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        withUnsafeMutablePointer(to: &addr.sun_path) { ptr in
            ptr.withMemoryRebound(to: UInt8.self, capacity: maxBytes + 1) { dst in
                for i in 0..<bytes.count {
                    dst[i] = bytes[i]
                }
                dst[bytes.count] = 0
            }
        }
        return addr
    }

    public static func createListener(at url: URL) throws -> Int32 {
        signal(SIGPIPE, SIG_IGN)

        let dir = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(
            at: dir,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        _ = chmod(dir.path, 0o700)

        // Remove stale socket file before binding.
        unlink(url.path)

        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else {
            throw UnixSocketError.systemCallFailed("socket", errno)
        }

        var noSigPipe: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))

        var addr = try makeAddress(path: url.path)
        let previousMask = umask(0o077)
        let bindResult = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                bind(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        umask(previousMask)

        guard bindResult == 0 else {
            let err = errno
            close(fd)
            throw UnixSocketError.systemCallFailed("bind", err)
        }
        _ = chmod(url.path, 0o600)

        guard listen(fd, 16) == 0 else {
            let err = errno
            close(fd)
            unlink(url.path)
            throw UnixSocketError.systemCallFailed("listen", err)
        }
        return fd
    }

    public static func connect(to url: URL) throws -> Int32 {
        signal(SIGPIPE, SIG_IGN)

        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else {
            throw UnixSocketError.systemCallFailed("socket", errno)
        }

        var noSigPipe: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))

        var addr = try makeAddress(path: url.path)
        let result = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.connect(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard result == 0 else {
            let err = errno
            close(fd)
            throw UnixSocketError.systemCallFailed("connect", err)
        }
        return fd
    }

    public static func verifyPeerUID(fd: Int32, expectedUID: UInt32 = getuid()) throws {
        var euid: uid_t = 0
        var egid: gid_t = 0
        guard getpeereid(fd, &euid, &egid) == 0 else {
            throw UnixSocketError.systemCallFailed("getpeereid", errno)
        }
        guard euid == expectedUID else {
            throw UnixSocketError.peerRejected(uid: euid, expected: expectedUID)
        }
    }

    public static func writeAll(fd: Int32, data: Data) -> Bool {
        data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return true }
            var offset = 0
            while offset < raw.count {
                let written = Darwin.send(fd, base.advanced(by: offset), raw.count - offset, 0)
                if written < 0 {
                    if errno == EINTR { continue }
                    return false
                }
                if written == 0 { return false }
                offset += written
            }
            return true
        }
    }

    @discardableResult
    public static func writeJSONLine<T: Encodable>(_ value: T, to fd: Int32) -> Bool {
        let encoder = JSONEncoder()
        guard var data = try? encoder.encode(value) else { return false }
        data.append(0x0A)
        return writeAll(fd: fd, data: data)
    }

    public static func readLine(fd: Int32, maxBytes: Int = TestHostPaths.maxRequestLineBytes) throws -> Data {
        var buffer = Data()
        buffer.reserveCapacity(1024)
        var byte: UInt8 = 0
        while true {
            let n = Darwin.recv(fd, &byte, 1, 0)
            if n < 0 {
                if errno == EINTR { continue }
                throw UnixSocketError.systemCallFailed("recv", errno)
            }
            if n == 0 {
                if buffer.isEmpty { throw UnixSocketError.closed }
                return buffer
            }
            if byte == 0x0A {
                return buffer
            }
            if buffer.count >= maxBytes {
                throw UnixSocketError.lineTooLong
            }
            buffer.append(byte)
        }
    }
}
