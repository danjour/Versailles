import Foundation
import Testing
@testable import VersaillesProviders
import VersaillesCore
import VersaillesTestSupport

/// Gemini decision wire tests over `MockHTTPTransport` (no network).
/// Fixtures follow the real wire: `score` criteria is a flat list of
/// levels, and `box` is **not** supported by the API (D3) — the provider
/// must reject it pre-flight and never advertise `.decisionBox`.
@Suite("GeminiDecisionProvider")
struct GeminiDecisionProviderTests {
    private static let endpoint = URL(string: "https://generativelanguage.googleapis.com/v1beta/decisions")!

    private func makeProvider(
        transport: MockHTTPTransport,
        limits: DecisionLimits = DecisionLimits(maxQuestions: 32, contextTokens: 128_000)
    ) -> GeminiDecisionProvider {
        GeminiDecisionProvider(
            configuration: .init(model: "gemini-decision-2", apiKey: Secret("test-key"), limits: limits),
            transport: transport
        )
    }

    @Test func doesNotAdvertiseDecisionBox() {
        let provider = makeProvider(transport: MockHTTPTransport())
        #expect(!provider.capabilities.contains(.decisionBox))
        #expect(provider.capabilities.contains(.decisionScore))
    }

    @Test func boxQuestionFailsPreflightAsUnsupported() async throws {
        // D3: the real API answers 400 "The value 'box' is not supported".
        let transport = MockHTTPTransport()
        let provider = makeProvider(transport: transport)
        let request = DecisionRequest(
            evidence: [NamedEvidence(key: "screen", value: .image(ImagePayload(data: Data([1, 2, 3]), mimeType: "image/png", pixelWidth: 300, pixelHeight: 300)))],
            questions: ["target_box": DecisionQuestion(instructions: "Onde?", kind: .box(imageEvidenceKey: "screen"))]
        )
        await #expect(throws: VersaillesError.self) { _ = try await provider.decide(request) }
        #expect(transport.recordedRequests().isEmpty)
    }

    @Test func sendsTextInputAndDecodesBatchAnswers() async throws {
        // Real score answer shape (live): score + probabilities + legend.
        let body = """
        {"answers":{"addressed":{"noul":0.42},"route":{"choice":"agent_task","confidence":0.77},"urgency":{"score":0.401,"probabilities":{"low":0.6,"high":0.4},"legend":{"low":"Baixa","high":"Alta"}}},"usage":{"total_input_tokens":512}}
        """
        let transport = MockHTTPTransport()
        transport.addResponse(HTTPResponse(statusCode: 200, body: Data(body.utf8)), for: Self.endpoint)
        let provider = makeProvider(transport: transport)

        let response = try await provider.decide(DecisionRequest(
            evidence: [NamedEvidence(key: "utterance", value: .text("abre o Mail e manda o e-mail"))],
            questions: [
                "addressed": DecisionQuestion(instructions: "É comigo?", kind: .noul),
                "route": DecisionQuestion(
                    instructions: "Classifique",
                    kind: .choice(options: [ChoiceOption(key: "local_command", label: "Comando local"), ChoiceOption(key: "agent_task", label: "Tarefa")], allowNone: true)
                ),
                "urgency": DecisionQuestion(instructions: "Urgência", criteria: "Baixa;Alta", kind: .score),
            ]
        ))

        #expect(response.answers["addressed"] == .noul(0.42))
        #expect(response.answers["route"] == .choice(key: "agent_task", scores: ["local_command": 0.0, "agent_task": 0.77]))
        #expect(response.answers["urgency"] == .score(0.401))
        #expect(response.usage.model == "gemini-decision-2")
        #expect(response.usage.inputTokens == 512)

        let recorded = try #require(transport.recordedRequests().first)
        #expect(recorded.method == "POST")
        #expect(recorded.url == Self.endpoint)
        #expect(recorded.headers["x-goog-api-key"] == "test-key")
        let payload = try jsonObject(recorded.body)
        #expect(payload["model"] as? String == "gemini-decision-2")
        // Text-only evidence collapses to a plain string input.
        #expect(payload["input"] as? String == "abre o Mail e manda o e-mail")
        let questions = try #require(payload["questions"] as? [String: Any])
        #expect(Set(questions.keys) == ["addressed", "route", "urgency"])
        let route = try #require(questions["route"] as? [String: Any])
        let criteria = try #require(route["criteria"] as? [String: Any])
        #expect(criteria["none"] != nil) // allowNone adds the none option
        // D1: score criteria is a flat LIST of levels.
        let urgency = try #require(questions["urgency"] as? [String: Any])
        #expect(urgency["criteria"] as? [String] == ["Baixa", "Alta"])
    }

    @Test func scoreWithoutLevelsFailsPreflightWithoutSending() async throws {
        let transport = MockHTTPTransport()
        let provider = makeProvider(transport: transport)
        let request = DecisionRequest(
            evidence: [NamedEvidence(key: "u", value: .text("oi"))],
            questions: ["urgency": DecisionQuestion(instructions: "Urgência", kind: .score)]
        )
        await #expect(throws: VersaillesError.self) { _ = try await provider.decide(request) }
        #expect(transport.recordedRequests().isEmpty)
    }

