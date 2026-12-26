import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesTestSupport
@testable import VersaillesRuntime
#if os(Windows)
@testable import VersaillesWindows
#else
@testable import VersaillesLinux
#endif

/// What the session asks of the rest of the app and answers to it, as the Mac's session does for Linux and Windows alike.
@Suite("Windows and Linux session rules")
struct WindowsSessionParityTests {
    private func makeAssembly() throws -> (WindowsSessionAssembly, ConfigurationStore, InMemorySecretStore, URL) {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("versailles-parity-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let store = ConfigurationStore(fileURL: folder.appendingPathComponent("providers.json"))
        let secrets = InMemorySecretStore()
        return (WindowsSessionAssembly(secrets: secrets, configurationStore: store), store, secrets, folder)
    }

    @Test("local mode keeps only the voice providers, and says why no model was asked")
    func localModeKeepsOnlyVoice() {
        let entries = [
            ConfiguredProvider(id: ProviderID(rawValue: "decide"), type: .jev, capabilities: [.decisionChoice, .decisionNoul], priority: 10, model: "jev"),
            ConfiguredProvider(id: ProviderID(rawValue: "texto"), type: .openAICompatible, capabilities: [.textInput, .textGeneration], priority: 10, model: "modelo"),
            ConfiguredProvider(id: ProviderID(rawValue: "fala"), type: .openAISpeech, capabilities: [.speechToText], priority: 10, model: "whisper"),
        ]
        let configuration = ProvidersConfiguration(providers: entries)
        #expect(WindowsSessionAssembly.activeProviders(configuration, localOnly: false).providers == entries)
        #expect(WindowsSessionAssembly.activeProviders(configuration, localOnly: true).providers.map(\.id.rawValue) == ["fala"])
        #expect(WindowsSessionAssembly.decisionProblem(localOnly: true, hasDecisionProvider: true) == .localMode)
        #expect(WindowsSessionAssembly.decisionProblem(localOnly: true, hasDecisionProvider: false) == .notConfigured)
        #expect(WindowsSessionAssembly.decisionProblem(localOnly: false, hasDecisionProvider: true) == .notConfigured)
    }

    /// "Alinha à direita", right after an exchange: sent to the model only when there is a text model to tell whom they are for
    /// (`RecentConversation.mayGoOn`).
    @Test("only with a text model in use may words go on to the model", .timeLimit(.minutes(1)))
    func mayGoOnNeedsATextModel() async throws {
        let (assembly, store, secrets, folder) = try makeAssembly()
        defer { try? FileManager.default.removeItem(at: folder) }
        let words = "alinha à direita"
        assembly.recentRequest.conversation.note(.init(said: "abre a carta", outcome: .did(["open \"Pages\""])), at: .now)
        #expect(!assembly.mayGoOn(words), "no text model yet")
        await assembly.start()
        #expect(!assembly.mayGoOn(words), "a session with no text model does not ask one")
        await assembly.stop()
        try store.save(ProvidersConfiguration(providers: [ConfiguredProvider(
            id: ProviderID(rawValue: "texto"), type: .openAICompatible, capabilities: [.textInput, .textGeneration, .streamingOutput],
            priority: 10, enabled: true, baseURL: URL(string: "https://exemplo.test/v1"), model: "modelo-x",
            secretRef: SecretRef(name: "provider.texto.apiKey"))]))
        try await secrets.setSecret(Secret("chave-inventada"), for: SecretRef(name: "provider.texto.apiKey"))
        await assembly.start()
        #expect(assembly.mayGoOn(words))
        assembly.recentRequest.conversation.forget()
        #expect(!assembly.mayGoOn(words), "there is nothing to go on with")
        await assembly.stop()
    }
}
