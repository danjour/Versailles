import Foundation
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesRuntime
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif os(Windows)
import WinSDK
#endif

// MARK: - SHA-256

/// SHA-256 of bytes (FIPS 180-4). There is no hash of bytes in the core, and PKCE and RS256 need one.
enum SHA256Hash {
    private static let k: [UInt32] = [
        0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
        0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
        0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
        0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
        0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
        0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
        0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
        0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
    ]

    static func hash(_ data: Data) -> Data {
        var h: [UInt32] = [0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a, 0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19]
        var message = [UInt8](data)
        let bitLength = UInt64(message.count) * 8
        message.append(0x80)
        while message.count % 64 != 56 { message.append(0) }
        for shift in stride(from: 56, through: 0, by: -8) { message.append(UInt8(truncatingIfNeeded: bitLength >> UInt64(shift))) }

        func rotateRight(_ value: UInt32, _ count: UInt32) -> UInt32 {
            (value >> count) | (value << (32 - count))
        }

        var w = [UInt32](repeating: 0, count: 64)
        for chunk in stride(from: 0, to: message.count, by: 64) {
            for index in 0..<16 {
                let at = chunk + index * 4
                w[index] = UInt32(message[at]) << 24 | UInt32(message[at + 1]) << 16 | UInt32(message[at + 2]) << 8 | UInt32(message[at + 3])
            }
            for index in 16..<64 {
                let s0 = rotateRight(w[index - 15], 7) ^ rotateRight(w[index - 15], 18) ^ (w[index - 15] >> 3)
                let s1 = rotateRight(w[index - 2], 17) ^ rotateRight(w[index - 2], 19) ^ (w[index - 2] >> 10)
                w[index] = w[index - 16] &+ s0 &+ w[index - 7] &+ s1
            }
            var (a, b, c, d, e, f, g, hh) = (h[0], h[1], h[2], h[3], h[4], h[5], h[6], h[7])
            for index in 0..<64 {
                let s1 = rotateRight(e, 6) ^ rotateRight(e, 11) ^ rotateRight(e, 25)
                let choice = (e & f) ^ (~e & g)
                let temp1 = hh &+ s1 &+ choice &+ k[index] &+ w[index]
                let s0 = rotateRight(a, 2) ^ rotateRight(a, 13) ^ rotateRight(a, 22)
                let majority = (a & b) ^ (a & c) ^ (b & c)
                let temp2 = s0 &+ majority
                (hh, g, f, e, d, c, b, a) = (g, f, e, d &+ temp1, c, b, a, temp1 &+ temp2)
            }
            h[0] &+= a; h[1] &+= b; h[2] &+= c; h[3] &+= d
            h[4] &+= e; h[5] &+= f; h[6] &+= g; h[7] &+= hh
        }

        var digest = Data(capacity: 32)
        for word in h {
            digest.append(UInt8(truncatingIfNeeded: word >> 24))
            digest.append(UInt8(truncatingIfNeeded: word >> 16))
            digest.append(UInt8(truncatingIfNeeded: word >> 8))
            digest.append(UInt8(truncatingIfNeeded: word))
        }
        return digest
    }
}

// MARK: - PKCE

enum PKCE {
    /// 256 random bits as 43 unreserved characters; serves as verifier, state and nonce.
    static func randomToken() -> Secret {
        var generator = SystemRandomNumberGenerator()
        var bytes = [UInt8](repeating: 0, count: 32)
        for index in bytes.indices { bytes[index] = UInt8.random(in: 0...255, using: &generator) }
        return Secret(base64URL(Data(bytes)))
    }

    /// RFC 7636 §4.2, method S256.
    static func challenge(for verifier: Secret) -> String {
        base64URL(SHA256Hash.hash(Data(verifier.reveal().utf8)))
    }

    private static func base64URL(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
}

// MARK: - RS256

/// RSASSA-PKCS1-v1_5 with SHA-256 (RS256) in Swift: Security.framework and CNG are not in the shared layer.
/// The operands are 2048-bit or larger big-endian integers in little-endian 32-bit limbs; modular
/// multiplication goes bit by bit, which is slow in principle and takes milliseconds at this size.
enum RS256Verifier {
    /// `DigestInfo` prefix of SHA-256, RFC 8017 §9.2.
    private static let digestInfo: [UInt8] = [
        0x30, 0x31, 0x30, 0x0d, 0x06, 0x09, 0x60, 0x86, 0x48, 0x01, 0x65, 0x03, 0x04, 0x02, 0x01, 0x05, 0x00, 0x04, 0x20,
    ]

