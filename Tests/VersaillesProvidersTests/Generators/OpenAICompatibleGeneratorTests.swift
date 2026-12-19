import Foundation
import Testing
@testable import VersaillesProviders
import VersaillesCore
import VersaillesTestSupport

@Suite("OpenAICompatibleGenerator")
struct OpenAICompatibleGeneratorTests {
    @Test func buildsRequestsForOpenAIOpenRouterOllamaAndLMStudio() throws {
        let imageBytes = Data([0x89, 0x50, 0x4E, 0x47])
        let request = GenerationRequest(
            messages: [
                ChatMessage(role: .system, content: [.text("You output canonical action lines.")]),
                ChatMessage(role: .user, content: [
                    .text("Click Mail"),
                    .image(ImagePayload(data: imageBytes, mimeType: "image/png", pixelWidth: 2, pixelHeight: 2)),
                ]),
            ],
            modelOverride: "override-model",
            maxOutputTokens: 256,
            temperature: 0.2,
            reasoningEffort: "low",
            stopSequences: ["END"]
        )

        let openAI = try OpenAICompatibleGenerator.makeHTTPRequest(
            for: RichGenerationRequest(base: request),
            configuration: .openAI(model: "gpt-6-luna", apiKey: Secret("sk-proj-supersecretvalue123456"))
        )
        #expect(openAI.url.absoluteString == "https://api.openai.com/v1/chat/completions")
        #expect(openAI.method == "POST")
        #expect(openAI.headers["Authorization"] == "Bearer sk-proj-supersecretvalue123456")
        #expect(openAI.headers["Accept"] == "text/event-stream")
        #expect(!String(describing: openAI).contains("sk-proj-supersecretvalue123456"))

        let body = try #require(openAI.body)
        let json = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
        #expect(json["model"] as? String == "override-model")
        #expect(json["stream"] as? Bool == true)
        #expect(json["max_tokens"] as? Int == 256)
        #expect(json["temperature"] as? Double == 0.2)
        #expect(json["reasoning_effort"] as? String == "low")
        #expect(json["stop"] as? [String] == ["END"])
        #expect((json["stream_options"] as? [String: Any])?["include_usage"] as? Bool == true)

        let messages = try #require(json["messages"] as? [[String: Any]])
        #expect(messages.count == 2)
        #expect(messages[0]["content"] as? String == "You output canonical action lines.")
        let userContent = try #require(messages[1]["content"] as? [[String: Any]])
        #expect((userContent[1]["image_url"] as? [String: Any])?["url"] as? String == "data:image/png;base64,\(imageBytes.base64EncodedString())")

        let openRouter = try OpenAICompatibleGenerator.makeHTTPRequest(
            for: RichGenerationRequest(base: request),
            configuration: .openRouter(
                model: "anthropic/claude-haiku-5.5",
                apiKey: Secret("sk-or-supersecretvalue123456"),
                appURL: "https://github.com/graseeel/Versailles",
                appTitle: "Versailles"
            )
        )
        #expect(openRouter.url.absoluteString == "https://openrouter.ai/api/v1/chat/completions")
        #expect(openRouter.headers["HTTP-Referer"] == "https://github.com/graseeel/Versailles")
        #expect(openRouter.headers["X-Title"] == "Versailles")

        let ollama = try OpenAICompatibleGenerator.makeHTTPRequest(
            for: RichGenerationRequest(base: request),
            configuration: .ollama(model: "qwen2.5:7b")
        )
        #expect(ollama.url.absoluteString == "http://localhost:11434/v1/chat/completions")
        #expect(ollama.headers["Authorization"] == nil)

        let lmStudio = try OpenAICompatibleGenerator.makeHTTPRequest(
            for: RichGenerationRequest(base: request),
            configuration: .lmStudio(
                model: "local-model",
                baseURL: URL(string: "http://127.0.0.1:1234/v1/")!
            )
        )
        #expect(lmStudio.url.absoluteString == "http://127.0.0.1:1234/v1/chat/completions")
        #expect(lmStudio.headers["Authorization"] == nil)
    }

