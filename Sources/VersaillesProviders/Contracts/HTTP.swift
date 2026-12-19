import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import VersaillesCore

/// A portable HTTP request independent of URLSession types.
public struct HTTPRequest: Hashable, Sendable, Codable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public var url: URL
    public var method: String
    public var headers: [String: String]
    public var body: Data?
    public var timeout: Duration?

    public init(
        url: URL,
        method: String = "GET",
        headers: [String: String] = [:],
        body: Data? = nil,
        timeout: Duration? = nil
    ) {
        self.url = url
        self.method = method.uppercased()
        self.headers = headers
        self.body = body
        self.timeout = timeout
    }

    private enum CodingKeys: String, CodingKey {
        case url
        case method
        case headers
        case body
        case timeout
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(url, forKey: .url)
        try container.encode(method, forKey: .method)
        try container.encode(HTTPSafeDescription.redactedHeaders(headers), forKey: .headers)
        try container.encodeIfPresent(body, forKey: .body)
        try container.encodeIfPresent(timeout, forKey: .timeout)
    }

    public var description: String { debugDescription }

    public var debugDescription: String {
        "HTTPRequest(method: \(method), url: \(HTTPSafeDescription.url(url)), headers: {\(HTTPSafeDescription.headers(headers))}, body: \(body?.count ?? 0) bytes)"
    }

    /// A mirror containing only redacted scalar values; the raw body is never reflected.
    public var customMirror: Mirror {
        let children: [(String, Any)] = [
            ("method", method),
            ("url", HTTPSafeDescription.url(url)),
            ("headers", HTTPSafeDescription.redactedHeaders(headers)),
            ("bodyByteCount", body?.count ?? 0),
        ]
        return Mirror(self, children: children, displayStyle: .struct)
    }
}

/// A portable HTTP response independent of URLSession types.
public struct HTTPResponse: Hashable, Sendable, Codable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public var statusCode: Int
    public var headers: [String: String]
    public var body: Data

    public init(statusCode: Int, headers: [String: String] = [:], body: Data = Data()) {
        self.statusCode = statusCode
        self.headers = headers
        self.body = body
    }

    public var description: String { debugDescription }

    public var debugDescription: String {
        "HTTPResponse(statusCode: \(statusCode), headers: {\(HTTPSafeDescription.headers(headers))}, body: \(body.count) bytes)"
    }

    /// A mirror containing only redacted scalar values; the raw body is never reflected.
    public var customMirror: Mirror {
        let children: [(String, Any)] = [
            ("statusCode", statusCode),
            ("headers", HTTPSafeDescription.redactedHeaders(headers)),
            ("bodyByteCount", body.count),
        ]
        return Mirror(self, children: children, displayStyle: .struct)
    }
}

/// Formats HTTP values without exposing credentials, secrets, or body bytes.
private enum HTTPSafeDescription {
    private static let sensitiveFragments = ["authorization", "key", "token", "secret", "password", "cookie"]

    static func url(_ url: URL) -> String {
        Redactor.redact(url.absoluteString)
    }

    static func headers(_ headers: [String: String]) -> String {
        headers.keys.sorted().map { key in
            "\(key): \(redactedHeaders(headers)[key] ?? "<redacted>")"
        }.joined(separator: ", ")
    }

    static func redactedHeaders(_ headers: [String: String]) -> [String: String] {
        var result: [String: String] = [:]
        for (name, value) in headers {
            let lowercasedName = name.lowercased()
            if sensitiveFragments.contains(where: { lowercasedName.contains($0) }) {
                result[name] = "<redacted>"
            } else {
                result[name] = Redactor.redact(value)
            }
        }
        return result
    }
}

/// A transport abstraction that makes provider implementations testable without network access.
public protocol HTTPTransport: Sendable {
    /// Sends one request and returns the complete response.
    func send(_ request: HTTPRequest) async throws -> HTTPResponse
    /// Streams response bytes, suitable for server-sent events.
    func stream(_ request: HTTPRequest) -> AsyncThrowingStream<Data, Error>
}