    static func isValid(_ message: Data, _ signature: Data, _ key: ChatGPTSigningKey) -> Bool {
        let modulusBytes = [UInt8](key.modulus.drop { $0 == 0 }), exponentBytes = [UInt8](key.exponent.drop { $0 == 0 })
        let size = modulusBytes.count
        // 2048 bits: the RFC 7518 §3.3 minimum.
        guard size >= 256, !exponentBytes.isEmpty, signature.count == size else { return false }
        let width = (size + 3) / 4
        func padded(_ bigEndian: [UInt8]) -> [UInt32] {
            var limbs = Self.limbs(bigEndian)
            if limbs.count < width { limbs += [UInt32](repeating: 0, count: width - limbs.count) }
            return limbs
        }
        let n = padded(modulusBytes), s = padded([UInt8](signature))
        guard compare(s, n) < 0 else { return false }
        let em = bytes(power(s, limbs(exponentBytes), modulus: n), size: size)
        let info = digestInfo + [UInt8](SHA256Hash.hash(message))
        // `0x00 0x01` then at least eight `0xff`, `0x00`, then the digest.
        guard size >= info.count + 11, em[0] == 0x00, em[1] == 0x01 else { return false }
        let paddingEnd = size - info.count - 1
        guard paddingEnd >= 10, em[2..<paddingEnd].allSatisfy({ $0 == 0xff }), em[paddingEnd] == 0x00 else { return false }
        return em[(paddingEnd + 1)...].elementsEqual(info)
    }

    private static func limbs(_ bigEndian: [UInt8]) -> [UInt32] {
        var out = [UInt32](repeating: 0, count: max(1, (bigEndian.count + 3) / 4))
        for (index, byte) in bigEndian.reversed().enumerated() {
            out[index / 4] |= UInt32(byte) << UInt32((index % 4) * 8)
        }
        return out
    }

    private static func bytes(_ limbs: [UInt32], size: Int) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: size)
        for index in 0..<size {
            out[size - 1 - index] = UInt8(truncatingIfNeeded: limbs[index / 4] >> UInt32((index % 4) * 8))
        }
        return out
    }

    private static func compare(_ a: [UInt32], _ b: [UInt32]) -> Int {
        for index in stride(from: a.count - 1, through: 0, by: -1) where a[index] != b[index] {
            return a[index] < b[index] ? -1 : 1
        }
        return 0
    }

    private static func add(_ a: [UInt32], _ b: [UInt32]) -> (value: [UInt32], carry: Bool) {
        var out = [UInt32](repeating: 0, count: a.count), carry: UInt64 = 0
        for index in 0..<a.count {
            let sum = UInt64(a[index]) + UInt64(b[index]) + carry
            out[index] = UInt32(truncatingIfNeeded: sum)
            carry = sum >> 32
        }
        return (out, carry != 0)
    }

    private static func subtract(_ a: [UInt32], _ b: [UInt32]) -> [UInt32] {
        var out = [UInt32](repeating: 0, count: a.count), borrow: UInt32 = 0
        for index in 0..<a.count {
            let (difference, first) = a[index].subtractingReportingOverflow(b[index])
            let (result, second) = difference.subtractingReportingOverflow(borrow)
            out[index] = result
            borrow = first || second ? 1 : 0
        }
        return out
    }

    /// `a` and `b` are below `n`, so the sum is below `2n` and one subtraction is enough.
    private static func addMod(_ a: [UInt32], _ b: [UInt32], _ n: [UInt32]) -> [UInt32] {
        let sum = add(a, b)
        return sum.carry || compare(sum.value, n) >= 0 ? subtract(sum.value, n) : sum.value
    }

    private static func doubleMod(_ x: [UInt32], _ n: [UInt32]) -> [UInt32] {
        let sum = add(x, x)
        return sum.carry || compare(sum.value, n) >= 0 ? subtract(sum.value, n) : sum.value
    }

    private static func multiplyMod(_ a: [UInt32], _ b: [UInt32], _ n: [UInt32]) -> [UInt32] {
        var result = [UInt32](repeating: 0, count: n.count)
        for index in stride(from: b.count * 32 - 1, through: 0, by: -1) {
            result = doubleMod(result, n)
            if (b[index / 32] >> UInt32(index % 32)) & 1 == 1 { result = addMod(result, a, n) }
        }
        return result
    }

    private static func power(_ base: [UInt32], _ exponent: [UInt32], modulus: [UInt32]) -> [UInt32] {
        var result = [UInt32](repeating: 0, count: modulus.count), started = false
        result[0] = 1
        for index in stride(from: exponent.count * 32 - 1, through: 0, by: -1) {
            guard started || (exponent[index / 32] >> UInt32(index % 32)) & 1 == 1 else { continue }
            if started { result = multiplyMod(result, result, modulus) }
            if (exponent[index / 32] >> UInt32(index % 32)) & 1 == 1 {
                result = started ? multiplyMod(result, base, modulus) : (compare(base, modulus) < 0 ? base : subtract(base, modulus))
                started = true
            }
        }
        return result
    }
}

