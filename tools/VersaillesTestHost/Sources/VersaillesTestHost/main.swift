import AppKit
import Darwin
import Foundation
import TestHostProtocol

@MainActor
final class TestHostAppDelegate: NSObject, NSApplicationDelegate {
    private let logger = TestHostLogger()
    private var server: TestHostServer?
    private var signalSources: [DispatchSourceSignal] = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)

        let srv = TestHostServer(logger: logger)
        do {
            try srv.start()
            server = srv
        } catch {
            logger.log("ERROR", "Failed to start Unix socket server: \(error)")
            NSApp.terminate(nil)
            return
        }

        installSignalHandlers()
    }

    func applicationWillTerminate(_ notification: Notification) {
        server?.stop()
    }

    private func installSignalHandlers() {
        for sig in [SIGTERM, SIGINT] {
            signal(sig, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            source.setEventHandler { [weak self] in
                self?.logger.log("INFO", "Received signal \(sig); shutting down.")
                self?.server?.stop()
                NSApp.terminate(nil)
            }
            source.resume()
            signalSources.append(source)
        }
    }
}

@main
struct VersaillesTestHostMain {
    @MainActor
    static func main() {
        let app = NSApplication.shared
        let delegate = TestHostAppDelegate()
        app.delegate = delegate
        app.run()
    }
}
