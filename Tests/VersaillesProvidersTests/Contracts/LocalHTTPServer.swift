import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// A tiny loopback HTTP server used only by transport tests. It has no TLS, virtual hosts,
/// or external network exposure; every listener is bound to 127.0.0.1 on an ephemeral port.
final class LocalHTTPServer: @unchecked Sendable {
    private struct SocketError: Error, CustomStringConvertible {
        var description: String
    }

    private static let streamType: Int32 = {
        #if canImport(Darwin)
        return SOCK_STREAM
        #else
        return Int32(SOCK_STREAM.rawValue)
        #endif
    }()

    private let listenSocket: Int32
    private let lock = NSLock()
    private var stopping = false
    private var writeFailureCount = 0
    private var acceptThread: Thread?
    let port: UInt16

    init() throws {
        let socketFD = socket(AF_INET, Self.streamType, 0)
        guard socketFD >= 0 else { throw SocketError(description: "socket() failed") }
        listenSocket = socketFD

        var yes: Int32 = 1
        _ = setsockopt(socketFD, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))

        var address = sockaddr_in()
        #if canImport(Darwin)
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        #endif
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = 0
        address.sin_addr = in_addr(s_addr: UInt32(0x7f00_0001).bigEndian)

        let bindResult = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { socketAddress in
                bind(socketFD, socketAddress, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bindResult == 0 else {
            close(socketFD)
            throw SocketError(description: "bind() failed")
        }
        guard listen(socketFD, 16) == 0 else {
            close(socketFD)
            throw SocketError(description: "listen() failed")
        }

        var boundAddress = sockaddr_in()
        var boundLength = socklen_t(MemoryLayout<sockaddr_in>.size)
        let nameResult = withUnsafeMutablePointer(to: &boundAddress) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { socketAddress in
                getsockname(socketFD, socketAddress, &boundLength)
            }
        }
        guard nameResult == 0 else {
            close(socketFD)
            throw SocketError(description: "getsockname() failed")
        }
        port = UInt16(bigEndian: boundAddress.sin_port)

        let thread = Thread { [self] in
            self.acceptLoop()
        }
        acceptThread = thread
        thread.start()
    }

    deinit {
        stop()
    }

    func url(_ path: String) -> URL {
        URL(string: "http://127.0.0.1:\(port)\(path)")!
    }

    var observedWriteFailures: Int {
        locked { writeFailureCount }
    }

    func stop() {
        let alreadyStopping = locked { () -> Bool in
            let current = stopping
            stopping = true
            return current
        }
        guard !alreadyStopping else { return }

        wakeListener()
        acceptThread?.cancel()
        if let thread = acceptThread {
            for _ in 0..<100 where thread.isExecuting {
                Thread.sleep(forTimeInterval: 0.001)
            }
        }
        close(listenSocket)
    }


    /// Connects once to the listener so a portable blocking `accept` can observe `stopping` and exit.
    private func wakeListener() {
        let wakeSocket = socket(AF_INET, Self.streamType, 0)
        guard wakeSocket >= 0 else { return }
        var address = sockaddr_in()
        #if canImport(Darwin)
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        #endif
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        address.sin_addr = in_addr(s_addr: UInt32(0x7f00_0001).bigEndian)
        _ = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { socketAddress in
                connect(wakeSocket, socketAddress, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        close(wakeSocket)
    }

    private func locked<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }

    private func isStopping() -> Bool {
        locked { stopping }
    }

    private func recordWriteFailure() {
        locked { writeFailureCount += 1 }
    }

    private func acceptLoop() {
        while !isStopping() {
            var clientAddress = sockaddr()
            var clientLength = socklen_t(MemoryLayout<sockaddr>.size)
            let client = accept(listenSocket, &clientAddress, &clientLength)
            guard client >= 0 else {
                if isStopping() { break }
                continue
            }
            handle(client)
            close(client)
        }
    }

    private func handle(_ client: Int32) {
        #if canImport(Darwin)
        var yes: Int32 = 1
        _ = setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout<Int32>.size))
        #endif
        guard let request = receiveRequest(from: client),
              let firstLine = request.components(separatedBy: "\r\n").first else { return }
        let parts = firstLine.split(separator: " ")
        let path = parts.count >= 2 ? String(parts[1]) : "/"

        if path.hasPrefix("/stream-endless") {
            sendEndlessStream(to: client)
        } else if path.hasPrefix("/stream") {
            sendFiniteStream(to: client)
        } else if path.hasPrefix("/teapot") {
            sendFixedResponse(status: 418, reason: "I'm a Teapot", body: "failure api_key=urlsessionsecretvalue123", to: client)
        } else {
            sendFixedResponse(status: 200, reason: "OK", body: "ok", to: client)
        }
    }

    private func receiveRequest(from client: Int32) -> String? {
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while data.count < 65_536 {
            let received = recv(client, &buffer, buffer.count, 0)
            guard received > 0 else { return nil }
            data.append(contentsOf: buffer[..<received])
            if String(data: data, encoding: .utf8)?.contains("\r\n\r\n") == true {
                break
            }
        }
        return String(data: data, encoding: .utf8)
    }

    private func sendFixedResponse(status: Int, reason: String, body: String, to client: Int32) {
        let response = "HTTP/1.1 \(status) \(reason)\r\nContent-Type: text/plain\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)"
        _ = sendAll(Data(response.utf8), to: client)
    }

    private func sendFiniteStream(to client: Int32) {
        guard sendHeaders(to: client) else { return }
        for text in ["data: one\n\n", "data: two\n\n"] {
            guard sendChunk(text, to: client) else {
                recordWriteFailure()
                return
            }
        }
        _ = sendAll(Data("0\r\n\r\n".utf8), to: client)
    }

    private func sendEndlessStream(to client: Int32) {
        guard sendHeaders(to: client) else { return }
        while !isStopping() {
            guard sendChunk("data: tick\n\n", to: client) else {
                recordWriteFailure()
                return
            }
            Thread.sleep(forTimeInterval: 0.01)
        }
    }

    private func sendHeaders(to client: Int32) -> Bool {
        let headers = "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nTransfer-Encoding: chunked\r\nConnection: close\r\n\r\n"
        return sendAll(Data(headers.utf8), to: client)
    }

    private func sendChunk(_ text: String, to client: Int32) -> Bool {
        let chunk = String(text.utf8.count, radix: 16) + "\r\n" + text + "\r\n"
        return sendAll(Data(chunk.utf8), to: client)
    }

    private func sendAll(_ data: Data, to client: Int32) -> Bool {
        data.withUnsafeBytes { rawBuffer in
            guard let baseAddress = rawBuffer.baseAddress else { return true }
            var offset = 0
            while offset < rawBuffer.count {
                #if canImport(Darwin)
                let flags: Int32 = 0
                #else
                let flags = Int32(MSG_NOSIGNAL)
                #endif
                let sent = send(client, baseAddress.advanced(by: offset), rawBuffer.count - offset, flags)
                guard sent > 0 else { return false }
                offset += sent
            }
            return true
        }
    }
}