// MARK: - Loopback callback

/// A one-purpose HTTP listener on a free port of 127.0.0.1. Answers the sign-in callback and
/// refuses everything else, so another local page cannot end the sign-in.
final class LoopbackAuthListener: @unchecked Sendable {
    private static let maximumRequestBytes = 16_384

    private let path: String
    private let listenSocket: SocketFD
    private let lock = NSLock()
    private var stopping = false
    private var isExpected: (@Sendable ([URLQueryItem]) -> Bool)?
    /// The connections being served, so closing the listener unblocks them.
    private var clients: [Int: SocketFD] = [:]
    private let callbacks: AsyncStream<[URLQueryItem]>.Continuation
    private let replies: AsyncStream<[URLQueryItem]>
    private var acceptThread: Thread?
    let port: UInt16

    init(path: String) throws {
        self.path = path
        #if os(Windows)
        var wsaData = WSADATA()
        guard WSAStartup(0x0202, &wsaData) == 0 else { throw ChatGPTSignInError.callbackUnavailable }
        #endif
        let socketFD = socket(AF_INET, Self.streamType, 0)
        guard socketFD != Self.invalidFD else { throw ChatGPTSignInError.callbackUnavailable }
        #if os(Windows)
        // The port is ephemeral; without this another local process could bind it too and get the callback.
        // `SO_EXCLUSIVEADDRUSE` is `(int)(~SO_REUSEADDR)` in WinSock2.h; the macro itself is not importable.
        var exclusive: Int32 = 1
        let exclusiveAddressUse = ~Int32(SO_REUSEADDR)
        _ = withUnsafePointer(to: &exclusive) { pointer in
            pointer.withMemoryRebound(to: CChar.self, capacity: MemoryLayout<Int32>.size) { rebound in
                setsockopt(socketFD, SOL_SOCKET, exclusiveAddressUse, rebound, socklen_t(MemoryLayout<Int32>.size))
            }
        }
        #endif
        var address = Self.loopbackAddress(port: 0)
        let bound = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { socketAddress in
                bind(socketFD, socketAddress, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bound == 0, listen(socketFD, 8) == 0 else {
            closeFD(socketFD)
            throw ChatGPTSignInError.callbackUnavailable
        }
        var boundAddress = sockaddr_in(), length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let named = withUnsafeMutablePointer(to: &boundAddress) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { socketAddress in
                getsockname(socketFD, socketAddress, &length)
            }
        }
        guard named == 0 else {
            closeFD(socketFD)
            throw ChatGPTSignInError.callbackUnavailable
        }
        listenSocket = socketFD
        port = UInt16(bigEndian: boundAddress.sin_port)
        (replies, callbacks) = AsyncStream<[URLQueryItem]>.makeStream()
        let thread = Thread { [self] in self.acceptLoop() }
        acceptThread = thread
        thread.start()
    }

    deinit { close() }

    /// Where the browser comes back to, with the chosen port.
    var redirectURI: String { "http://127.0.0.1:\(port)\(path)" }

    /// What the callback has to satisfy to end the sign-in. Registered before the browser opens.
    func expect(_ isExpected: @escaping @Sendable ([URLQueryItem]) -> Bool) {
        locked { self.isExpected = isExpected }
    }

    /// The first callback that satisfied `expect`. Others got a refusal, and the wait goes on.
    /// Nil when the listener was closed or the wait was cancelled before one came.
    func waitForCallback() async -> [URLQueryItem]? {
        for await callback in replies {
            guard !Task.isCancelled else { return nil }
            return callback
        }
        return nil
    }

    /// Closes the port and every open connection.
    func close() {
        let alreadyStopping = locked { () -> Bool in
            let was = stopping
            stopping = true
            return was
        }
        guard !alreadyStopping else { return }
        wakeListener()
        let thread = acceptThread
        acceptThread = nil
        thread?.cancel()
        if let thread {
            for _ in 0..<100 where thread.isExecuting { Thread.sleep(forTimeInterval: 0.001) }
        }
        closeFD(listenSocket)
        // Unblock any connection still waiting for its request.
        let open = locked { () -> [SocketFD] in
            let all = Array(clients.values)
            clients.removeAll()
            return all
        }
        for client in open { closeFD(client) }
        callbacks.finish()
    }

    private func locked<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }

