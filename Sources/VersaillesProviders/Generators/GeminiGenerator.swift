import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import VersaillesCore

/// Portable streaming generator for Google Gemini (`streamGenerateContent` with `alt=sse`).
public struct GeminiGenerator: GeneratorProvider, Sendable {
    /// Configuration for a Gemini generator endpoint.
    public struct Configuration: Sendable {
        // Invariant: static compile-time URL literal for the default Gemini endpoint.
        public static let defaultBaseURL = URL(string: "https://generativelanguage.googleapis.com/v1beta")!

        public var id: ProviderID
        public var displayName: String
        public var baseURL: URL
        public var model: String
        public var apiKey: Secret?
        public var extraHeaders: [String: String]
        public var timeout: Duration?
        public var capabilities: Set<Capability>

        public init(
            id: ProviderID = ProviderID(rawValue: "gemini"),
            displayName: String = "Google Gemini",
            baseURL: URL = defaultBaseURL,
            model: String,
            apiKey: Secret? = nil,
            extraHeaders: [String: String] = [:],
            timeout: Duration? = nil,
            capabilities: Set<Capability> = [.textInput, .imageInput, .textGeneration, .streamingOutput]
        ) {
            self.id = id
            self.displayName = displayName
            self.baseURL = baseURL
            self.model = model
            self.apiKey = apiKey
            self.extraHeaders = extraHeaders
            self.timeout = timeout
            self.capabilities = capabilities
        }
    }

    public var id: ProviderID { configuration.id }
    public let kind = ProviderKind.generator
    public var displayName: String { configuration.displayName }
    public var capabilities: Set<Capability> { configuration.capabilities }

    public let configuration: Configuration
    private let transport: any HTTPTransport

    public init(configuration: Configuration, transport: any HTTPTransport = URLSessionTransport()) {
        self.configuration = configuration
        self.transport = transport
    }

    public func generate(_ request: GenerationRequest) -> AsyncThrowingStream<GenerationEvent, Error> {
        let richRequest = RichGenerationRequest(base: request)
        let config = configuration
        let selectedModel = request.modelOverride ?? config.model
        return GeneratorSupport.runStream(
            providerName: "Gemini",
            apiKey: config.apiKey,
            requiredTerminator: nil,
            buildRequest: { try Self.makeHTTPRequest(for: richRequest, configuration: config) },
            transport: transport,
            initialModel: selectedModel,
            processEvent: { sseEvent, state in
                try Self.processSSEEvent(sseEvent, state: &state, includeToolCalls: false)
                    .mapToGenerationEvents()
            },
            finalize: { state in
                [.finished(state.makeUsage())]
            }
        )
    }

    /// Streams text, function calls, and usage accounting from Gemini `streamGenerateContent`.
    public func generateRich(_ request: RichGenerationRequest) -> AsyncThrowingStream<RichGenerationEvent, Error> {
        let config = configuration
        let selectedModel = request.base.modelOverride ?? config.model
        return GeneratorSupport.runStream(
            providerName: "Gemini",
            apiKey: config.apiKey,
            requiredTerminator: nil,
            buildRequest: { try Self.makeHTTPRequest(for: request, configuration: config) },
            transport: transport,
            initialModel: selectedModel,
            processEvent: { sseEvent, state in
                try Self.processSSEEvent(sseEvent, state: &state, includeToolCalls: true)
            },
            finalize: { state in
                [.finished(state.makeUsage())]
            }
        )
    }