    @Test func streamsSplitFixtureWithDoneAndUsage() async throws {
        let fixture = """
        : openrouter keep-alive

        data: {"id":"chatcmpl-1","model":"gpt-6-luna-2026","choices":[{"index":0,"delta":{"role":"assistant","content":"click "},"finish_reason":null}]}

        data: {"id":"chatcmpl-1","model":"gpt-6-luna-2026","choices":[{"index":0,"delta":{"content":"@e12\\n"},"finish_reason":null}]}

        data: {"id":"chatcmpl-1","model":"gpt-6-luna-2026","choices":[{"index":0,"delta":{"content":"wait 300"},"finish_reason":"stop"}]}

        data: {"id":"chatcmpl-1","model":"gpt-6-luna-2026","choices":[],"usage":{"prompt_tokens":42,"completion_tokens":7,"total_tokens":49}}

        data: [DONE]

        """
        // Split across mid-event and mid-JSON boundaries (7-byte chunks).
        let transport = ScriptedSSEHTTPTransport(
            steps: ScriptedSSEHTTPTransport.chunkedSteps(from: fixture, byteChunkSize: 7)
        )
        let generator = OpenAICompatibleGenerator(
            configuration: .openAI(model: "gpt-6-luna", apiKey: Secret("sk-proj-testkey12345678")),
            transport: transport
        )

        var text = ""
        var finishedUsage: GenerationUsage?
        for try await event in generator.generate(GenerationRequest(messages: [ChatMessage(role: .user, content: [.text("go")])])) {
            switch event {
            case let .textDelta(delta):
                text.append(delta)
            case let .finished(usage):
                finishedUsage = usage
            }
        }

        #expect(text == "click @e12\nwait 300")
        let usage = try #require(finishedUsage)
        #expect(usage.model == "gpt-6-luna-2026")
        #expect(usage.inputTokens == 42)
        #expect(usage.outputTokens == 7)
        #expect(usage.timeToFirstToken != nil)
    }

    @Test func accumulatesFragmentedToolCallsInRichModeAndIgnoresInTextMode() async throws {
        let fixture = """
        data: {"id":"chatcmpl-t1","model":"gpt-6-luna","choices":[{"index":0,"delta":{"role":"assistant","tool_calls":[{"index":0,"id":"call_abc","type":"function","function":{"name":"click_el","arguments":""}}]},"finish_reason":null}]}

        data: {"id":"chatcmpl-t1","model":"gpt-6-luna","choices":[{"index":0,"delta":{"tool_calls":[{"index":0,"function":{"arguments":"{\\"id\\":"}}]},"finish_reason":null}]}

        data: {"id":"chatcmpl-t1","model":"gpt-6-luna","choices":[{"index":0,"delta":{"tool_calls":[{"index":1,"id":"call_xyz","type":"function","function":{"name":"wait_ms","arguments":"{\\"ms\\":"}}]},"finish_reason":null}]}

        data: {"id":"chatcmpl-t1","model":"gpt-6-luna","choices":[{"index":0,"delta":{"tool_calls":[{"index":0,"function":{"arguments":"\\"e7\\"}"}}]},"finish_reason":null}]}

        data: {"id":"chatcmpl-t1","model":"gpt-6-luna","choices":[{"index":0,"delta":{"tool_calls":[{"index":1,"function":{"arguments":"300}"}}]},"finish_reason":null}]}

        data: {"id":"chatcmpl-t1","model":"gpt-6-luna","choices":[{"index":0,"delta":{},"finish_reason":"tool_calls"}]}

        data: {"id":"chatcmpl-t1","model":"gpt-6-luna","choices":[],"usage":{"prompt_tokens":30,"completion_tokens":15}}

        data: [DONE]

        """
        let transport = ScriptedSSEHTTPTransport(
            steps: ScriptedSSEHTTPTransport.splitSteps(from: fixture, atByteOffsets: [53, 188, 311, 520])
        )
        let generator = OpenAICompatibleGenerator(
            configuration: .openAI(model: "gpt-6-luna", apiKey: Secret("sk-proj-testkey12345678")),
            transport: transport
        )

        let richRequest = RichGenerationRequest(
            base: GenerationRequest(messages: [ChatMessage(role: .user, content: [.text("click e7")])]),
            tools: [
                ToolDefinition(
                    name: "click_el",
                    description: "Click an element",
                    parametersJSON: #"{"type":"object","properties":{"id":{"type":"string"}}}"#
                ),
            ],
            toolChoice: .auto
        )

        var deltas: [ToolCallDelta] = []
        var completed: [ToolCall] = []
        var usage: GenerationUsage?
        for try await event in generator.generateRich(richRequest) {
            switch event {
            case .textDelta:
                Issue.record("Did not expect textDelta")
            case let .toolCallDelta(delta):
                deltas.append(delta)
            case let .toolCallCompleted(call):
                completed.append(call)
            case let .finished(item):
                usage = item
            }
        }

        #expect(deltas.count == 5)
        #expect(completed == [
            ToolCall(id: "call_abc", name: "click_el", argumentsJSON: #"{"id":"e7"}"#),
            ToolCall(id: "call_xyz", name: "wait_ms", argumentsJSON: #"{"ms":300}"#),
        ])
        #expect(usage?.inputTokens == 30)
        #expect(usage?.outputTokens == 15)

        // Verify the sent body included `tools` and `tool_choice`.
        let sentBody = try #require(transport.recordedRequests().first?.body)
        let sentJSON = try #require(JSONSerialization.jsonObject(with: sentBody) as? [String: Any])
        #expect((sentJSON["tools"] as? [[String: Any]])?.count == 1)
        #expect(sentJSON["tool_choice"] as? String == "auto")

        // Verify standard GeneratorProvider.generate(_:) does not leak tool JSON as textDelta.
        transport.setSteps(ScriptedSSEHTTPTransport.chunkedSteps(from: fixture, byteChunkSize: 32))
        var textOnlyEvents: [GenerationEvent] = []
        for try await event in generator.generate(richRequest.base) {
            textOnlyEvents.append(event)
        }
        #expect(textOnlyEvents.count == 1)
        guard case .finished = textOnlyEvents.first else {
            Issue.record("Expected only .finished event in text mode")
            return
        }
    }