    private func wakeListener() {
        let wakeSocket = socket(AF_INET, Self.streamType, 0)
        guard wakeSocket != Self.invalidFD else { return }
        var address = Self.loopbackAddress(port: port.bigEndian)
        _ = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { socketAddress in
                connect(wakeSocket, socketAddress, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        closeFD(wakeSocket)
    }

    private func acceptLoop() {
        while !locked({ stopping }) {
            var clientAddress = sockaddr(), clientLength = socklen_t(MemoryLayout<sockaddr>.size)
            let client = accept(listenSocket, &clientAddress, &clientLength)
            guard client != Self.invalidFD else {
                if locked({ stopping }) { break }
                #if os(Windows)
                // A persistent accept failure must not spin this loop at 100% CPU.
                let wsaError = WSAGetLastError()
                if wsaError != 10004 && wsaError != 10035 { break }
                #endif
                continue
            }
            if locked({ stopping }) {
                closeFD(client)
                break
            }
            let key = Int(truncatingIfNeeded: client)
            locked { clients[key] = client }
            // One thread per connection: browsers open TCP preconnects that send nothing, and one
            // of those must not hold back the callback that arrives on the next connection.
            Thread { [weak self] in
                self?.handle(client)
                self?.finish(client, key: key)
            }.start()
        }
    }

    /// Closes the connection unless `close()` already did.
    private func finish(_ client: SocketFD, key: Int) {
        let owned = locked { clients.removeValue(forKey: key) != nil }
        if owned { closeFD(client) }
    }

    private func handle(_ client: SocketFD) {
        #if canImport(Darwin)
        var yes: Int32 = 1
        _ = setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout<Int32>.size))
        #endif
        guard let request = receiveRequest(from: client),
              let firstLine = request.components(separatedBy: "\r\n").first else { return }
        let parts = firstLine.split(separator: " ")
        guard parts.count == 3, parts[0] == "GET",
              // In a form-encoded query "+" is a space; an encoded plus arrives as %2B.
              let target = URLComponents(string: String(parts[1]).replacingOccurrences(of: "+", with: "%20")),
              target.path == path else {
            send(404, localizedText("Página não encontrada.", "Page not found."), to: client)
            return
        }
        let items = target.queryItems ?? []
        guard let expected = locked({ isExpected }), expected(items) else {
            send(400, localizedText("Este pedido de login não é válido.", "This sign-in request isn't valid."), to: client)
            return
        }
        send(200, localizedText("Tudo certo. Pode fechar esta página e voltar ao Versailles.", "All set. You can close this page and return to Versailles."), to: client)
        if !locked({ stopping }) { callbacks.yield(items) }
    }

    private func receiveRequest(from client: SocketFD) -> String? {
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while data.count < Self.maximumRequestBytes {
            let received = recvBytes(client, &buffer, buffer.count)
            guard received > 0 else { return nil }
            data.append(contentsOf: buffer[..<received])
            if data.range(of: Data("\r\n\r\n".utf8)) != nil { break }
        }
        return String(data: data, encoding: .utf8)
    }

