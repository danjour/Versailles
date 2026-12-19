import AppKit
import VersaillesCore
import VersaillesMac

@MainActor
final class MenuController: NSObject, NSApplicationDelegate {
    private let idleDemo = CommandLine.arguments.contains("--demo-idle")
    private var once: Bool { idleDemo || CommandLine.arguments.contains("--demo") }
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let activate = NSMenuItem(title: "Ativar demonstração", action: #selector(toggle), keyEquivalent: "")
    private lazy var overlay = NotchOverlay(onStop: { [weak self] in self?.stop() },
                                            onRetry: { [weak self] in self?.start() })
    private var demo: Task<Void, Never>?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let menu = NSMenu()
        activate.target = self
        menu.addItem(activate)
        menu.addItem(withTitle: "Preferências…", action: nil, keyEquivalent: ",").isEnabled = false
        menu.addItem(.separator())
        menu.addItem(withTitle: "Sair do Versailles", action: #selector(NSApplication.terminate(_:)),
                     keyEquivalent: "q")
        item.menu = menu
        updateIcon(.idle)
        if once {
            let agent = Bundle.main.object(forInfoDictionaryKey: "LSUIElement") as? Bool
            print("Dobra accessory=\(NSApp.activationPolicy() == .accessory) LSUIElement=\(agent == true)")
            start()
        }
    }

    private func updateIcon(_ state: AgentState) {
        item.button?.image = MenuIcon.image(for: state)
        item.button?.toolTip = "Versailles · \(state.dobraTitle)"
        if once { print("Dobra state=\(state.rawValue) template=\(item.button?.image?.isTemplate == true)") }
    }

    @objc private func toggle() {
        if demo == nil { start() } else { stop() }
    }

    private func start() {
        demo?.cancel()
        activate.title = "Parar demonstração"
        demo = Task {
            do {
                try await playDemo()
                try Task.checkCancellation()
                await finish()
            } catch {
                // Stop and retry own the replacement task and its UI.
            }
        }
    }

    private func stop() {
        demo?.cancel()
        demo = Task { await finish() }
    }

    private func finish() async {
        await overlay.hide()
        guard !Task.isCancelled else { return }
        updateIcon(.idle)
        activate.title = "Ativar demonstração"
        if once {
            do { try await Task.sleep(for: .milliseconds(850)) } catch { return }
            report()
            NSApp.terminate(nil)
        }
        demo = nil
    }

    private func report() {
        guard once else { return }
        let panels = NSApp.windows.compactMap { $0 as? NSPanel }.filter { $0.isVisible && $0.level == .screenSaver }
        let interactive = panels.filter { !$0.ignoresMouseEvents }
        let nonactivating = panels.allSatisfy { $0.styleMask.contains(.nonactivatingPanel) && !$0.canBecomeKey }
        let focus = panels.contains { $0.isKeyWindow || $0.isMainWindow }
        print("Dobra panels=\(panels.count) interactive=\(interactive.count) nonactivating=\(nonactivating)"
              + " focus=\(focus) active=\(NSApp.isActive)")
    }

    private func show(_ state: AgentState, detail: String? = nil) async throws {
        try Task.checkCancellation()
        updateIcon(state)
        await overlay.show(state: state, detail: detail)
    }

    private func playDemo() async throws {
        try await show(.idle)
        try await Task.sleep(for: idleDemo ? .seconds(20) : .milliseconds(1200))
        report()
        if idleDemo { return }
        try await show(.listening)
        for sample in 0..<60 {
            let t = Double(sample) / 30
            let level = 0.1 + 0.88 * pow(abs(sin(3.3 * t)), 0.7) * (0.68 + 0.32 * cos(21 * t))
            overlay.updateAudioLevel(Float(level))
            try await Task.sleep(for: .milliseconds(33))
        }
        report()
        try await show(.thinking)
        try await Task.sleep(for: .milliseconds(1450))
        try await show(.acting)
        try await Task.sleep(for: .milliseconds(450))
        let screen = NSScreen.main?.frame ?? .zero
        let top = NSScreen.screens.first?.frame.maxY ?? 0
        let target = Rect(x: screen.midX + 64, y: top - screen.midY, width: 96, height: 36)
        await overlay.highlight(target, style: .pulse)
        await overlay.showPointerIntent(at: target.center)
        try await Task.sleep(for: .milliseconds(1650))
        report()
        try Task.checkCancellation()
        updateIcon(.awaitingConfirmation)
        let request = ConfirmationRequest(
            id: UUID(), summary: "Simular envio do e-mail?", risk: .medium,
            step: ActionStep(id: UUID(), action: .click(target: .point(target.center), button: .left, count: 1),
                             origin: .user), expiresAt: Date().addingTimeInterval(once ? 3 : 10))
        let inspection = Task {
            guard once else { return }
            do { try await Task.sleep(for: .seconds(1)) } catch { return }
            report()
        }
        let accepted = await overlay.requestConfirmation(request)
        inspection.cancel()
        if once { print("Dobra confirmed=\(accepted) simulated=true") }
        if accepted {
            try await show(.idle, detail: "Envio simulado")
            try await Task.sleep(for: .milliseconds(1200))
        } else {
            try await show(.interrupted, detail: "Nenhum envio")
            try await Task.sleep(for: .milliseconds(1500))
        }
        try await show(.error, detail: "Sem conexão · simulação")
        try await Task.sleep(for: .milliseconds(2200))
        report()
    }
}