    @Test func sendsMultimodalBlocksForImagesAndAudio() async throws {
        let body = """
        {"answers":{"addressed":{"noul":0.9}},"usage":{"total_input_tokens":64}}
        """
        let transport = MockHTTPTransport()
        transport.addResponse(HTTPResponse(statusCode: 200, body: Data(body.utf8)), for: Self.endpoint)
        let provider = makeProvider(transport: transport)
        let image = ImagePayload(data: Data([1, 2, 3]), mimeType: "image/png", pixelWidth: 300, pixelHeight: 300)
        let audio = AudioPayload(data: Data([9, 8]), mimeType: "audio/wav")

        _ = try await provider.decide(DecisionRequest(
            evidence: [
                NamedEvidence(key: "screen", value: .image(image)),
                NamedEvidence(key: "utterance_audio", value: .audio(audio)),
                NamedEvidence(key: "note", value: .text("encontre o botão")),
            ],
            questions: ["addressed": DecisionQuestion(instructions: "É comigo?", kind: .noul)]
        ))

        let recorded = try #require(transport.recordedRequests().first)
        let payload = try jsonObject(recorded.body)
        let blocks = try #require(payload["input"] as? [[String: Any]])
        #expect(blocks.count == 3)
        #expect(blocks[0]["type"] as? String == "image")
        #expect(blocks[0]["data"] as? String == "AQID") // pure base64, no data: prefix
        #expect(blocks[0]["mime_type"] as? String == "image/png")
        #expect(blocks[1]["type"] as? String == "audio")
        #expect(blocks[2]["type"] as? String == "text")
    }

    @Test func mapsHTTPErrorScrubbingLiteralKeyAndTimeout() async throws {
        // D4: literal key in the body must never leak in the preview.
        let transport = MockHTTPTransport()
        transport.addResponse(
            HTTPResponse(statusCode: 500, body: Data("boom test-key tail".utf8)),
            for: Self.endpoint
        )
        let provider = makeProvider(transport: transport)
        let request = DecisionRequest(
            evidence: [NamedEvidence(key: "input", value: .text("oi"))],
            questions: ["warm": DecisionQuestion(instructions: "Saudação?", kind: .noul)]
        )
        do {
            _ = try await provider.decide(request)
            Issue.record("expected http error")
        } catch let error as VersaillesError {
            guard case let .http(status, preview) = error else {
                Issue.record("expected .http, got \(error)")
                return
            }
            #expect(status == 500)
            #expect(!preview.contains("test-key"))
        }

        let transport2 = MockHTTPTransport()
        transport2.addResponse(
            HTTPResponse(statusCode: 500, body: Data("x-goog-api-key: should-not-leak".utf8)),
            for: Self.endpoint
        )
        let provider2 = makeProvider(transport: transport2)
        await #expect(throws: VersaillesError.http(status: 500, bodyPreview: "x-goog-api-key: <redacted>")) {
            _ = try await provider2.decide(request)
        }

        let timeoutTransport = MockHTTPTransport()
        timeoutTransport.addRoute(MockHTTPRoute(url: Self.endpoint, error: .timeout))
        let timeoutProvider = makeProvider(transport: timeoutTransport)
        await #expect(throws: VersaillesError.timeout) {
            _ = try await timeoutProvider.decide(request)
        }
    }

    @Test func validatesAnswerDomains() async throws {
        // D5 on Gemini too: noul 1.7 rejected, missing choice rejected.
        let bodies: [String] = [
            #"{"answers":{"q":{"noul":1.7}},"usage":{}}"#,
            #"{"answers":{"q":{}},"usage":{}}"#,
        ]
        for body in bodies {
            let transport = MockHTTPTransport()
            transport.addResponse(HTTPResponse(statusCode: 200, body: Data(body.utf8)), for: Self.endpoint)
            let provider = makeProvider(transport: transport)
            let request = DecisionRequest(
                evidence: [NamedEvidence(key: "u", value: .text("oi"))],
                questions: ["q": DecisionQuestion(instructions: "?", kind: .noul)]
            )
            do {
                _ = try await provider.decide(request)
                Issue.record("expected decoding for \(body)")
            } catch let error as VersaillesError {
                guard case .decoding = error else {
                    Issue.record("expected .decoding, got \(error)")
                    return
                }
            }
        }
    }

    @Test func rejectsRequestsAboveMaxQuestions() async throws {
        let transport = MockHTTPTransport()
        let provider = makeProvider(
            transport: transport,
            limits: DecisionLimits(maxQuestions: 1, contextTokens: 1000)
        )
        let request = DecisionRequest(
            evidence: [],
            questions: [
                "a": DecisionQuestion(instructions: "A?", kind: .noul),
                "b": DecisionQuestion(instructions: "B?", kind: .noul),
            ]
        )
        await #expect(throws: VersaillesError.self) {
            _ = try await provider.decide(request)
            Issue.record("expected invalidInput for too many questions")
        }
        #expect(transport.recordedRequests().isEmpty)
    }

    private func jsonObject(_ data: Data?) throws -> [String: Any] {
        let data = try #require(data)
        return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }
}
