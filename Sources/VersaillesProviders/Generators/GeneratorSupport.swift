import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import VersaillesCore

/// Shared portable helpers for streaming HTTP generators.
enum GeneratorSupport {
    /// Maximum length for redacted HTTP or mid-stream error previews.
    static let errorPreviewLimit = 300

    /// Joins `baseURL` with `pathComponents` and optional `queryItems` without force-unwrapping.
    static func makeURL(
        baseURL: URL,
        appending pathComponents: [String],
        queryItems: [URLQueryItem] = []
    ) throws -> URL {
        guard var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false) else {
            throw VersaillesError.invalidInput("Invalid provider base URL")
        }

        let existingSegments = components.path
            .split(separator: "/", omittingEmptySubsequences: true)
            .map(String.init)
        let appendedSegments = pathComponents
            .flatMap { $0.split(separator: "/", omittingEmptySubsequences: true).map(String.init) }
        let allSegments = existingSegments + appendedSegments
        components.path = "/" + allSegments.joined(separator: "/")

        if !queryItems.isEmpty {
            var existing = components.queryItems ?? []
            existing.append(contentsOf: queryItems)
            components.queryItems = existing
        }

        guard let url = components.url else {
            throw VersaillesError.invalidInput("Failed to construct provider endpoint URL")
        }
        return url
    }

    /// Joins path components onto `baseURL`, avoiding duplicating a trailing suffix already present.
    static func makeURL(
        baseURL: URL,
        suffix: [String],
        deduplicatingLastExisting existingSuffix: [String] = [],
        queryItems: [URLQueryItem] = []
    ) throws -> URL {
        guard var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false) else {
            throw VersaillesError.invalidInput("Invalid provider base URL")
        }

        var existingSegments = components.path
            .split(separator: "/", omittingEmptySubsequences: true)
            .map(String.init)

        if !suffix.isEmpty, existingSegments.count >= suffix.count,
           Array(existingSegments.suffix(suffix.count)) == suffix {
            // Base URL already points directly at the full endpoint path.
            components.path = "/" + existingSegments.joined(separator: "/")
        } else {
            if !existingSuffix.isEmpty,
               existingSegments.count >= existingSuffix.count,
               Array(existingSegments.suffix(existingSuffix.count)) == existingSuffix {
                existingSegments.removeLast(existingSuffix.count)
            }
            components.path = "/" + (existingSegments + suffix).joined(separator: "/")
        }

        if !queryItems.isEmpty {
            var existing = components.queryItems ?? []
            existing.append(contentsOf: queryItems)
            components.queryItems = existing
        }

        guard let url = components.url else {
            throw VersaillesError.invalidInput("Failed to construct provider endpoint URL")
        }
        return url
    }

    /// Converts a raw error payload or message into a redacted, truncated `VersaillesError`.
    static func mapErrorPayload(
        status: Int?,
        message: String,
        fallbackProvider: String
    ) -> VersaillesError {
        let preview = Redactor.httpBodyPreview(message, limit: errorPreviewLimit)
        if let status {
            return .http(status: status, bodyPreview: preview)
        }
        let detail = preview.isEmpty ? fallbackProvider : preview
        return .providerUnavailable(detail)
    }

    /// Ensures any `VersaillesError.http` preview is redacted and capped at 300 characters,
    /// and translates URL/cancellation errors to portable `VersaillesError` cases.
    static func normalizeError(_ error: any Error, cancelled: Bool) -> any Error {
        if cancelled || error is CancellationError {
            return VersaillesError.cancelled
        }
        if let urlError = error as? URLError {
            if urlError.code == .cancelled {
                return VersaillesError.cancelled
            }
            if urlError.code == .timedOut {
                return VersaillesError.timeout
            }
            return VersaillesError.network(
                Redactor.httpBodyPreview(urlError.localizedDescription, limit: errorPreviewLimit)
            )
        }
        if let versaillesError = error as? VersaillesError {
            switch versaillesError {
            case let .http(status, bodyPreview):
                return VersaillesError.http(
                    status: status,
                    bodyPreview: Redactor.httpBodyPreview(bodyPreview, limit: errorPreviewLimit)
                )
            case let .network(message):
                return VersaillesError.network(
                    Redactor.httpBodyPreview(message, limit: errorPreviewLimit)
                )
            case let .providerUnavailable(message):
                return VersaillesError.providerUnavailable(
                    Redactor.httpBodyPreview(message, limit: errorPreviewLimit)
                )
            case let .decoding(message):
                return VersaillesError.decoding(
                    Redactor.httpBodyPreview(message, limit: errorPreviewLimit)
                )
            default:
                return versaillesError
            }
        }
        return VersaillesError.network(
            Redactor.httpBodyPreview(String(describing: error), limit: errorPreviewLimit)
        )
    }

    /// Encodes a `JSONObject` dictionary using `JSONSerialization`, rejecting invalid objects cleanly.
    static func encodeJSON(_ object: [String: Any]) throws -> Data {
        guard JSONSerialization.isValidJSONObject(object) else {
            throw VersaillesError.invalidInput("Request payload is not valid JSON")
        }
        do {
            return try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
        } catch {
            throw VersaillesError.invalidInput("Failed to encode request JSON: \(error.localizedDescription)")
        }
    }

    /// Parses a JSON object from a raw string (e.g., a JSON Schema string for tool parameters).
    static func parseJSONObject(from string: String, field: String) throws -> [String: Any] {
        guard let data = string.data(using: .utf8) else {
            throw VersaillesError.invalidInput("Invalid UTF-8 in \(field)")
        }
        let parsed: Any
        do {
            parsed = try JSONSerialization.jsonObject(with: data)
        } catch {
            throw VersaillesError.invalidInput("Invalid JSON in \(field): \(error.localizedDescription)")
        }
        guard let object = parsed as? [String: Any] else {
            throw VersaillesError.invalidInput("Expected JSON object in \(field)")
        }
        return object
    }

    /// Parses a JSON object from SSE `data`.
    static func parseSSEJSON(_ dataString: String, provider: String) throws -> [String: Any] {
        guard let data = dataString.data(using: .utf8) else {
            throw VersaillesError.decoding("\(provider) SSE payload was not valid UTF-8")
        }
        let parsed: Any
        do {
            parsed = try JSONSerialization.jsonObject(with: data)
        } catch {
            let preview = Redactor.httpBodyPreview(dataString, limit: errorPreviewLimit)
            throw VersaillesError.decoding("\(provider) SSE JSON error: \(preview)")
        }
        guard let object = parsed as? [String: Any] else {
            let preview = Redactor.httpBodyPreview(dataString, limit: errorPreviewLimit)
            throw VersaillesError.decoding("\(provider) SSE payload was not a JSON object: \(preview)")
        }
        return object
    }

    /// Extracts an integer from an optional JSON numeric value.
    static func intValue(_ value: Any?) -> Int? {
        if let int = value as? Int {
            return int
        }
        if let number = value as? NSNumber {
            return number.intValue
        }
        return nil
    }

    /// Builds a `data:<mime>;base64,<data>` URL for inline image payloads.
    static func dataURL(for image: ImagePayload) -> String {
        "data:\(image.mimeType);base64,\(image.data.base64EncodedString())"
    }

    /// Concatenates all `.text` parts across `.system` messages.
    static func systemText(from messages: [ChatMessage]) -> String? {
        let joined = messages
            .filter { $0.role == .system }
            .flatMap { message in
                message.content.compactMap { part -> String? in
                    if case let .text(text) = part { return text }
                    return nil
                }
            }
            .filter { !$0.isEmpty }
            .joined(separator: "\n\n")
        return joined.isEmpty ? nil : joined
    }

    /// Runs a streaming request over `HTTPTransport`, wiring immediate task cancellation
    /// and normalizing errors to `VersaillesError`.
    static func runStream<Event: Sendable>(
        buildRequest: @escaping @Sendable () throws -> HTTPRequest,
        transport: any HTTPTransport,
        initialModel: String,
        processEvent: @escaping @Sendable (SSEEvent, inout StreamState) throws -> StreamStep<Event>,
        finalize: @escaping @Sendable (inout StreamState) -> [Event]
    ) -> AsyncThrowingStream<Event, Error> {
        let alreadyCancelled = Task.isCancelled
        return AsyncThrowingStream { continuation in
            if alreadyCancelled {
                continuation.finish(throwing: VersaillesError.cancelled)
                return
            }

            let task = Task {
                let clock = ContinuousClock()
                let startedAt = clock.now
                var state = StreamState(model: initialModel, startedAt: startedAt)
                var parser = SSEParser()

                do {
                    if Task.isCancelled {
                        throw VersaillesError.cancelled
                    }

                    let httpRequest = try buildRequest()
                    if Task.isCancelled {
                        throw VersaillesError.cancelled
                    }

                    let byteStream = transport.stream(httpRequest)
                    var finishedExplicitly = false

                    streamLoop: for try await chunk in byteStream {
                        if Task.isCancelled {
                            throw VersaillesError.cancelled
                        }

                        let sseEvents = try parser.feed(chunk)
                        for sseEvent in sseEvents {
                            if Task.isCancelled {
                                throw VersaillesError.cancelled
                            }
                            let step = try processEvent(sseEvent, &state)
                            for event in step.events {
                                continuation.yield(event)
                            }
                            if step.isDone {
                                finishedExplicitly = true
                                break streamLoop
                            }
                        }
                    }

                    if !finishedExplicitly {
                        if Task.isCancelled {
                            throw VersaillesError.cancelled
                        }
                        let trailingEvents = try parser.finish()
                        for sseEvent in trailingEvents {
                            if Task.isCancelled {
                                throw VersaillesError.cancelled
                            }
                            let step = try processEvent(sseEvent, &state)
                            for event in step.events {
                                continuation.yield(event)
                            }
                            if step.isDone {
                                finishedExplicitly = true
                                break
                            }
                        }
                    }

                    if !finishedExplicitly {
                        if Task.isCancelled {
                            throw VersaillesError.cancelled
                        }
                        for event in finalize(&state) {
                            continuation.yield(event)
                        }
                    }

                    continuation.finish()
                } catch {
                    continuation.finish(throwing: normalizeError(error, cancelled: Task.isCancelled))
                }
            }

            continuation.onTermination = { _ in
                task.cancel()
            }
        }
    }

    /// Mutable accounting state kept during one SSE generation stream.
    struct StreamState: Sendable {
        var model: String
        var inputTokens: Int?
        var outputTokens: Int?
        var startedAt: ContinuousClock.Instant
        var timeToFirstToken: Duration?
        var toolCalls = ToolCallAccumulator()

        mutating func recordFirstTokenIfNeeded() {
            if timeToFirstToken == nil {
                timeToFirstToken = startedAt.duration(to: ContinuousClock.now)
            }
        }

        func makeUsage() -> GenerationUsage {
            GenerationUsage(
                model: model,
                inputTokens: inputTokens,
                outputTokens: outputTokens,
                timeToFirstToken: timeToFirstToken,
                total: startedAt.duration(to: ContinuousClock.now)
            )
        }
    }

    /// Output of processing a single SSE event.
    struct StreamStep<Event: Sendable>: Sendable {
        var events: [Event]
        var isDone: Bool

        init(events: [Event] = [], isDone: Bool = false) {
            self.events = events
            self.isDone = isDone
        }
    }
}