    /// Builds the portable `HTTPRequest` for Gemini `streamGenerateContent?alt=sse`.
    static func makeHTTPRequest(
        for request: RichGenerationRequest,
        configuration: Configuration
    ) throws -> HTTPRequest {
        let base = request.base
        let rawModel = (base.modelOverride ?? configuration.model).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !rawModel.isEmpty else {
            throw VersaillesError.invalidInput("Gemini generator model cannot be empty")
        }
        let modelName = rawModel.hasPrefix("models/") ? String(rawModel.dropFirst("models/".count)) : rawModel
        guard !modelName.isEmpty,
              modelName != ".",
              !modelName.contains(".."),
              !modelName.contains("/"),
              !modelName.contains("\\"),
              !modelName.contains("?"),
              !modelName.contains("#"),
              !modelName.contains(where: \.isWhitespace) else {
            throw VersaillesError.invalidInput("Gemini generator model must be a single valid URL path segment")
        }

        let endpoint = try GeneratorSupport.makeURL(
            baseURL: configuration.baseURL,
            appending: ["models", "\(modelName):streamGenerateContent"],
            queryItems: [URLQueryItem(name: "alt", value: "sse")]
        )

        var headers = configuration.extraHeaders
        headers["Content-Type"] = "application/json"
        headers["Accept"] = "text/event-stream"
        // Always authenticate via header so API keys never appear in request URLs or logs.
        if let apiKey = configuration.apiKey {
            let revealed = apiKey.reveal()
            if !revealed.isEmpty {
                headers["x-goog-api-key"] = revealed
            }
        }

        var payload: [String: Any] = [:]

        if let system = GeneratorSupport.systemText(from: base.messages) {
            payload["systemInstruction"] = [
                "parts": [["text": system]],
            ]
        }

        let contents: [[String: Any]] = base.messages
            .filter { $0.role != .system }
            .map { message in
                let role = message.role == .assistant ? "model" : "user"
                let parts: [[String: Any]] = message.content.map { part in
                    switch part {
                    case let .text(text):
                        return ["text": text]
                    case let .image(image):
                        return [
                            "inlineData": [
                                "mimeType": image.mimeType,
                                "data": image.data.base64EncodedString(),
                            ],
                        ]
                    }
                }
                return ["role": role, "parts": parts]
            }
        payload["contents"] = contents

        var generationConfig: [String: Any] = [:]
        if let maxOutputTokens = base.maxOutputTokens {
            generationConfig["maxOutputTokens"] = maxOutputTokens
        }
        if let temperature = base.temperature {
            generationConfig["temperature"] = temperature
        }
        if !base.stopSequences.isEmpty {
            generationConfig["stopSequences"] = base.stopSequences
        }
        if !generationConfig.isEmpty {
            payload["generationConfig"] = generationConfig
        }

        if !request.tools.isEmpty {
            let declarations = try request.tools.map { tool -> [String: Any] in
                let schema = try GeneratorSupport.parseJSONObject(
                    from: tool.parametersJSON,
                    field: "tool '\(tool.name)' parametersJSON"
                )
                return [
                    "name": tool.name,
                    "description": tool.description,
                    "parameters": schema,
                ]
            }
            payload["tools"] = [["functionDeclarations": declarations]]

            if let toolChoice = request.toolChoice {
                payload["toolConfig"] = encodeToolConfig(toolChoice)
            }
        }

        let body = try GeneratorSupport.encodeJSON(payload)
        return HTTPRequest(
            url: endpoint,
            method: "POST",
            headers: headers,
            body: body,
            timeout: configuration.timeout
        )
    }

    private static func encodeToolConfig(_ choice: ToolChoice) -> [String: Any] {
        switch choice {
        case .auto:
            return ["functionCallingConfig": ["mode": "AUTO"]]
        case .none:
            return ["functionCallingConfig": ["mode": "NONE"]]
        case .required:
            return ["functionCallingConfig": ["mode": "ANY"]]
        case let .named(name):
            return [
                "functionCallingConfig": [
                    "mode": "ANY",
                    "allowedFunctionNames": [name],
                ],
            ]
        }
    }

    private static func processSSEEvent(
        _ sseEvent: SSEEvent,
        state: inout GeneratorSupport.StreamState,
        includeToolCalls: Bool
    ) throws -> GeneratorSupport.StreamStep<RichGenerationEvent> {
        let trimmed = sseEvent.data.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return .init()
        }

        if sseEvent.event == "error" {
            throw parseError(from: trimmed, apiKey: state.apiKey)
        }

        if trimmed == "[DONE]" {
            return .init(events: [.finished(state.makeUsage())], isDone: true)
        }

        let json = try GeneratorSupport.parseSSEJSON(
            trimmed,
            provider: "Gemini",
            apiKey: state.apiKey
        )

