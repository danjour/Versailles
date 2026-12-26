import Foundation
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesRuntime
#if os(Windows)
import WinSDK
#endif

/// Settings: what each page says and what each change does. The window only knows lines (`SettingsLine`).
public actor WindowsSettings {
    /// What the pages ask of the window, of the rest of the app and of Windows.
    struct Outside: Sendable {
        var open: @Sendable (_ description: String, SettingsSection?) -> Void = { _, _ in }
        var update: @Sendable (_ description: String) -> Void = { _ in }
        var setTheme: @Sendable (PillTheme) -> Void = { _ in }
        var microphone: @Sendable () async -> PermissionStatus = { .unknown }
        var openMicrophoneSettings: @Sendable () async -> Void = {}
        /// Listens for some seconds: how loud the loudest moment was, and the words when a model of this computer reads them.
        /// Nil: the microphone did not open.
        var hearMicrophone: @Sendable () async -> (level: Float, words: String?)? = { nil }
        var computer: @Sendable () async -> HardwareInfo? = { nil }
        /// Of an installed app; a build made by hand has none.
        var version: String?
        /// Provider, words, voice and language are parts the session is built with. The task ends when it is built again.
        var sessionPartsChanged: @Sendable () -> Task<Void, Never> = { Task {} }
        /// The person's yes to the notice about their Claude plan.
        var acceptsClaudeRisk: @Sendable () async -> Bool = { false }
        var setSilent: @Sendable (Bool) async -> Void = { _ in }
        /// The voice that stays loaded, or the listening for the name.
        var voiceSettingsChanged: @Sendable () async -> Void = {}
        /// The test of calling by name: the microphone listens, what it hears is told back, and nothing is carried out.
        var setWakeTest: @Sendable (_ on: Bool) async -> Void = { _ in }
        /// What the name listening hears while the test is on.
        var wakeHearing: @Sendable () -> AsyncStream<WakeHearingReport> = { AsyncStream { $0.finish() } }
        /// How the test waits for its patience and its time to end. A test steps it.
        var sleep: @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
        /// False when another program has it: the one before stays.
        var setShortcut: @Sendable (WindowsShortcut, _ name: String) -> Bool = { _, _ in true }
        var test: @Sendable (ConfiguredProvider) async -> ProviderConnectionReport
        /// The ChatGPT account as Settings finds it, and signing in through the browser and out.
        var chatGPTAccount: @Sendable () async throws -> ChatGPTAccountState = { .signedOut(lastEmail: nil) }
        var chatGPTSignIn: @Sendable (_ newAccount: Bool) async throws -> ChatGPTAccountState = { _ in throw ChatGPTSignInError.browserUnavailable }
        var chatGPTSignOut: @Sendable () async throws -> Bool = { true }
    }

    private enum Event { case open(welcome: Bool), change(String), voice }

    nonisolated(unsafe) let defaults: UserDefaults
    let languages: [String]
    let outside: Outside
    private let voice: WindowsVoiceModels
    /// The voices that say the answers, where they are not the system's.
    private let answers: WindowsVoiceModels?
    private let store: ConfigurationStore
    private let secrets: any SecretStore
    private let events: AsyncStream<Event>.Continuation
    private var welcome = false
    private var microphone = PermissionStatus.unknown
    /// What the test of the microphone says, and the test while it listens.
    private var heardMicrophone: SettingsLine?
    private(set) var hearing: Task<Void, Never>?
    private var computer: HardwareInfo?

    /// The provider as it is saved, and as the person left the fields. `draft` is nil while they are the same.
    private var saved = WindowsProviderForm(), draft: WindowsProviderForm?
    private var isUnreadable = false, hasSavedKey = false
    private var form: WindowsProviderForm { draft ?? saved }
    /// Which provider the fields edit: nil edits the one the app uses first (`WindowsProviderForm.current`).
    private var editing: ProviderID?
    /// The fields are for a provider not saved yet, saved as the last reserve of its group.
    private var isAdding = false
    /// The saved providers, as last read: the list the page shows, in the order the app uses them.
    private var providerList = ProvidersConfiguration()
    /// What the last save or test said, until something changes.
    private var result: SettingsLine?
    private(set) var test: Task<Void, Never>?

    /// The ChatGPT account as the form shows it: read when the fields are of that provider.
    private enum ChatGPTPhase: Equatable { case loading, signedOut(lastEmail: String?), waiting, connected(email: String?) }
    private var chatGPTPhase = ChatGPTPhase.loading
    /// Outcome worth telling the person, in their language. Never contains codes or tokens.
    private var chatGPTMessage: String?
    private var chatGPTNewAccount = false
    /// Bumped when a sign-in or sign-out in flight is left behind, so its result is not shown.
    private var chatGPTSerial = 0
    /// The sign-in or sign-out in flight; tests wait on it.
    private(set) var chatGPTWork: Task<Void, Never>?

    /// The download or removal of a voice, as last heard of.
    private var voicePhase = WindowsVoiceModels.Phase.idle, answersPhase = WindowsVoiceModels.Phase.idle
    /// The voice over the internet as it is saved, and what was refused about it.
    private var speech: ConfiguredProvider?, refusedSpeech: (model: String?, why: String)?
    private var leftWordsOut = false

    /// The one in force, and why the last one recorded is not.
    private var shortcut: WindowsShortcut?, shortcutProblem: String?

    /// One run of the test of calling by name (`WakeVoiceTest`).
    private struct WakeTestRun {
        var isTesting = false
        var test = WakeVoiceTest()
    }
    private var wakeTest = WakeTestRun()
    private var wakeTestTimer: Task<Void, Never>?

    /// `settings`: a suite of its own instead of the app's, in tests.
    init(store: ConfigurationStore, secrets: any SecretStore, voice: WindowsVoiceModels, answers: WindowsVoiceModels? = nil, outside: Outside, settings: String? = nil,
         languages: [String] = Locale.preferredLanguages) {
        (self.store, self.secrets, self.voice, self.answers, self.outside, self.languages) = (store, secrets, voice, answers, outside, languages)
        defaults = settings.flatMap { UserDefaults(suiteName: $0) } ?? .standard
        let (events, event) = AsyncStream<Event>.makeStream()
        self.events = event
        // One after the other, in the order of the clicks: a button must not run ahead of the field changed before it.
        Task { [weak self] in
            for await event in events {
                switch event {
                case let .open(welcome): await self?.show(welcome: welcome)
                case let .change(change): await self?.take(change)
                case .voice: await self?.lookAtVoice()
                }
            }
        }
        // What the name listening hears while the test is on, one after another, in the order it was heard.
        let wakeHearing = outside.wakeHearing
        Task { [weak self] in
            for await report in wakeHearing() { await self?.hearForWakeTest(report) }
        }
    }

    public init(assembly: WindowsSessionAssembly, host: WindowsUIHost) {
        let permissions = WindowsPermissionsProvider()
        let transport = URLSessionTransport()
        let chatGPT = ChatGPTAccount(secretStore: assembly.secrets, transport: transport, openBrowser: Self.openBrowser)
        self.init(store: assembly.configurationStore, secrets: assembly.secrets, voice: assembly.voiceModels, answers: assembly.answerVoices, outside: Outside(
            open: { host.openSettings($0, section: $1) },
            update: { host.updateSettings($0) },
            setTheme: { host.setTheme($0) },
            microphone: { await permissions.status(.microphone) },
            openMicrophoneSettings: { await permissions.openSystemSettings(for: .microphone) },
            hearMicrophone: { await assembly.hearMicrophone() },
            computer: { await WindowsHardwareProfileProvider().current() },
            version: Self.installedVersion(),
            sessionPartsChanged: { assembly.sessionPartsChanged() },
            acceptsClaudeRisk: { await Self.askAboutClaudeRisk(host) },
            setSilent: { await assembly.setSilentMode($0) },
            voiceSettingsChanged: { await assembly.voiceSettingsChanged() },
            setWakeTest: { await assembly.setWakeTest($0) },
            wakeHearing: { assembly.wakeTestHearing() },
            setShortcut: { host.setShortcut($0, name: $1) },
            test: { await ProviderConnectionTester(secretStore: assembly.secrets, transport: transport).test($0) },
            chatGPTAccount: { try await chatGPT.state() },
            chatGPTSignIn: { try await chatGPT.signIn(newAccount: $0) },
            chatGPTSignOut: { try await chatGPT.signOut() }))
    }

    /// Opens the sign-in page in the person's browser.
    @Sendable private static func openBrowser(_ url: URL) async -> Bool {
        #if os(Windows)
        return (try? await WindowsApplicationController().open(url: url)) != nil
        #else
        do {
            try await LinuxApplicationController().open(url: url)
            return true
        } catch {
            // The desktop shell may not be answering yet (first setup): the desktop's own opener still works.
            return openWithDesktop(url)
        }
        #endif
    }

    #if os(Linux)
    /// `xdg-open` or `gio open`: the default browser without going through the shell of the app.
    @Sendable private static func openWithDesktop(_ url: URL) -> Bool {
        for (path, arguments) in [("/usr/bin/xdg-open", [url.absoluteString]), ("/usr/bin/gio", ["open", url.absoluteString])]
        where FileManager.default.isExecutableFile(atPath: path) {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: path)
            process.arguments = arguments
            do {
                try process.run()
                return true
            } catch { continue }
        }
        return false
    }
    #endif

    deinit { events.finish() }

    /// The person's yes to using their Claude plan here, asked once, with the notice the Mac app shows. "No" is the default.
    private static func askAboutClaudeRisk(_ host: WindowsUIHost) async -> Bool {
        let consent = ClaudeCodeRiskConsent()
        if consent.isAccepted { return true }
        #if os(Windows)
        let text = ClaudeCodeRiskNotice.body() + "\n\n" + ClaudeCodeRiskNotice.acceptButton() + "?"
        let answer = MessageBoxW(nil, wideString(text), wideString(ClaudeCodeRiskNotice.title()),
                                 UINT(MB_YESNO) | UINT(MB_ICONWARNING) | UINT(MB_DEFBUTTON2) | UINT(MB_SETFOREGROUND) | UINT(MB_TOPMOST))
        guard answer == IDYES else { return false }
        #else
        guard await host.ask(ClaudeCodeRiskNotice.title(), ClaudeCodeRiskNotice.body(), yes: ClaudeCodeRiskNotice.acceptButton()) else { return false }
        #endif
        consent.accept()
        return true
    }

    /// What `scripts/package-windows.ps1` wrote beside the program.
    static func installedVersion(beside program: URL? = Bundle.main.executableURL) -> String? {
        guard let file = program?.deletingLastPathComponent().appendingPathComponent("version.txt"),
              let text = try? String(contentsOf: file, encoding: .utf8) else { return nil }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// What is in force from the moment the app opens.
    public func start() {
        outside.setTheme(PillThemeSettings.load(from: defaults).theme)
        shortcut = ([savedShortcut].compactMap { $0 }.filter { $0.refusal() == nil } + WindowsShortcut.factory).first(where: isMine)
    }

    /// `welcome`: the first time, or asked for again.
    public nonisolated func open(welcome: Bool = false) { events.yield(.open(welcome: welcome)) }

    /// `WindowsUIAction.settingsChanged`.
    public nonisolated func heard(_ change: String) { events.yield(.change(change)) }

    func show(welcome: Bool) async {
        if welcome { self.welcome = true }
        await look()
        outside.open(SettingsLine.encode(lines), welcome ? .providers : nil)
    }

    /// One thing done in the window: `"id\tvalue"`.
    func take(_ change: String) async {
        // Foundation keeps what is set in memory here until it is told to write it.
        defer { defaults.synchronize() }
        let parts = change.split(separator: "\t", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
        let (id, value) = (parts[0], parts.count > 1 ? parts[1] : "")
        let on = value == "1"
        switch id {
        case "window.activated": await look()
        case "window.closed":
            await stopWakeTest()
            cancelChatGPTWork(clearing: true)
            (welcome, refusedSpeech, leftWordsOut, shortcutProblem, heardMicrophone) = (false, nil, false, nil, nil)
            return await edit { $0 = saved }
        case "provider.type": await edit { $0.choose(value) }
        case "provider.model": await edit { $0.model = value }
        case "provider.key": await edit { $0.key = value.trimmingCharacters(in: .whitespacesAndNewlines) }
        case "provider.address": await edit { $0.address = value }
        case "provider.decides": await edit { $0.decides = on }
        case "provider.save": await save()
        case let id where id.hasPrefix("provider.enabled."):
            await setProviderEnabled(String(id.dropFirst("provider.enabled.".count)), on)
        case let id where id.hasPrefix("provider.edit."):
            await selectProvider(String(id.dropFirst("provider.edit.".count)))
        case let id where id.hasPrefix("provider.up."):
            await moveProvider(String(id.dropFirst("provider.up.".count)), by: -1)
        case let id where id.hasPrefix("provider.down."):
            await moveProvider(String(id.dropFirst("provider.down.".count)), by: 1)
        case "provider.new": await toggleNewProvider()
        case "provider.chatgpt.signIn": signInChatGPT(newAccount: false)
        case "provider.chatgpt.otherAccount": signInChatGPT(newAccount: true)
        case "provider.chatgpt.cancel": chatGPTWork?.cancel()
        case "provider.chatgpt.signOut": signOutChatGPT()
        case "localOnly":
            defaults.set(on, forKey: WindowsSessionAssembly.localOnlyDefaultsKey)
            _ = outside.sessionPartsChanged()
        case "speech.enabled": await changeSpeech(on: on)
        case "speech.model": await changeSpeech(model: value)
        case "speech.language":
            guard let language = SpeechLanguage(rawValue: value) else { return }
            defaults.set(language.rawValue, forKey: SpeechLanguage.defaultsKey)
            _ = outside.sessionPartsChanged()
        case "followUp.enabled": defaults.set(on, forKey: WakeSettings.followUpEnabledKey)
        case "followUp.seconds": Int(value).map { defaults.set(WakeSettings(followUpSeconds: $0).followUpSeconds, forKey: WakeSettings.followUpSecondsKey) }
        case "voiceModel.kept":
            VoiceModelResidency.setKeepVoiceModelLoaded(on, in: defaults)
            await outside.voiceSettingsChanged()
        case "wake.enabled": await changeWake { $0.isEnabled = on }
        case "wake.phrases": await changeWake { $0.setPhrases(value.split(separator: ",").map(String.init)) }
        case "wake.sensitivity": if let value = WakeSensitivity(rawValue: value) { await changeWake { $0.sensitivity = value } }
        case "wake.test": await toggleWakeTest()
        case "sound.lowers": defaults.set(on, forKey: ListeningVolume.enabledKey)
        case "words": keep(words: value)
        case "replies.silent":
            defaults.set(on, forKey: WindowsSessionAssembly.silentModeDefaultsKey)
            await outside.setSilent(on)
        case let id where id.hasPrefix("voice.") || id.hasPrefix("answers."):
            guard let models = id.hasPrefix("voice.") ? voice : answers,
                  let command = WindowsVoiceModels.Command(String(id.drop { $0 != "." }.dropFirst())) else { return }
            await models.connect(changed: outside.sessionPartsChanged, moved: { [events] in events.yield(.voice) })
            await models.perform(command)
            await readPhases()
        case "shortcut.record": record(value)
        case "shortcut.restore":
            shortcutProblem = nil
            if let factory = WindowsShortcut.factory.first(where: isMine) {
                shortcut = factory
                defaults.removeObject(forKey: WindowsShortcut.defaultsKey)
            } else {
                shortcutProblem = why(.taken, WindowsShortcut.factory[0])
            }
        case "typing": TypingMode(rawValue: value).map { TypingSettings(mode: $0).save(to: defaults) }
        case "visibility": ActionVisibility(rawValue: value).map { ActionVisibilitySettings(visibility: $0).save(to: defaults) }
        case "confirm.restore": confirmations.save(.default)
        case "confirm.withoutShortcut":
            var preferences = confirmations.load()
            preferences.asksWithoutShortcut = on
            confirmations.save(preferences)
        case let id where id.hasPrefix("confirm."): ask(on, before: ConfirmationCategory(rawValue: String(id.dropFirst("confirm.".count))))
        case "theme":
            guard let theme = PillTheme(rawValue: value) else { return }
            PillThemeSettings(theme: theme).save(to: defaults)
            outside.setTheme(theme)
        case "permission.microphone": return await outside.openMicrophoneSettings()
        case "permission.hear": testMicrophone()
        case "privacy.history": PrivacySettings(useBrowserHistory: on).save(to: defaults)
        case "general.welcome": return await show(welcome: true)
        default: return
        }
        outside.update(SettingsLine.encode(lines))
    }

    /// What can change while nobody looks at the window.
    private func look() async {
        microphone = await outside.microphone()
        if computer == nil { computer = await outside.computer() }
        await readProvider()
    }

    /// The words are shown here and kept nowhere.
    private func testMicrophone() {
        guard hearing == nil else { return }
        heardMicrophone = .status(.plain, text("Fale alguma coisa…", "Say something…"))
        hearing = Task {
            let heard = await outside.hearMicrophone()
            hearing = nil
            heardMicrophone = switch heard {
            case nil: .status(.bad, text("Não foi possível testar o microfone.", "Couldn't test the microphone."))
            case let heard? where heard.level < Self.quietestVoice:
                .status(.bad, text("Não ouvi nada. Veja qual microfone está escolhido no sistema, e o volume dele.",
                                   "I heard nothing. Check which microphone the system uses, and its volume."))
            case let heard?:
                .status(.ok, heard.words.map { text("Ouvi: “\($0)”", "I heard: “\($0)”") } ?? text("Ouvi você.", "I heard you."))
            }
            outside.update(SettingsLine.encode(lines))
        }
    }

    /// With less than this the listening for the name does not notice a voice either.
    private static let quietestVoice: Float = 0.012

    var microphoneTest: [SettingsLine] {
        [.row(text("Testar o microfone", "Test the microphone"), text("Fale por alguns segundos. Nada é gravado.", "Speak for a few seconds. Nothing is recorded.")),
         heardMicrophone, hearing == nil ? .button("permission.hear", text("Testar", "Test")) : nil].compactMap { $0 }
    }

    private var confirmations: UserDefaultsConfirmationPreferencesStore { .init(defaults: defaults) }

    private func ask(_ on: Bool, before category: ConfirmationCategory?) {
        guard let category else { return }
        var preferences = confirmations.load()
        if on { preferences.asksBefore.insert(category) } else { preferences.asksBefore.remove(category) }
        confirmations.save(preferences)
    }
}

// MARK: - The provider

extension WindowsSettings {
    private func readProvider() async {
        let configuration = try? store.loadIfPresent() ?? ProvidersConfiguration()
        isUnreadable = configuration == nil
        providerList = configuration ?? ProvidersConfiguration()
        saved = isAdding ? WindowsProviderForm(new: true) : WindowsProviderForm(providerList, editing: editing)
        speech = configuration.flatMap(WindowsProviderForm.speech)
        // Once another provider takes its place, nothing else says which server its key is for. The one of this page has the last word.
        for entry in (configuration?.providers ?? []) + [saved.saved].compactMap({ $0 }) {
            if let ref = entry.secretRef { defaults.set(entry.baseURL?.absoluteString ?? "", forKey: Self.addressKey(ref)) }
        }
        await lookForKey()
        if form.kind.entry.type == .chatGPTSubscription { await loadChatGPTAccount() }
    }

    /// Of the provider that is chosen, not only of the saved one.
    private func lookForKey() async { hasSavedKey = await hasKey(form, in: (try? store.load()) ?? ProvidersConfiguration()) }

    /// One is saved that may go to the address of these fields.
    private func hasKey(_ form: WindowsProviderForm, in configuration: ProvidersConfiguration) async -> Bool {
        guard let ref = form.secretRef(in: configuration),
              form.mayUse(ref, in: configuration, typedFor: defaults.string(forKey: Self.addressKey(ref))) else { return false }
        return (try? await secrets.secret(for: ref)) ?? nil != nil
    }

    /// Where the address a key was typed for is kept.
    private static func addressKey(_ ref: SecretRef) -> String { "Versailles.keyAddress.\(ref.name)" }

    // MARK: The list of providers

    /// Turns a saved provider on or off: the app uses only the ones that are on, in the order of the list.
    private func setProviderEnabled(_ rawID: String, _ on: Bool) async {
        guard var configuration = try? store.load(), let index = configuration.providers.firstIndex(where: { $0.id.rawValue == rawID }) else { return }
        configuration.providers[index].enabled = on
        await storeProviderList(configuration)
    }

    /// Puts the fields on another provider of the list. What was typed for the one before is left.
    private func selectProvider(_ rawID: String) async {
        editing = ProviderID(rawValue: rawID)
        isAdding = false
        draft = nil
        cancelChatGPTWork(clearing: true)
        test?.cancel()
        (test, result) = (nil, nil)
        await readProvider()
    }

    /// Up or down inside its own group: the order the app uses when one fails (`ProvidersConfiguration.move`).
    private func moveProvider(_ rawID: String, by delta: Int) async {
        guard var configuration = try? store.load(), let entry = configuration.providers.first(where: { $0.id.rawValue == rawID }),
              let section = configuration.groupedForUI().first(where: { $0.group == entry.functionGroup }),
              let position = section.entries.first(where: { $0.provider.id == entry.id })?.indexInGroup else { return }
        configuration.move(providerID: entry.id, toIndex: position + delta)
        await storeProviderList(configuration)
    }

    /// "Adicionar provedor": the fields start a new one, saved as the last reserve of its group.
    private func toggleNewProvider() async {
        if isAdding { isAdding = false } else { (isAdding, editing) = (true, nil) }
        draft = nil
        cancelChatGPTWork(clearing: true)
        test?.cancel()
        (test, result) = (nil, nil)
        await readProvider()
    }

    /// Saves what the buttons of the list changed (on/off, order), and builds the session again.
    private func storeProviderList(_ configuration: ProvidersConfiguration) async {
        do { try store.save(configuration) } catch { return result = .status(.bad, notSaved) }
        await readProvider()
        _ = outside.sessionPartsChanged()
    }

    /// The saved providers, group by group, in the order the app uses them: the first is the primary, the rest reserves.
    private var providerListLines: [SettingsLine] {
        var lines: [SettingsLine] = []
        for section in providerList.groupedForUI() where !section.entries.isEmpty {
            lines.append(.group(providerGroupTitle(section.group)))
            // The one the app uses first is the first that is on: a disabled one is shown as such and keeps its place.
            var hasPrimary = false
            for entry in section.entries {
                let id = entry.provider.id.rawValue
                let title = entry.provider.displayName.flatMap { $0.isEmpty ? nil : $0 } ?? WindowsProviderForm.label(of: entry.provider)
                let role: String
                if entry.provider.enabled {
                    role = hasPrimary ? text("Reserva", "Reserve") : text("Principal", "Primary")
                    hasPrimary = true
                } else {
                    role = text("Desativado", "Disabled")
                }
                lines += [
                    .row(title, entry.provider.model.isEmpty ? role : "\(entry.provider.model) · \(role)"),
                    .toggle("provider.enabled.\(id)", entry.provider.enabled),
                    .button("provider.edit.\(id)", editing == entry.provider.id ? text("Editando", "Editing") : text("Editar", "Edit"), .link),
                ]
                if entry.indexInGroup > 0 { lines.append(.button("provider.up.\(id)", text("Subir", "Move Up"), .link)) }
                if entry.indexInGroup < section.entries.count - 1 { lines.append(.button("provider.down.\(id)", text("Descer", "Move Down"), .link)) }
            }
        }
        guard !providerList.providers.isEmpty else { return lines }
        lines.append(.group(text("Adicionar outro provedor", "Add another provider")))
        lines.append(.button("provider.new", isAdding ? text("Cancelar", "Cancel") : text("Adicionar", "Add"), .link))
        return lines
    }

    private func providerGroupTitle(_ group: ProviderFunctionGroup) -> String {
        switch group {
        case .decision: text("Decisão", "Decision")
        case .text: text("Texto", "Text")
        case .voice: text("Voz", "Voice")
        }
    }

    private var providerFormTitle: String {
        if isAdding { return text("Novo provedor", "New provider") }
        if editing != nil { return text("Editar provedor", "Edit provider") }
        return text("Seu provedor", "Your provider")
    }

    private func edit(_ change: (inout WindowsProviderForm) -> Void) async {
        var form = form
        let wasChatGPT = form.kind.entry.type == .chatGPTSubscription
        change(&form)
        let isChatGPT = form.kind.entry.type == .chatGPTSubscription
        draft = form == saved ? nil : form
        if wasChatGPT && !isChatGPT { cancelChatGPTWork(clearing: true) }
        // A test of what the fields no longer say is about something else.
        test?.cancel()
        (test, result) = (nil, nil)
        await lookForKey()
        if isChatGPT && !wasChatGPT {
            chatGPTPhase = .loading
            chatGPTMessage = nil
            await loadChatGPTAccount()
        }
    }

    // MARK: The ChatGPT account

    /// What the form says of the account, and the ways to sign in and out.
    private var chatGPTLines: [SettingsLine] {
        var lines: [SettingsLine] = [
            .row(text("Conta do ChatGPT", "ChatGPT account"), chatGPTStateText),
        ]
        switch chatGPTPhase {
        case .loading:
            break
        case .waiting:
            lines.append(.button("provider.chatgpt.cancel", text("Cancelar login", "Cancel Sign-In"), .link))
        case let .signedOut(lastEmail):
            lines.append(.button(
                "provider.chatgpt.signIn",
                chatGPTMessage == nil ? text("Entrar com ChatGPT", "Sign In with ChatGPT") : text("Tente de novo", "Try Again"), .link
            ))
            if lastEmail != nil {
                lines.append(.button(
                    "provider.chatgpt.otherAccount",
                    chatGPTNewAccount ? text("Usar conta anterior", "Use Previous Account") : text("Usar outra conta", "Use Another Account"), .link
                ))
            }
        case .connected:
            lines.append(.button("provider.chatgpt.signOut", text("Sair", "Sign Out"), .link))
        }
        if let chatGPTMessage {
            lines.append(.status(.bad, chatGPTMessage))
        } else if case .signedOut = chatGPTPhase {
            lines.append(.status(.plain, text("O login abre no navegador. Use seu plano para gerar texto sem chave de API.",
                                              "Sign-in opens in your browser. Use your plan to generate text without an API key.")))
        }
        return lines
    }

    private var chatGPTStateText: String {
        switch chatGPTPhase {
        case .loading: return text("Verificando conta…", "Checking account…")
        case .signedOut: return text("Desconectado", "Disconnected")
        case .waiting: return text("Continue no navegador…", "Continue in your browser…")
        case let .connected(email): return email ?? text("Conectado", "Connected")
        }
    }

    /// Reads the saved account. Does nothing during a sign-in or sign-out.
    private func loadChatGPTAccount() async {
        guard chatGPTWork == nil else { return }
        let serial = chatGPTSerial
        do {
            let account = try await outside.chatGPTAccount()
            guard chatGPTWork == nil, chatGPTSerial == serial else { return }
            showChatGPT(account)
            if case .connected = account { chatGPTMessage = nil }
        } catch {
            guard chatGPTWork == nil, chatGPTSerial == serial else { return }
            chatGPTPhase = .signedOut(lastEmail: nil)
            chatGPTMessage = chatGPTText(for: error)
        }
    }

    private func signInChatGPT(newAccount: Bool) {
        guard chatGPTWork == nil else { return }
        chatGPTNewAccount = newAccount
        chatGPTPhase = .waiting
        chatGPTMessage = nil
        let serial = chatGPTSerial
        chatGPTWork = Task {
            do {
                let account = try await outside.chatGPTSignIn(newAccount)
                guard chatGPTSerial == serial else { return }
                showChatGPT(account)
            } catch {
                guard chatGPTSerial == serial else { return }
                chatGPTMessage = chatGPTText(for: error)
                // The attempt failed, but an earlier session may still be there.
                if let account = try? await outside.chatGPTAccount() {
                    guard chatGPTSerial == serial else { return }
                    showChatGPT(account)
                } else {
                    chatGPTPhase = .signedOut(lastEmail: nil)
                }
            }
            guard chatGPTSerial == serial else { return }
            chatGPTWork = nil
            outside.update(SettingsLine.encode(lines))
        }
    }

    private func signOutChatGPT() {
        guard chatGPTWork == nil else { return }
        chatGPTPhase = .loading
        chatGPTMessage = nil
        let serial = chatGPTSerial
        chatGPTWork = Task {
            var confirmed = true
            do {
                confirmed = try await outside.chatGPTSignOut()
            } catch {
                guard chatGPTSerial == serial else { return }
                chatGPTMessage = chatGPTText(for: error)
            }
            guard chatGPTSerial == serial else { return }
            if !confirmed && chatGPTMessage == nil {
                chatGPTMessage = text("Você saiu neste computador, mas o ChatGPT não confirmou o encerramento. Se quiser garantir, desconecte o Versailles nos ajustes do ChatGPT.",
                                      "You signed out on this computer, but ChatGPT didn't confirm it. To be sure, disconnect Versailles in ChatGPT's settings.")
            }
            if let account = try? await outside.chatGPTAccount() {
                guard chatGPTSerial == serial else { return }
                showChatGPT(account)
            } else {
                chatGPTPhase = .signedOut(lastEmail: nil)
            }
            guard chatGPTSerial == serial else { return }
            chatGPTWork = nil
            outside.update(SettingsLine.encode(lines))
        }
    }

    /// Leaves behind the attempt in flight, so its result is not shown.
    private func cancelChatGPTWork(clearing: Bool) {
        chatGPTSerial &+= 1
        chatGPTWork?.cancel()
        chatGPTWork = nil
        if clearing {
            chatGPTMessage = nil
            chatGPTPhase = .loading
        }
    }

    private func showChatGPT(_ account: ChatGPTAccountState) {
        switch account {
        case let .connected(email): chatGPTPhase = .connected(email: email)
        case let .signedOut(lastEmail): chatGPTPhase = .signedOut(lastEmail: lastEmail)
        }
    }

    /// Why the account change did not finish, in the language of Settings and naming this computer.
    private func chatGPTText(for error: any Error) -> String {
        if let error = error as? ChatGPTSignInError {
            switch error {
            case .cancelled: return text("Login cancelado.", "Sign-in canceled.")
            case .timedOut: return text("O login passou de 5 minutos e foi encerrado. Tente de novo.", "Sign-in took longer than 5 minutes and was ended. Try again.")
            case .declined: return text("O acesso não foi autorizado no ChatGPT.", "Access wasn't authorized in ChatGPT.")
            case .planUseNotGranted: return chatGPTText(for: ChatGPTSubscriptionError.planUseNotGranted)
            case .wrongAccount:
                return text("Você entrou com outra conta do ChatGPT. Para trocar, saia e escolha “Usar outra conta”.",
                            "You signed in with a different ChatGPT account. To switch, sign out and choose “Use Another Account”.")
            case .invalidResponse:
                return text("A resposta do login não passou na verificação de segurança. Tente de novo.",
                            "The sign-in response didn't pass the security check. Try again.")
            case .exchangeFailed:
                return text("O ChatGPT não concluiu o login. Confira sua internet e tente de novo.",
                            "ChatGPT didn't complete the sign-in. Check your internet connection and try again.")
            case .browserUnavailable: return text("Não foi possível abrir o navegador.", "Couldn't open the browser.")
            case .callbackUnavailable:
                return text("Não foi possível preparar o retorno do navegador. Tente de novo.",
                            "Couldn't prepare the return from the browser. Try again.")
            }
        }
        if let error = error as? ChatGPTSubscriptionError {
            switch error {
            case .storageFailed:
                return text("Não foi possível acessar o login salvo no chaveiro do sistema. Tente de novo.",
                            "Couldn't access the sign-in saved in the system keychain. Try again.")
            case .signInRequired: return text("Entre de novo com o ChatGPT.", "Sign in with ChatGPT again.")
            case .planUseNotGranted:
                return text("O login funcionou, mas faltou permitir o uso do seu plano do ChatGPT. Entre de novo e aceite essa permissão.",
                            "You signed in, but you didn't allow the use of your ChatGPT plan. Sign in again and accept that permission.")
            case .planNotEligible:
                return text("O ChatGPT não liberou o uso do plano para esta conta. Confira seu plano, o workspace e a região, ou use uma chave de API.",
                            "ChatGPT doesn't allow plan use for this account. Check your plan, workspace, and region, or use an API key.")
            case .usageLimitReached:
                return text("Você chegou ao limite de uso do ChatGPT. Confira o limite do plano e o deste app nos ajustes de uso do ChatGPT.",
                            "You've reached your ChatGPT usage limit. Check the limits for your plan and for this app in ChatGPT's usage settings.")
            case .temporarilyUnavailable:
                return text("O ChatGPT está indisponível agora. Tente de novo em instantes.", "ChatGPT is unavailable right now. Try again in a moment.")
            case .incompleteResponse, .cutResponse:
                return text("O ChatGPT interrompeu a resposta antes do fim. Tente de novo.", "ChatGPT stopped the answer before the end. Try again.")
            case let .requestRejected(status, reason):
                if let reason {
                    return text("O ChatGPT recusou o pedido (\(status)): \(reason)", "ChatGPT rejected the request (\(status)): \(reason)")
                }
                return text("O ChatGPT recusou o pedido (\(status)). Confira o modelo escolhido.", "ChatGPT rejected the request (\(status)). Check the selected model.")
            }
        }
        return text("O ChatGPT não concluiu o login. Confira sua internet e tente de novo.",
                    "ChatGPT didn't complete the sign-in. Check your internet connection and try again.")
    }

    /// All of it or nothing, and then the test.
    private func save() async {
        guard test == nil else { return }
        guard let before = try? store.loadIfPresent() ?? ProvidersConfiguration() else { return isUnreadable = true }
        let form = form
        var added: ProviderID?
        do {
            let beforeIDs = Set(before.providers.map(\.id.rawValue))
            let after = try form.apply(to: before, hasKey: await hasKey(form, in: before))
            if form.kind.entry.type == .claudeCodeSubscription, !(await outside.acceptsClaudeRisk()) {
                return refuse("Sem aceitar o risco, nada foi salvo.", "Without accepting the risk, nothing was saved.")
            }
            try store.save(after)
            // A provider just added got its id and key name from the list: its typed key goes there.
            // A kind without an API key has no slot for one: its `secretRef` names the saved session instead.
            let new = form.isNew ? after.providers.first { !beforeIDs.contains($0.id.rawValue) } : nil
            let ref = form.kind.hasKey ? (new?.secretRef ?? form.secretRef(in: before)) : nil
            if let ref, !form.key.isEmpty {
                do { try await secrets.setSecret(Secret(form.key), for: ref) } catch {
                    try store.save(before)
                    return refuse("O Windows não guardou a chave, e nada foi alterado.", "Windows did not store the key, and nothing was changed.")
                }
            }
            added = new?.id
        } catch WindowsProviderForm.Problem.noModel {
            return refuse("Escolha ou digite o modelo antes de salvar.", "Choose or enter the model before saving.")
        } catch WindowsProviderForm.Problem.model {
            return result = .status(.bad, badModel)
        } catch WindowsProviderForm.Problem.address {
            return refuse("Endereço não aceito. Use https://, sem espaços. http:// só vale para este computador.",
                          "Address not accepted. Use https://, without spaces. http:// only works for this computer.")
        } catch WindowsProviderForm.Problem.exists {
            return refuse("Esse provedor já está na lista.", "That provider is already in the list.")
        } catch {
            return result = .status(.bad, notSaved)
        }
        draft = nil
        if let added { (editing, isAdding) = (added, false) }
        await readProvider()
        _ = outside.sessionPartsChanged()
        guard let entry = saved.saved else { return }
        result = .status(.plain, text("Testando…", "Testing…"))
        test = Task {
            let report = await outside.test(entry)
            guard !Task.isCancelled else { return }
            (test, result) = (nil, .status(report.isSuccess ? .ok : .bad, report.messagePtBR))
            outside.update(SettingsLine.encode(lines))
        }
    }

    private func refuse(_ portuguese: String, _ english: String) { result = .status(.bad, text(portuguese, english)) }
    private var notSaved: String {
        text("Não deu para salvar. Veja se há espaço no disco e tente de novo.", "Could not save. Check the space on the disk and try again.")
    }
    private var badModel: String {
        text("Esse nome de modelo não é aceito. Use letras, números e . _ : / @ + -, sem espaços.",
             "That model name is not accepted. Use letters, numbers and . _ : / @ + -, without spaces.")
    }

    private var providerStatus: SettingsLine {
        if isUnreadable {
            let file = store.fileURL.path.replacingOccurrences(of: "/", with: "\\")
            return .status(.bad, text("Não deu para ler os provedores salvos, então nada muda. O arquivo é \(file)",
                                      "The saved providers could not be read, so nothing changes. The file is \(file)"))
        }
        return result ?? .status(.plain, draft == nil ? "" : text("Ainda não salvo", "Not saved yet"))
    }

    private var providersPage: [SettingsLine] {
        let form = form, kind = form.kind
        var lines: [SettingsLine] = [
            .page(.providers, title: text("Provedores", "Providers"),
                  detail: text("Quem entende o pedido e escreve as respostas. Pode receber seu comando, textos e imagens da tela.",
                               "Who understands the request and writes the answers. It may get your command, texts and images of the screen.")),
        ]
        if welcome {
            lines.append(.note(text("Boas-vindas ao Versailles! Escolha seu provedor, cole a chave e clique em Salvar e testar. Depois, veja o atalho na seção Atalho.",
                                    "Welcome to Versailles! Choose your provider, paste the key and click Save and test. Then see your shortcut in the Shortcut section.")))
        }
        lines += providerListLines
        lines += [
            .group(providerFormTitle),
            .row(text("Provedor", "Provider")),
            .list("provider.type", value: form.label, width: 318, form.choices.map { .init(value: $0.label, title: text($0.portuguese, $0.english)) }),
            .row(text("Modelo", "Model")),
            .text("provider.model", value: form.model, width: 318, hint: text("Nome do modelo", "Model name")),
        ]
        if kind.entry.type == .chatGPTSubscription {
            lines += chatGPTLines
        }
        if kind.hasKey {
            lines += [
                .row(text("Chave de API", "API key"), text("Fica guardada no Gerenciador de Credenciais do Windows.", "Kept in the Windows Credential Manager.")),
                .secret("provider.key", typed: !form.key.isEmpty,
                        hint: hasSavedKey ? text("Chave salva. Deixe em branco para manter.", "Key saved. Leave blank to keep it.") : ""),
            ]
        }
        if kind.hasAddress {
            lines += [
                .row(text("Endereço da API", "API address")),
                .text("provider.address", value: form.address, width: 318, hint: kind.label == "openAICompatible" ? "https://" : text("Endereço padrão", "Default address")),
            ]
        }
        if form.service != nil {
            lines += [
                .row(text("Usar a mesma chave para decidir", "Use the same key to decide"),
                     text("Decidir é escolher o que fazer na tela.", "Deciding is choosing what to do on the screen.")),
                .toggle("provider.decides", form.decides),
            ]
        }
        return lines + [.row(""), providerStatus, .button("provider.save", text("Salvar e testar", "Save and test"), .main)] + [
            .group(text("Modo local", "Local mode")),
            .row(text("Usar só o modo local, sem internet", "Use only local mode, no internet"),
                 text("Comandos simples, como abrir um app ou rolar a página, funcionam. Pedidos que precisam de um modelo, não. A transcrição e a voz são escolhidas à parte.",
                      "Simple commands, like opening an app or scrolling the page, work. Requests that need a model don't. Transcription and voice are chosen separately.")),
            .toggle("localOnly", defaults.bool(forKey: WindowsSessionAssembly.localOnlyDefaultsKey)),
        ]
    }
}

// MARK: - The voice

extension WindowsSettings {
    private func readPhases() async { (voicePhase, answersPhase) = (await voice.phase, await answers?.phase ?? .idle) }

    private func lookAtVoice() async {
        await readPhases()
        outside.update(SettingsLine.encode(lines))
    }

    /// There is where to send the sound to.
    private var canHearOnline: Bool { speech?.baseURL != nil || saved.saved.map(WindowsProviderForm.lends) ?? false }

    private func changeSpeech(on: Bool? = nil, model: String? = nil) async {
        guard canHearOnline, let before = try? store.load() else { return }
        do {
            try store.save(WindowsProviderForm.speech(on: on, model: model, in: before))
            refusedSpeech = nil
            _ = outside.sessionPartsChanged()
        } catch {
            refusedSpeech = (model, error is WindowsProviderForm.Problem ? badModel : notSaved)
        }
        await readProvider()
    }

    private func keep(words typed: String) {
        let entries = typed.split { $0 == "," || $0.isNewline }.map { PersonalWords.cleaned(String($0)) }, words = PersonalWords(entries)
        words.save(in: defaults)
        leftWordsOut = !Set(entries.filter { PersonalWords.problem(with: $0) != .noLetter }.map(PersonalWords.key))
            .isSubset(of: words.words.map(PersonalWords.key))
        _ = outside.sessionPartsChanged()
    }

    private func changeWake(_ change: (inout WakeSettings) -> Void) async {
        var wake = WakeSettings.load(from: defaults)
        change(&wake)
        // With no phrase left there is nothing to call it by.
        if wake.phrases.isEmpty { wake.setPhrases(WakeSettings.suggestedPhrases(preferredLanguages: languages)) }
        wake.save(to: defaults)
        if wakeTest.isTesting {
            if wake.isActive { wakeTest.test.settingsChanged(wake, isCommonWord: { _ in true }) } else { await stopWakeTest() }
        }
        await outside.voiceSettingsChanged()
    }

    // MARK: The test of calling by name

    /// "Acionar pela voz" on and a model on this computer: only then is there anything to listen to.
    private func canTestWake(_ wake: WakeSettings) -> Bool { voice.inUse != nil && wake.isActive }

    /// What the name listening heard, with the settings as they are now.
    private func hearForWakeTest(_ report: WakeHearingReport) {
        guard wakeTest.isTesting else { return }
        // Without the spelling dictionaries of the system no word can be told apart from a name: no misheard form is offered.
        wakeTest.test.hear(report.hearing, minimum: report.minimumLevel, settings: WakeSettings.load(from: defaults),
                           isCommonWord: { _ in true })
        outside.update(SettingsLine.encode(lines))
    }

    private func toggleWakeTest() async {
        if wakeTest.isTesting { return await stopWakeTest() }
        guard canTestWake(WakeSettings.load(from: defaults)) else { return }
        wakeTest = WakeTestRun(isTesting: true, test: WakeVoiceTest())
        wakeTestTimer?.cancel()
        let sleep = outside.sleep
        wakeTestTimer = Task { [weak self] in
            do {
                try await sleep(WakeVoiceTest.patience)
                guard !Task.isCancelled else { return }
                await self?.wakeTestPatienceEnded()
                try await sleep(WakeVoiceTest.limit - WakeVoiceTest.patience)
                guard !Task.isCancelled else { return }
                await self?.endWakeTestByTime()
            } catch {}
        }
        await outside.setWakeTest(true)
    }

    private func wakeTestPatienceEnded() {
        guard wakeTest.isTesting else { return }
        wakeTest.test.patienceEnded()
        outside.update(SettingsLine.encode(lines))
    }

    /// The test went on for as long as it may (`WakeVoiceTest.limit`).
    private func endWakeTestByTime() async {
        guard wakeTest.isTesting else { return }
        await stopWakeTest()
        outside.update(SettingsLine.encode(lines))
    }

    private func stopWakeTest() async {
        wakeTestTimer?.cancel()
        wakeTestTimer = nil
        guard wakeTest.isTesting else { return }
        wakeTest.isTesting = false
        await outside.setWakeTest(false)
    }

    /// Only with a model on this computer: what is said to nobody goes nowhere else.
    private func wakeLines(_ wake: WakeSettings) -> [SettingsLine] {
        guard voice.inUse != nil else { return [] }
        var lines: [SettingsLine] = [
            .row(text("Manter a voz sempre pronta", "Keep voice always ready"),
                 text("Responde mais rápido ao apertar o atalho, mas ocupa cerca de 1 GB de memória o tempo todo.",
                      "Responds faster when you press the shortcut, but takes about 1 GB of memory all the time.")),
            .toggle("voiceModel.kept", VoiceModelResidency.keepVoiceModelLoaded(in: defaults)),
        ]
        #if os(Linux)
        lines += [
            .group(WakeSettingsText.title(preferredLanguages: languages)),
            .row(WakeSettingsText.toggle(preferredLanguages: languages),
                 text("Diga “Versailles, abre o YouTube” sem apertar nada. O microfone fica ligado enquanto o app está aberto, e tudo é conferido neste computador: nenhum áudio sai daqui antes de você chamar.",
                      "Say “Versailles, open YouTube” without pressing anything. The microphone stays on while the app is open, and everything is checked on this computer: no audio leaves it before you call.")),
            .toggle("wake.enabled", wake.isEnabled),
        ]
        if wake.isEnabled {
            lines += [
                .row(WakeSettingsText.phrasesTitle(preferredLanguages: languages), text("Separadas por vírgula. Só valem no começo da fala.",
                                                                                        "Separated by commas. Only at the start of what you say.")),
                .text("wake.phrases", value: wake.phrases.joined(separator: ", "), width: 260, hint: ""),
                .row(WakeSettingsText.sensitivityTitle(preferredLanguages: languages)),
                .list("wake.sensitivity", value: wake.sensitivity.rawValue, width: 200,
                      WakeSensitivity.allCases.map { .init(value: $0.rawValue, title: WakeSettingsText.sensitivity($0, preferredLanguages: languages)) }),
            ]
        }
        if wake.isActive {
            lines += wakeTestLines(wake)
        }
        #endif
        return lines
    }

    #if os(Linux)
    /// "Testar a voz": whether the microphone, the words and the name come through. Nothing is carried out during the test.
    private func wakeTestLines(_ wake: WakeSettings) -> [SettingsLine] {
        let name = wake.phrases.first ?? "Versailles", run = wakeTest
        var lines: [SettingsLine] = [
            .row(WakeSettingsText.testTitle(preferredLanguages: languages),
                 WakeSettingsText.testHint(isTesting: run.isTesting, name: name, preferredLanguages: languages)),
            .button("wake.test", WakeSettingsText.testButton(isTesting: run.isTesting, preferredLanguages: languages)),
        ]
        guard run.isTesting else { return lines }
        let test = run.test
        lines += [
            .row(WakeSettingsText.testMicrophone(preferredLanguages: languages)),
            .status(test.isHeard ? .ok : .plain, WakeSettingsText.testMicrophoneState(isHeard: test.isHeard, preferredLanguages: languages)),
            .row(WakeSettingsText.testWords(preferredLanguages: languages)),
            .status(test.words.isEmpty ? .plain : .ok, test.words.isEmpty ? WakeSettingsText.testNoWords(preferredLanguages: languages) : test.words),
            .row(WakeSettingsText.testName(preferredLanguages: languages)),
            .status(test.name == .recognized ? .ok : .plain, WakeSettingsText.testNameState(test.name, preferredLanguages: languages)),
        ]
        if test.isTooLow {
            lines.append(.note(onLinux(WakeSettingsText.voiceTooLow(preferredLanguages: languages))))
        }
        return lines
    }
    #endif

    private var voicePage: [SettingsLine] {
        let wake = WakeSettings.load(from: defaults)
        var lines: [SettingsLine] = [.page(.voice, title: text("Voz", "Voice")), .group(text("Voz neste computador", "Voice on this computer"))]
        lines += modelLines(voicePhase, of: voice) + wakeLines(wake) + [.group(text("Voz pela internet", "Voice over the internet"))] + speechLines
        lines += [
            .group(text("Enquanto você fala", "While you speak")),
            .row(SpeechLanguage.settingTitle(preferredLanguages: languages)),
            .list("speech.language", value: SpeechLanguage.current(in: defaults).rawValue, width: 200,
                  SpeechLanguage.allCases.map { .init(value: $0.rawValue, title: $0.title(preferredLanguages: languages)) }),
            .row(text("Continuar ouvindo depois do pedido", "Keep listening after a request"),
                 text("Fale de novo sem usar o atalho.", "Speak again without using the shortcut.")),
            .list("followUp.seconds", value: String(wake.followUpSeconds), width: 140,
                  Set([15, 30, 60, 120, 300, wake.followUpSeconds]).sorted().map { .init(value: String($0), title: time($0)) }),
            .toggle("followUp.enabled", wake.followUpEnabled),
            .row(text("Abaixar o som enquanto você fala", "Lower the sound while you speak"),
                 text("Ajuda o Versailles a ouvir você com música.", "Helps Versailles hear you over music.")),
            .toggle("sound.lowers", ListeningVolume.rule(defaults: defaults)()),
            .row(text("Palavras que você usa", "Words you use"),
                 text("Nomes que ele escreve errado, separados por vírgula. Só valem na voz pela internet.",
                      "Names it misspells, separated by commas. Only the voice over the internet uses them.")),
            .text("words", value: PersonalWords.load(from: defaults).words.joined(separator: ", "), width: 260, hint: ""),
        ]
        if leftWordsOut {
            lines += [.row(""), .status(.bad, text("Nem todas entraram: são até \(PersonalWords.maximumCount) palavras, de até \(PersonalWords.maximumLength) letras.",
                                                   "Some were left out: up to \(PersonalWords.maximumCount) words, of up to \(PersonalWords.maximumLength) letters."))]
        }
        return lines + [
            .group(text("Respostas", "Replies")),
        ] + (answers.map { modelLines(answersPhase, of: $0, "answers") } ?? []) + [
            .row(text("Modo silencioso", "Silent mode"), text("Desativa as respostas faladas.", "Turns off spoken replies.")),
            .toggle("replies.silent", defaults.bool(forKey: WindowsSessionAssembly.silentModeDefaultsKey)),
        ]
    }

    private func time(_ seconds: Int) -> String {
        switch seconds {
        case 60: text("1 minuto", "1 minute")
        case let seconds where seconds.isMultiple(of: 60): text("\(seconds / 60) minutos", "\(seconds / 60) minutes")
        default: text("\(seconds) segundos", "\(seconds) seconds")
        }
    }

    /// One download or removal at a time: until it ends, the other models only go in and out of use.
    func modelLines(_ phase: WindowsVoiceModels.Phase, of voice: WindowsVoiceModels, _ page: String = "voice") -> [SettingsLine] {
        voice.models.flatMap { model -> [SettingsLine] in
            let isAnswers = page == "answers"
            let name = isAnswers ? text("Voz natural", "Natural voice") : model.name
            let speed = isAnswers ? text("Em português e inglês. Sem ela, a voz é a do sistema.", "In Portuguese and English. Without it, the voice is the system's.")
                : model == .fluidPro ? text("Mais preciso, mais lento.", "More accurate, slower.") : text("Rápido.", "Fast.")
            let size = "\(model.downloadBytes / 1_000_000) MB"
            if case .downloading(model.id, let percent) = phase {
                return [.row(name, "\(speed) \(text("Baixando \(percent)% de \(size).", "Downloading \(percent)% of \(size)."))"), .progress(percent),
                        .button("\(page).cancel", text("Cancelar", "Cancel"))]
            }
            var lines: [SettingsLine] = [.row(name, "\(speed) \(size). \(isAnswers ? text("O texto não sai deste computador.", "The text does not leave this computer.") : text("O áudio não sai deste computador.", "The audio does not leave this computer."))")]
            if phase == .removing(model.id) { return lines + [.status(.plain, text("Removendo…", "Removing…"))] }
            if case .failed(model.id, let failure) = phase { lines.append(.status(.bad, failure.text(preferredLanguages: languages))) }
            let isFree = phase.model == nil
            guard voice.isInstalled(model) else {
                return isFree ? lines + [.button("\(page).get:\(model.id)", text("Baixar", "Download"))] : lines
            }
            if voice.inUse == model {
                lines += [.status(.ok, text("Em uso", "In use")), .button("\(page).off", text("Não usar", "Do not use"))]
            } else {
                lines.append(.button("\(page).use:\(model.id)", text("Usar", "Use")))
            }
            return isFree ? lines + [.button("\(page).remove:\(model.id)", text("Remover", "Remove"))] : lines
        }
    }

    private var speechLines: [SettingsLine] {
        let title = text("Usar seu provedor como reserva", "Use your provider as a reserve")
        guard canHearOnline else {
            return [.row(title, saved.saved == nil
                ? text("Salve antes um provedor, na seção Provedores.", "Save a provider first, in the Providers section.")
                : text("O Versailles não sabe mandar áudio para o seu provedor.", "Versailles does not know how to send audio to your provider."))]
        }
        return [
            .row(title, text("Quando não há modelo neste computador, ou ele falha. O áudio é enviado ao provedor.",
                             "When there is no model on this computer, or it fails. The audio is sent to the provider.")),
            .text("speech.model", value: refusedSpeech?.model ?? speech?.model ?? "", width: 150, hint: WindowsProviderForm.speechModel),
            .toggle("speech.enabled", speech?.enabled ?? false),
        ] + (refusedSpeech.map { [.row(""), .status(.bad, $0.why)] } ?? [])
    }
}

// MARK: - The shortcut

extension WindowsSettings {
    private var savedShortcut: WindowsShortcut? { defaults.string(forKey: WindowsShortcut.defaultsKey).flatMap(WindowsShortcut.init) }

    private func isMine(_ shortcut: WindowsShortcut) -> Bool { outside.setShortcut(shortcut, name(of: shortcut)) }
    private func name(of shortcut: WindowsShortcut) -> String { shortcut.names(languages).joined(separator: "+") }

    private func record(_ value: String) {
        // It has only begun: until the keys come the page stays as it is, or the window would make it again and give up on them.
        guard let pressed = WindowsShortcut(value) else { return }
        shortcutProblem = nil
        if let refusal = pressed.refusal() ?? (isMine(pressed) ? nil : .taken) { return shortcutProblem = why(refusal, pressed) }
        shortcut = pressed
        if pressed == WindowsShortcut.factory[0] { defaults.removeObject(forKey: WindowsShortcut.defaultsKey) }
        else { defaults.set(pressed.text, forKey: WindowsShortcut.defaultsKey) }
    }

    private func why(_ refusal: WindowsShortcut.Refusal, _ refused: WindowsShortcut) -> String {
        let name = name(of: refused)
        return switch refusal {
        case .keys:
            text("Essa combinação é do Windows ou dos programas. Use duas entre Ctrl, Alt e Shift com outra tecla, ou só uma de F1 a F11.",
                 "That combination belongs to Windows or to the programs. Use two of Ctrl, Alt and Shift with another key, or one of F1 to F11 alone.")
        case let .types(character):
            text("No seu teclado, \(name) escreve “\(character)”. Tente outra combinação.", "On your keyboard, \(name) types “\(character)”. Try another combination.")
        case .taken where refused.key == 0:
            text("Outro programa já usa essa combinação com \(name). Tente outra.", "Another program already uses that combination with \(name). Try another.")
        case .taken:
            text("Outro programa já usa \(name). Tente outra combinação.", "Another program already uses \(name). Try another combination.")
        }
    }

    private var shortcutPage: [SettingsLine] {
        var lines: [SettingsLine] = [
            .page(.shortcut, title: text("Atalho", "Shortcut"),
                  detail: text("Abre a barra do Versailles em qualquer programa. Ela já começa ouvindo, e você também pode digitar.",
                               "Opens the Versailles bar in any program. It is already listening, and you can type too.")),
            .group(text("Atalho atual", "Current shortcut")),
            shortcut.map { .keys($0.names(languages)) }
                ?? .row(text("Nenhum", "None"), text("Outros programas já usam os de fábrica. Grave um seu.", "Other programs already use the default ones. Record your own.")),
            .row(text("Trocar atalho", "Change the shortcut"),
                 text("Vale na hora. Se outro programa já usa a combinação, você é avisado aqui.",
                      "Takes effect right away. If another program already uses it, you are told here.")),
            .recorder("shortcut.record", text("Gravar outro", "Record another"), recording: text("Pressione as teclas…", "Press the keys…")),
        ]
        let saved = savedShortcut
        if saved != nil { lines.append(.button("shortcut.restore", text("Voltar ao padrão", "Restore the default"))) }
        // The saved one is not in force: another program took it since, or a new keyboard writes with it.
        let problem = shortcutProblem ?? saved.flatMap { $0 == shortcut ? nil : why($0.refusal() ?? .taken, $0) }
        return problem.map { lines + [.row(""), .status(.bad, $0)] } ?? lines
    }
}

// MARK: - The pages

extension WindowsSettings {
    #if os(Windows)
    func text(_ portuguese: String, _ english: String) -> String { appText(portuguese, english, preferredLanguages: languages) }
    #else
    func text(_ portuguese: String, _ english: String) -> String { onLinux(appText(portuguese, english, preferredLanguages: languages)) }
    #endif

    /// Every page, as the window draws them.
    var lines: [SettingsLine] {
        [.window(title: text("Configurações do Versailles", "Versailles Settings"))] + SettingsSection.allCases.flatMap { section in
            switch section {
            case .providers: providersPage
            case .voice: voicePage
            case .shortcut: shortcutPage
            case .actions: actionsPage
            case .confirmations: confirmationsPage
            case .appearance: appearancePage
            case .permissions: permissionsPage
            case .privacy: privacyPage
            case .general: generalPage
            }
        }
    }

    /// The choice the app comes with has a mark.
    private func option<Value: RawRepresentable<String>>(
        _ id: String, _ value: Value, now: Value, factory: Value, _ title: String, _ detail: String, sample: SettingsLine.Sample = .none
    ) -> SettingsLine {
        .option(id, value: value.rawValue, on: value.rawValue == now.rawValue, title: title, detail: detail,
                badge: value.rawValue == factory.rawValue ? text("Padrão", "Default") : "", sample: sample, word: sample == .none ? "" : text("Ouvindo", "Listening"))
    }

    private var actionsPage: [SettingsLine] {
        let typing = TypingSettings.load(from: defaults).mode, visibility = ActionVisibilitySettings.load(from: defaults).visibility
        return [
            .page(.actions, title: text("Ações", "Actions")),
            .group(text("Como escrever", "How to type")),
            option("typing", TypingMode.fastTyping, now: typing, factory: TypingSettings.defaultMode, text("Digitar rápido", "Type quickly"),
                   text("Escreve na tela em ritmo rápido para você acompanhar o texto aparecendo.",
                        "Types on screen at a fast pace so you can watch the text appear.")),
            option("typing", TypingMode.paste, now: typing, factory: TypingSettings.defaultMode, text("Só colar", "Paste only"),
                   text("Insere o texto de uma vez, sem digitar nem alterar sua área de transferência.",
                        "Inserts the text all at once, without typing or changing your clipboard.")),
            .note(text("Textos acima de 800 caracteres e programas que bloqueiam a inserção entram de uma vez pelo teclado.",
                       "Text longer than 800 characters, and programs that block insertion, get the text all at once from the keyboard.")),
            .group(text("Onde agir", "Where to act")),
            option("visibility", ActionVisibility.foreground, now: visibility, factory: ActionVisibilitySettings.defaultVisibility,
                   text("Agir na frente da tela", "Act in the foreground"),
                   text("Traz o programa para a frente e mostra o cursor azul antes de clicar.",
                        "Brings the program to the front and shows the blue pointer before clicking.")),
            option("visibility", ActionVisibility.background, now: visibility, factory: ActionVisibilitySettings.defaultVisibility,
                   text("Preferir segundo plano", "Prefer the background"),
                   text("Age sem tirar o foco da sua janela nem mostrar o cursor sempre que possível.",
                        "Acts without taking focus from your window or showing the pointer whenever possible.")),
            .note(text("Se a ação precisar de teclado ou mouse, o programa vem para a frente. Clicar ou digitar pausa o Versailles.",
                       "If an action needs the keyboard or mouse, the program comes to the front. Clicking or typing pauses Versailles.")),
        ]
    }

    private var confirmationsPage: [SettingsLine] {
        typealias Shared = ConfirmationPreferencesStrings
        let locale = OnboardingLocale.system(preferredLanguages: languages), preferences = confirmations.load()
        // Written for the Mac: its keys and its programs.
        func here(_ text: String) -> String {
            #if os(Linux)
            return onLinux(text)
            #else
            return [("Cmd+W", "Ctrl+W"), ("Cmd+Q", "Alt+F4"), ("Ajustes do Sistema", "Configurações do Windows"), ("System Settings", "Windows Settings"),
             ("o app Senhas", "um gerenciador de senhas"), ("opening Passwords", "opening a password manager"),
             ("to Trash", "to the Recycle Bin"), ("the Trash", "the Recycle Bin")].reduce(text) { $0.replacingOccurrences(of: $1.0, with: $1.1) }
            #endif
        }
        return [
            .page(.confirmations, title: Shared.tabTitle(locale: locale), detail: Shared.sectionFooter(locale: locale)),
            .group(Shared.sectionTitle(locale: locale)),
            .button("confirm.restore", Shared.restore(locale: locale), .link),
        ] + ConfirmationCategory.allCases.flatMap { category -> [SettingsLine] in
            [.row(here(Shared.title(category, locale: locale)), here(Shared.example(category, locale: locale))),
             .toggle("confirm.\(category.rawValue)", preferences.asks(before: category))]
                // Asked about already while the line above is on.
                + (category != .sendOrPublish || preferences.asks(before: category) ? [] : [
                    .row(Shared.withoutShortcutTitle(locale: locale), Shared.withoutShortcutDetails(isCovered: false, locale: locale)),
                    .toggle("confirm.withoutShortcut", preferences.asksWithoutShortcut),
                ])
        } + [
            .group(Shared.blockedTitle(locale: locale)),
            .row(Shared.blockedDetails(locale: locale), Shared.blockedFooter(locale: locale)),
        ]
    }

    private var appearancePage: [SettingsLine] {
        let theme = PillThemeSettings.load(from: defaults).theme, factory = PillThemeSettings.defaultTheme
        return [
            .page(.appearance, title: text("Aparência", "Appearance"),
                  detail: text("A barra que aparece quando o Versailles está ativo. A mudança é imediata.",
                               "The bar that appears while Versailles is active. The change takes effect right away.")),
            .group(text("Tema da barra", "Bar theme")),
            option("theme", PillTheme.liquidGlass, now: theme, factory: factory, text("Como o Windows", "Same as Windows"),
                   text("Vidro claro ou escuro, conforme o tema do Windows.", "Light or dark glass, following the Windows theme."), sample: .both),
            option("theme", PillTheme.dark, now: theme, factory: factory, text("Escuro", "Dark"),
                   text("Vidro escuro, sempre.", "Always dark glass."), sample: .dark),
            option("theme", PillTheme.light, now: theme, factory: factory, text("Claro", "Light"),
                   text("Vidro claro, sempre.", "Always light glass."), sample: .light),
            .note(text("Com os efeitos de transparência desligados no Windows, a barra usa fundo sólido.",
                       "With transparency effects off in Windows, the bar has a solid background.")),
        ]
    }

    #if os(Windows)
    private var permissionsPage: [SettingsLine] {
        let allowed = SettingsLine.status(.ok, text("Liberado", "Allowed"))
        let hears: SettingsLine = switch microphone {
        case .granted: allowed
        case .denied, .restricted: .status(.bad, text("Bloqueado", "Blocked"))
        case .notDetermined, .unknown: .status(.plain, text("Nenhum microfone encontrado", "No microphone found"))
        }
        return [
            .page(.permissions, title: text("Permissões", "Permissions")),
            .group(text("O que o Windows libera", "What Windows allows")),
            .row(text("Microfone", "Microphone"), text("Para ouvir seus pedidos.", "To hear your requests.")),
            hears,
            .button("permission.microphone", text("Abrir no Windows", "Open in Windows")),
        ] + (microphone == .granted ? microphoneTest : []) + [
            .row(text("Ler a tela, clicar e digitar", "Read the screen, click and type"),
                 text("O Windows não pede permissão para isto.", "Windows asks for no permission for this.")),
            allowed,
            .note(text("O Windows não deixa o Versailles mexer em programas abertos como administrador.",
                       "Windows does not let Versailles act on programs opened as administrator.")),
        ]
    }
    #else
    private var permissionsPage: [SettingsLine] { linuxPermissionsPage(microphone, test: microphone == .granted ? microphoneTest : []) }
    #endif

    private var privacyPage: [SettingsLine] {
        [
            .page(.privacy, title: text("Privacidade", "Privacy")),
            .group(text("O que ele pode ler", "What it may read")),
            .row(text("Usar o histórico do navegador", "Use browser history"),
                 text("Para abrir sites pelo nome. A leitura é só neste computador e nada sai dele.",
                      "To open sites by name. It is read only on this computer, and nothing leaves it.")),
            .toggle("privacy.history", PrivacySettings.isUsingBrowserHistory(in: defaults)),
        ]
    }

    private var generalPage: [SettingsLine] {
        let about = computer.map { computer in
            let memory = (Double(computer.physicalMemoryBytes) / 1_073_741_824).rounded()
            #if os(Windows)
            return "\(computer.chip), \(Int(memory)) GB, Windows \(computer.osVersion.patch >= 22_000 ? 11 : 10)"
            #else
            return "\(computer.chip), \(Int(memory)) GB, \(computer.osName) \(computer.osVersion.major).\(String(computer.osVersion.minor + 100).dropFirst())"
            #endif
        }
        return [
            .page(.general, title: text("Geral", "General")),
            .group(text("Sobre", "About")),
            .row("Versailles", outside.version.map { text("Versão \($0)", "Version \($0)") } ?? text("Versão de desenvolvimento", "Development version")),
            .row(text("Este computador", "This computer"), about ?? ""),
            .row(text("Assistente inicial", "Welcome guide"), text("Refaz a primeira configuração.", "Goes through the first setup again.")),
            .button("general.welcome", text("Abrir", "Open")),
        ]
    }
}
