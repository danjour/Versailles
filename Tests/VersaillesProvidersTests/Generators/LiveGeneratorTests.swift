import Foundation
import Testing
@testable import VersaillesProviders
import VersaillesCore

/// Optional smoke tests that hit real provider APIs only when `VERSAILLES_LIVE=1`.
@Suite("LiveGenerators", .enabled(if: ProcessInfo.processInfo.environment["VERSAILLES_LIVE"] == "1"))
struct LiveGeneratorTests {
    @Test func openRouterLiveStreamSmokeTest() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let key = env["OPENROUTER_API_KEY"], !key.isEmpty else {
            return
        }
        let model = env["VERSAILLES_LIVE_OPENROUTER_MODEL"] ?? "openai/gpt-6-luna"
        let generator = OpenAICompatibleGenerator(
            configuration: .openRouter(model: model, apiKey: Secret(key), appTitle: "Versailles Live Test")
        )

        var output = ""
        for try await event in generator.generate(GenerationRequest(
            messages: [ChatMessage(role: .user, content: [.text("Reply with exactly: ok")])],
            maxOutputTokens: 16
        )) {
            if case let .textDelta(chunk) = event { output.append(chunk) }
        }
        #expect(!output.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }

    @Test func geminiLiveStreamSmokeTest() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let key = env["GEMINI_API_KEY"], !key.isEmpty else {
            return
        }
        let model = env["VERSAILLES_LIVE_GEMINI_MODEL"] ?? "gemini-2.5-flash"
        let generator = GeminiGenerator(configuration: .init(model: model, apiKey: Secret(key)))

        var output = ""
        for try await event in generator.generate(GenerationRequest(
            messages: [ChatMessage(role: .user, content: [.text("Reply with exactly: ok")])],
            maxOutputTokens: 16
        )) {
            if case let .textDelta(chunk) = event { output.append(chunk) }
        }
        #expect(!output.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }

    @Test func anthropicLiveStreamSmokeTest() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let key = env["ANTHROPIC_API_KEY"], !key.isEmpty else {
            return
        }
        let model = env["VERSAILLES_LIVE_ANTHROPIC_MODEL"] ?? "claude-haiku-5-5"
        let generator = AnthropicGenerator(configuration: .init(model: model, apiKey: Secret(key)))

        var output = ""
        for try await event in generator.generate(GenerationRequest(
            messages: [ChatMessage(role: .user, content: [.text("Reply with exactly: ok")])],
            maxOutputTokens: 16
        )) {
            if case let .textDelta(chunk) = event { output.append(chunk) }
        }
        #expect(!output.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }
}