    private func send(_ status: Int, _ text: String, to client: SocketFD) {
        let page = """
        <!doctype html><html lang="\(localizedText("pt-BR", "en"))"><meta charset="utf-8"><title>Versailles</title>\
        <body style="font:17px sans-serif;margin:20vh auto;max-width:28em;text-align:center">\
        <p>\(text)</p></body></html>
        """
        let reason = [200: "OK", 400: "Bad Request"][status] ?? "Not Found"
        let response = [
            "HTTP/1.1 \(status) \(reason)",
            "Content-Type: text/html; charset=utf-8",
            "Content-Length: \(page.utf8.count)",
            // The address carries the one-time code: keep it out of caches and referrers.
            "Cache-Control: no-store",
            "Referrer-Policy: no-referrer",
            "Connection: close",
        ].joined(separator: "\r\n") + "\r\n\r\n" + page
        _ = sendAll(Data(response.utf8), to: client)
    }

    private func sendAll(_ data: Data, to client: SocketFD) -> Bool {
        data.withUnsafeBytes { rawBuffer in
            guard let baseAddress = rawBuffer.baseAddress else { return true }
            var offset = 0
            while offset < data.count {
                #if os(Windows) || canImport(Darwin)
                let flags = Int32(0)
                #else
                let flags = Int32(MSG_NOSIGNAL)
                #endif
                let sent = sendBytes(client, baseAddress.advanced(by: offset), data.count - offset, flags)
                guard sent > 0 else { return false }
                offset += sent
            }
            return true
        }
    }

    private static let streamType: Int32 = {
        #if os(Windows) || canImport(Darwin)
        return SOCK_STREAM
        #else
        return Int32(SOCK_STREAM.rawValue)
        #endif
    }()

    private static let invalidFD: SocketFD = {
        #if os(Windows)
        return SocketFD.max
        #else
        return -1
        #endif
    }()

    private static func loopbackAddress(port: UInt16) -> sockaddr_in {
        var address = sockaddr_in()
        #if canImport(Darwin)
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        #endif
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port
        #if os(Windows)
        withUnsafeMutablePointer(to: &address.sin_addr) { pointer in
            pointer.withMemoryRebound(to: UInt32.self, capacity: 1) { $0.pointee = UInt32(0x7f00_0001).bigEndian }
        }
        #else
        address.sin_addr = in_addr(s_addr: UInt32(0x7f00_0001).bigEndian)
        #endif
        return address
    }
}

// MARK: - Sockets, where they differ

#if os(Windows)
private typealias SocketFD = SOCKET
private typealias socklen_t = Int32
private typealias sa_family_t = UInt16

private func closeFD(_ fd: SocketFD) { _ = closesocket(fd) }

private func recvBytes(_ fd: SocketFD, _ buffer: UnsafeMutablePointer<UInt8>, _ length: Int) -> Int {
    buffer.withMemoryRebound(to: CChar.self, capacity: length) { pointer in
        Int(recv(fd, pointer, Int32(length), 0))
    }
}

private func sendBytes(_ fd: SocketFD, _ pointer: UnsafeRawPointer, _ length: Int, _ flags: Int32) -> Int {
    pointer.withMemoryRebound(to: CChar.self, capacity: length) { rebound in
        Int(send(fd, rebound, Int32(length), flags))
    }
}
#else
private typealias SocketFD = Int32

private func closeFD(_ fd: SocketFD) { _ = Glibc.close(fd) }

private func recvBytes(_ fd: SocketFD, _ buffer: UnsafeMutablePointer<UInt8>, _ length: Int) -> Int {
    recv(fd, buffer, length, 0)
}

private func sendBytes(_ fd: SocketFD, _ pointer: UnsafeRawPointer, _ length: Int, _ flags: Int32) -> Int {
    send(fd, pointer, length, flags)
}
#endif

// MARK: - Flow

private enum LoginOutcome: Sendable {
    case callback([URLQueryItem]), timedOut, closed
}

