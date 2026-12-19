import Foundation
import Testing
@testable import VersaillesProviders
import VersaillesCore
import VersaillesTestSupport

@Test func decisionRequestAndResponseRoundTripThroughJSON() throws {
    let question = DecisionQuestion(
        instructions: "A fala é dirigida ao assistente?",
        criteria: "Responda com probabilidade calibrada",
        kind: .noul
    )
    let request = DecisionRequest(
        evidence: [NamedEvidence(key: "heard_speech", value: .text("Versailles, abra o Mail"))],
        questions: ["addressed": question],
        modelOverride: "jev-1.16.0",
        timeout: .milliseconds(250)
    )
    let response = DecisionResponse(
        answers: ["addressed": .noul(0.97)],
        usage: DecisionUsage(model: "jev-1.16.0", inputTokens: 500, latency: .milliseconds(178), estimatedCostUSD: 0.000021)
    )

    try assertRoundTrip(request)
    try assertRoundTrip(response)
}


@Test func decisionEvidenceAndAnswerShapesRoundTripThroughJSON() throws {
    let image = ImagePayload(data: Data([1, 2, 3]), mimeType: "image/png", pixelWidth: 2, pixelHeight: 1)
    let audio = AudioPayload(data: Data([4, 5]), mimeType: "audio/wav")
    let evidence: [DecisionEvidence] = [
        .text("texto"),
        .json("{\"ok\":true}"),
        .image(image),
        .audio(audio),
        .video(data: Data([6, 7]), mimeType: "video/mp4"),
    ]
    let answers: [DecisionAnswer] = [
        .noul(0.5),
        .choice(key: nil, scores: ["a": 0.2, "b": 0.8]),
        .score(0.75),
        .box(Rect(x: 0.1, y: 0.2, width: 0.3, height: 0.4), confidence: 0.9),
    ]

    for value in evidence { try assertRoundTrip(value) }
    for value in answers { try assertRoundTrip(value) }
    try assertRoundTrip(DecisionQuestion(instructions: "Escolha", kind: .choice(options: [ChoiceOption(key: "a", label: "A")], allowNone: true)))
    try assertRoundTrip(DecisionQuestion(instructions: "Onde está o botão?", kind: .box(imageEvidenceKey: "screen")))
}

@Test func fakeDecisionProviderAppliesRulesRecordsRequestsAndSimulatesLatency() async throws {
    let fixed = DecisionResponse(
        answers: ["route": .score(0.8)],
        usage: DecisionUsage(model: "rule-model", latency: .milliseconds(1))
    )
    let provider = FakeDecisionProvider(
        rules: [{ request in request.questions.keys.contains("route") ? fixed : nil }],
        latency: .milliseconds(1)
    )
    let request = DecisionRequest(
        evidence: [],
        questions: ["route": DecisionQuestion(instructions: "Qual rota?", kind: .score)]
    )

    let response = try await provider.decide(request)

    #expect(response == fixed)
    #expect(await provider.recordedRequests() == [request])
    await provider.warmUp()
    #expect(await provider.warmUpCount() == 1)
}

@Test func fakeDecisionProviderProvidesConservativeDefaultAnswers() async throws {
    let provider = FakeDecisionProvider()
    let request = DecisionRequest(
        evidence: [],
        questions: [
            "noul": DecisionQuestion(instructions: "Sim?", kind: .noul),
            "score": DecisionQuestion(instructions: "Nota?", kind: .score),
            "choice": DecisionQuestion(
                instructions: "Escolha",
                kind: .choice(options: [ChoiceOption(key: "a", label: "A")], allowNone: false)
            ),
        ]
    )

    let response = try await provider.decide(request)

    #expect(response.answers["noul"] == .noul(1))
    #expect(response.answers["score"] == .score(1))
    #expect(response.answers["choice"] == .choice(key: "a", scores: ["a": 0.5]))
}

private func assertRoundTrip<T: Codable & Equatable>(_ value: T) throws {
    let data = try JSONEncoder().encode(value)
    let decoded = try JSONDecoder().decode(T.self, from: data)
    #expect(decoded == value)
}