        if let errorObject = json["error"] as? [String: Any] {
            throw mapErrorObject(errorObject, raw: trimmed, apiKey: state.apiKey)
        }

        if let modelVersion = json["modelVersion"] as? String, !modelVersion.isEmpty {
            state.model = modelVersion
        }

        if let usageMetadata = json["usageMetadata"] as? [String: Any] {
            if let promptTokens = GeneratorSupport.intValue(usageMetadata["promptTokenCount"]) {
                state.inputTokens = promptTokens
            }
            if let candidatesTokens = GeneratorSupport.intValue(usageMetadata["candidatesTokenCount"]) {
                state.outputTokens = candidatesTokens
            }
        }

        var events: [RichGenerationEvent] = []
        var toolCallIndex = 0

        if let candidates = json["candidates"] as? [[String: Any]] {
            for candidate in candidates {
                guard let content = candidate["content"] as? [String: Any],
                      let parts = content["parts"] as? [[String: Any]] else {
                    continue
                }

                for part in parts {
                    // Skip internal thinking summaries so planners never receive reasoning as actions.
                    if (part["thought"] as? Bool) == true {
                        continue
                    }

                    if let text = part["text"] as? String, !text.isEmpty {
                        state.recordFirstTokenIfNeeded()
                        events.append(.textDelta(text))
                    }

                    if includeToolCalls, let functionCall = part["functionCall"] as? [String: Any],
                       let name = functionCall["name"] as? String, !name.isEmpty {
                        let callID = (functionCall["id"] as? String) ?? "gemini_call_\(toolCallIndex)"
                        let argsJSON: String
                        if let args = functionCall["args"],
                           JSONSerialization.isValidJSONObject(args),
                           let data = try? JSONSerialization.data(withJSONObject: args, options: [.sortedKeys]),
                           let string = String(data: data, encoding: .utf8) {
                            argsJSON = string
                        } else {
                            argsJSON = "{}"
                        }

                        state.recordFirstTokenIfNeeded()
                        let delta = ToolCallDelta(
                            index: toolCallIndex,
                            id: callID,
                            name: name,
                            argumentsDelta: argsJSON
                        )
                        events.append(.toolCallDelta(delta))
                        events.append(.toolCallCompleted(ToolCall(id: callID, name: name, argumentsJSON: argsJSON)))
                        toolCallIndex += 1
                    }
                }
            }
        }

        return .init(events: events, isDone: false)
    }

    private static func parseError(from data: String, apiKey: Secret?) -> VersaillesError {
        if let jsonData = data.data(using: .utf8),
           let object = try? JSONSerialization.jsonObject(with: jsonData) as? [String: Any] {
            if let errorObject = object["error"] as? [String: Any] {
                return mapErrorObject(errorObject, raw: data, apiKey: apiKey)
            }
            return mapErrorObject(object, raw: data, apiKey: apiKey)
        }
        return GeneratorSupport.mapErrorPayload(
            status: nil,
            message: data,
            fallbackProvider: "Gemini stream error",
            apiKey: apiKey
        )
    }

    private static func mapErrorObject(
        _ errorObject: [String: Any],
        raw: String,
        apiKey: Secret?
    ) -> VersaillesError {
        let httpStatus = GeneratorSupport.httpStatusValue(errorObject["code"])
        let message = (errorObject["message"] as? String) ?? raw
        return GeneratorSupport.mapErrorPayload(
            status: httpStatus,
            message: message,
            fallbackProvider: "Gemini stream error",
            apiKey: apiKey
        )
    }
}

private extension GeneratorSupport.StreamStep where Event == RichGenerationEvent {
    func mapToGenerationEvents() -> GeneratorSupport.StreamStep<GenerationEvent> {
        let mapped = events.compactMap { event -> GenerationEvent? in
            switch event {
            case let .textDelta(text):
                return .textDelta(text)
            case let .finished(usage):
                return .finished(usage)
            case .toolCallDelta, .toolCallCompleted:
                return nil
            }
        }
        return .init(events: mapped, isDone: isDone)
    }
}