/// Runs one ChatGPT sign-in: opens the loopback callback and the browser, waits for the callback,
/// and finishes the exchange. The port is closed before this returns or throws, whatever happened.
struct ChatGPTLoginFlow: Sendable {
    static let defaultTimeout: Duration = .seconds(300)

    private let signIn: ChatGPTSignIn
    private let timeout: Duration
    private let sleep: @Sendable (Duration) async throws -> Void
    private let openBrowser: @Sendable (URL) async -> Bool

    init(
        session: ChatGPTSession,
        transport: any HTTPTransport,
        timeout: Duration = ChatGPTLoginFlow.defaultTimeout,
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        openBrowser: @escaping @Sendable (URL) async -> Bool
    ) {
        signIn = ChatGPTSignIn(session: session, transport: transport, checkSignature: RS256Verifier.isValid)
        self.timeout = timeout
        self.sleep = sleep
        self.openBrowser = openBrowser
    }

    @discardableResult
    func signIn(newAccount: Bool = false) async throws -> ChatGPTAccountState {
        do {
            let (attempt, callback) = try await authorize(newAccount: newAccount)
            return try await signIn.finish(attempt, callback: callback)
        } catch {
            throw Task.isCancelled || error is CancellationError ? ChatGPTSignInError.cancelled : error
        }
    }

    private func authorize(newAccount: Bool) async throws -> (ChatGPTSignInAttempt, [URLQueryItem]) {
        let listener: LoopbackAuthListener
        do { listener = try LoopbackAuthListener(path: ChatGPTSignIn.callbackPath) } catch {
            throw ChatGPTSignInError.callbackUnavailable
        }
        do {
            let verifier = PKCE.randomToken()
            let attempt = try await signIn.prepare(
                redirectURI: listener.redirectURI,
                secrets: ChatGPTSignInSecrets(
                    state: PKCE.randomToken(), nonce: PKCE.randomToken(),
                    verifier: verifier, challenge: PKCE.challenge(for: verifier)
                ),
                newAccount: newAccount
            )
            listener.expect(attempt.accepts)
            guard await openBrowser(attempt.authorizationURL) else { throw ChatGPTSignInError.browserUnavailable }
            let timeout = self.timeout, sleep = self.sleep
            let outcome: LoginOutcome = await withTaskGroup(of: LoginOutcome.self) { group in
                group.addTask {
                    guard let callback = await listener.waitForCallback() else { return .closed }
                    return .callback(callback)
                }
                group.addTask {
                    do { try await sleep(timeout) } catch { return .closed }
                    return .timedOut
                }
                defer { group.cancelAll() }
                guard let first = await group.next() else { return .closed }
                // A wait that did not come: the listener ends, and with it the other task.
                if case .callback = first {} else { listener.close() }
                return first
            }
            listener.close()
            switch outcome {
            case let .callback(callback): return (attempt, callback)
            case .timedOut: throw ChatGPTSignInError.timedOut
            case .closed: throw ChatGPTSignInError.cancelled
            }
        } catch {
            listener.close()
            throw error
        }
    }
}

// MARK: - Account, as Settings uses it

/// The ChatGPT account: reads the saved one, signs in through the browser, signs out.
struct ChatGPTAccount: Sendable {
    private let session: ChatGPTSession
    private let transport: any HTTPTransport
    private let timeout: Duration
    private let openBrowser: @Sendable (URL) async -> Bool

    init(
        secretStore: any SecretStore,
        transport: any HTTPTransport,
        timeout: Duration = ChatGPTLoginFlow.defaultTimeout,
        openBrowser: @escaping @Sendable (URL) async -> Bool
    ) {
        session = ChatGPTSession(secretStore: secretStore, transport: transport)
        self.transport = transport
        self.timeout = timeout
        self.openBrowser = openBrowser
    }

    func state() async throws -> ChatGPTAccountState { try await session.account() }

    func signIn(newAccount: Bool = false) async throws -> ChatGPTAccountState {
        let flow = ChatGPTLoginFlow(session: session, transport: transport, timeout: timeout, openBrowser: openBrowser)
        return try await flow.signIn(newAccount: newAccount)
    }

    /// False when the local session is gone but ChatGPT did not confirm the end.
    func signOut() async throws -> Bool { try await session.signOut() }
}