    @Test func mapsMidStreamErrorRedactedAndTruncatedTo300Chars() async throws {
        let padding = String(repeating: "x", count: 400)
        let secret = "sk-proj-leaktestsecret987654321"
        let fixture = """
        data: {"choices":[{"index":0,"delta":{"content":"click "}}]}

        data: {"error":{"code":429,"message":"Rate limit exceeded for key \(secret) Bearer \(secret) \(padding)"}}

        data: [DONE]

        """
        let transport = ScriptedSSEHTTPTransport(steps: [.text(fixture)])
        let generator = OpenAICompatibleGenerator(
            configuration: .openAI(model: "gpt-6-luna", apiKey: Secret(secret)),
            transport: transport
        )

        var collectedText = ""
        var caught: VersaillesError?
        do {
            for try await event in generator.generate(GenerationRequest(messages: [ChatMessage(role: .user, content: [.text("hi")])])) {
                if case let .textDelta(chunk) = event { collectedText.append(chunk) }
            }
        } catch let error as VersaillesError {
            caught = error
        } catch {
            Issue.record("Expected VersaillesError, got \(error)")
        }

        #expect(collectedText == "click ")
        guard case let .http(status, preview) = caught else {
            Issue.record("Expected VersaillesError.http, got \(String(describing: caught))")
            return
        }
        #expect(status == 429)
        #expect(preview.count <= 300)
        #expect(!preview.contains(secret))
        #expect(preview.contains("<redacted>"))
    }

    @Test func normalizesTransportHTTPErrorTo300RedactedChars() async {
        let secret = "sk-or-transportsecret123456789"
        let rawBody = "Authorization: Bearer \(secret) " + String(repeating: "e", count: 500)
        let transport = ScriptedSSEHTTPTransport(steps: [
            .fail(VersaillesError.http(status: 401, bodyPreview: rawBody)),
        ])
        let generator = OpenAICompatibleGenerator(
            configuration: .openRouter(model: "openai/gpt-6-luna", apiKey: Secret(secret)),
            transport: transport
        )

        var caught: VersaillesError?
        do {
            for try await _ in generator.generate(GenerationRequest(messages: [ChatMessage(role: .user, content: [.text("hi")])])) {}
        } catch let error as VersaillesError {
            caught = error
        } catch {
            Issue.record("Expected VersaillesError, got \(error)")
        }

        guard case let .http(status, preview) = caught else {
            Issue.record("Expected VersaillesError.http, got \(String(describing: caught))")
            return
        }
        #expect(status == 401)
        #expect(preview.count <= 300)
        #expect(!preview.contains(secret))
    }

    @Test func cancelsUnderlyingStreamImmediatelyWhenConsumerTaskIsCancelled() async {
        let transport = ScriptedSSEHTTPTransport(steps: [
            .text("data: {\"choices\":[{\"index\":0,\"delta\":{\"content\":\"hi\"}}]}\n\n"),
            .waitUntilCancelled,
        ])
        let generator = OpenAICompatibleGenerator(
            configuration: .ollama(model: "llama3"),
            transport: transport
        )

        let consumer = Task {
            var chunks: [String] = []
            do {
                for try await event in generator.generate(GenerationRequest(messages: [ChatMessage(role: .user, content: [.text("hi")])])) {
                    if case let .textDelta(chunk) = event { chunks.append(chunk) }
                }
            } catch {
                // Cancellation is expected.
            }
            return chunks
        }

        try? await Task.sleep(for: .milliseconds(30))
        consumer.cancel()
        await transport.waitForCancellation()
        _ = await consumer.value

        #expect(transport.cancelledStreamCount() == 1)
    }

    @Test func preCancelledTaskStopsImmediately() async {
        let transport = ScriptedSSEHTTPTransport(steps: [
            .text("data: {\"choices\":[{\"index\":0,\"delta\":{\"content\":\"never\"}}]}\n\n"),
        ])
        let generator = OpenAICompatibleGenerator(
            configuration: .ollama(model: "llama3"),
            transport: transport
        )

        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            var caught: VersaillesError?
            do {
                for try await _ in generator.generate(GenerationRequest(messages: [ChatMessage(role: .user, content: [.text("hi")])])) {}
            } catch let error as VersaillesError {
                caught = error
            } catch {
                Issue.record("Expected VersaillesError, got \(error)")
            }
            return caught
        }

        let caught = await task.value
        #expect(caught == .cancelled)
        #expect(transport.startedStreamCount() == 0)
    }
}