/// A URLSession-backed transport that reuses one session so HTTP/2 connections can stay warm.
public final class URLSessionTransport: HTTPTransport, @unchecked Sendable {
    private let session: URLSession
    private let streamDelegate: HTTPStreamDelegate

    public init(configuration: URLSessionConfiguration = .default) {
        let delegate = HTTPStreamDelegate()
        self.streamDelegate = delegate
        self.session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
    }

    public func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        let urlRequest = makeURLRequest(request)
        let (data, response) = try await session.data(for: urlRequest)
        guard let httpResponse = response as? HTTPURLResponse else {
            throw VersaillesError.network("Response was not HTTP")
        }
        return HTTPResponse(
            statusCode: httpResponse.statusCode,
            headers: Self.headers(from: httpResponse),
            body: data
        )
    }

    public func stream(_ request: HTTPRequest) -> AsyncThrowingStream<Data, Error> {
        AsyncThrowingStream<Data, Error> { continuation in
            let task = self.session.dataTask(with: self.makeURLRequest(request))
            self.streamDelegate.register(continuation, for: task.taskIdentifier)
            continuation.onTermination = { _ in
                task.cancel()
                self.streamDelegate.unregister(task.taskIdentifier)
            }
            task.resume()
        }
    }

    private func makeURLRequest(_ request: HTTPRequest) -> URLRequest {
        var urlRequest = URLRequest(url: request.url)
        urlRequest.httpMethod = request.method
        urlRequest.httpBody = request.body
        if let timeout = request.timeout {
            urlRequest.timeoutInterval = Self.timeInterval(timeout)
        }
        for (name, value) in request.headers {
            urlRequest.setValue(value, forHTTPHeaderField: name)
        }
        return urlRequest
    }

    private static func headers(from response: HTTPURLResponse) -> [String: String] {
        var result: [String: String] = [:]
        for (key, value) in response.allHeaderFields {
            result[String(describing: key)] = String(describing: value)
        }
        return result
    }

    private static func timeInterval(_ duration: Duration) -> TimeInterval {
        let components = duration.components
        return Double(components.seconds) + Double(components.attoseconds) / 1_000_000_000_000_000_000
    }
}

/// Multiplexes URLSession data-task callbacks into independent async streams.
final class HTTPStreamDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private struct Lane {
        var continuation: AsyncThrowingStream<Data, Error>.Continuation
        var errorBody = Data()
    }

    private let lock = NSLock()
    private var lanes: [Int: Lane] = [:]

    func register(_ continuation: AsyncThrowingStream<Data, Error>.Continuation, for taskIdentifier: Int) {
        lock.lock()
        lanes[taskIdentifier] = Lane(continuation: continuation)
        lock.unlock()
    }

    func unregister(_ taskIdentifier: Int) {
        lock.lock()
        lanes.removeValue(forKey: taskIdentifier)
        lock.unlock()
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        lock.lock()
        guard var lane = lanes[dataTask.taskIdentifier] else {
            lock.unlock()
            return
        }

        let statusCode = (dataTask.response as? HTTPURLResponse)?.statusCode
        if let statusCode, !(200..<300).contains(statusCode) {
            let remainingCapacity = max(0, 4096 - lane.errorBody.count)
            if remainingCapacity > 0 {
                lane.errorBody.append(data.prefix(remainingCapacity))
            }
            lanes[dataTask.taskIdentifier] = lane
            lock.unlock()
            return
        }
        lanes[dataTask.taskIdentifier] = lane
        let continuation = lane.continuation
        lock.unlock()

        continuation.yield(data)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        lock.lock()
        guard let lane = lanes.removeValue(forKey: task.taskIdentifier) else {
            lock.unlock()
            return
        }
        let statusCode = (task.response as? HTTPURLResponse)?.statusCode
        lock.unlock()

        if let error {
            lane.continuation.finish(throwing: error)
            return
        }
        if let statusCode, !(200..<300).contains(statusCode) {
            let text = String(data: lane.errorBody, encoding: .utf8) ?? ""
            lane.continuation.finish(throwing: VersaillesError.http(
                status: statusCode,
                bodyPreview: Redactor.httpBodyPreview(text)
            ))
            return
        }
        lane.continuation.finish()
    }
}
