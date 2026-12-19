import AppKit
import CoreGraphics
import Foundation

/// Errors thrown when a safety guard stops event injection.
enum SpikeAbort: Error, CustomStringConvertible {
    case noFrontmostApp
    case focusLost(frontPID: Int32, expectedPID: Int32, isKeyWindow: Bool)
    case timeBudgetExceeded(elapsedSeconds: Double)
    case missingPrimaryScreen
    case tapUnavailable
    case targetOutOfBounds(CGPoint)

    var description: String {
        switch self {
        case .noFrontmostApp:
            return "Aborted: NSWorkspace.frontmostApplication returned nil."
        case let .focusLost(frontPID, expectedPID, isKeyWindow):
            return "Aborted: focus guard tripped (frontPID=\(frontPID), expectedPID=\(expectedPID), isKeyWindow=\(isKeyWindow))."
        case let .timeBudgetExceeded(elapsed):
            return String(format: "Aborted: exceeded max injection budget of %.1fs (elapsed=%.2fs).", HandsSpikeConfig.maxInjectionDurationSeconds, elapsed)
        case .missingPrimaryScreen:
            return "Aborted: no NSScreen available for coordinate conversion."
        case .tapUnavailable:
            return "Aborted: listen-only CGEventTap could not be created."
        case let .targetOutOfBounds(pt):
            return "Aborted: computed target point (\(pt.x), \(pt.y)) is outside the test window bounds."
        }
    }
}

/// Custom text field that ignores `cancelOperation` (Escape) so untagged Escape probes do not exit editing.
@MainActor
final class SpikeTextField: NSTextField {
    override func cancelOperation(_ sender: Any?) {
        // Intentionally swallow Escape inside the spike window during kill-switch tests.
    }
}

/// Minimal AppKit window containing only a status label, a button, and a text field.
@MainActor
final class TestWindowController: NSObject, NSWindowDelegate, NSTextFieldDelegate {
    let window: NSWindow
    let statusLabel: NSTextField
    let testButton: NSButton
    let textField: SpikeTextField

    private(set) var clickCount = 0
    private(set) var lastClickNanos: UInt64?
    private(set) var lastTextChangeNanos: UInt64?
    private(set) var firstTextChangeNanos: UInt64?
    private(set) var lastCommandASelectionNanos: UInt64?

    override init() {
        let contentRect = NSRect(x: 0, y: 0, width: 460, height: 220)
        window = NSWindow(
            contentRect: contentRect,
            styleMask: [.titled, .closable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        window.title = "Versailles HandsSpike"
        window.isReleasedWhenClosed = false

        statusLabel = NSTextField(labelWithString: "Ready — automated test window (self-only).")
        statusLabel.frame = NSRect(x: 24, y: 170, width: 412, height: 24)
        statusLabel.font = .systemFont(ofSize: 13, weight: .medium)

        testButton = NSButton(title: "Test Click Target", target: nil, action: nil)
        testButton.bezelStyle = .rounded
        testButton.frame = NSRect(x: 130, y: 108, width: 200, height: 40)

        textField = SpikeTextField(string: "")
        textField.placeholderString = "Unicode typing & Cmd+A target"
        textField.frame = NSRect(x: 24, y: 42, width: 412, height: 32)
        textField.font = .systemFont(ofSize: 14)

        super.init()

        window.delegate = self
        testButton.target = self
        testButton.action = #selector(buttonClicked)
        textField.delegate = self

        if let contentView = window.contentView {
            contentView.addSubview(statusLabel)
            contentView.addSubview(testButton)
            contentView.addSubview(textField)
        }
    }

    @objc private func buttonClicked() {
        let now = MonotonicClock.nowNanos()
        clickCount += 1
        lastClickNanos = now
        statusLabel.stringValue = "Button clicked \(clickCount) time(s)."
    }

    func controlTextDidChange(_ obj: Notification) {
        let now = MonotonicClock.nowNanos()
        if firstTextChangeNanos == nil {
            firstTextChangeNanos = now
        }
        lastTextChangeNanos = now
    }

    func resetClickState() {
        clickCount = 0
        lastClickNanos = nil
    }

    func resetTextState() {
        textField.stringValue = ""
        firstTextChangeNanos = nil
        lastTextChangeNanos = nil
        lastCommandASelectionNanos = nil
    }

    /// Brings the spike window to the front and waits until it is key and frontmost.
    func bringToFrontAndVerify(timeoutSeconds: Double = 3.0) -> Bool {
        NSApp.setActivationPolicy(.regular)
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)

        return pumpRunLoop(timeoutSeconds: timeoutSeconds) {
            NSWorkspace.shared.frontmostApplication?.processIdentifier == getpid()
                && NSApp.keyWindow === self.window
                && self.window.isVisible
        }
    }

    func closeWindow() {
        window.orderOut(nil)
        window.close()
        pumpRunLoop(timeoutSeconds: 0.1) { false }
    }

    /// Hard safety guard executed before every single CGEvent post.
    func assertFrontmostAndKey(startedAtNanos: UInt64) throws {
        let elapsedSeconds = MonotonicClock.elapsedMillis(from: startedAtNanos, to: MonotonicClock.nowNanos()) / 1000.0
        if elapsedSeconds > HandsSpikeConfig.maxInjectionDurationSeconds {
            throw SpikeAbort.timeBudgetExceeded(elapsedSeconds: elapsedSeconds)
        }

        guard let frontApp = NSWorkspace.shared.frontmostApplication else {
            throw SpikeAbort.noFrontmostApp
        }
        let myPID = getpid()
        let isKey = (NSApp.keyWindow === window) && window.isVisible
        guard frontApp.processIdentifier == myPID && isKey else {
            throw SpikeAbort.focusLost(
                frontPID: frontApp.processIdentifier,
                expectedPID: myPID,
                isKeyWindow: isKey
            )
        }
    }

    /// Converts an AppKit view's center point into CGEvent global coordinates (top-left origin on primary display).
    func cgCenter(of view: NSView) throws -> CGPoint {
        guard let primaryScreen = NSScreen.screens.first(where: { $0.frame.origin == .zero }) ?? NSScreen.screens.first else {
            throw SpikeAbort.missingPrimaryScreen
        }
        let rectInWindow = view.convert(view.bounds, to: nil)
        let rectOnScreen = window.convertToScreen(rectInWindow)
        let appKitCenter = CGPoint(x: rectOnScreen.midX, y: rectOnScreen.midY)
        let cgPoint = CGPoint(
            x: appKitCenter.x,
            y: primaryScreen.frame.maxY - appKitCenter.y
        )
        let winCG = try windowBoundsInCG()
        guard winCG.contains(cgPoint) else {
            throw SpikeAbort.targetOutOfBounds(cgPoint)
        }
        return cgPoint
    }

    /// Converts the test window frame into CGEvent global coordinates.
    func windowBoundsInCG() throws -> CGRect {
        guard let primaryScreen = NSScreen.screens.first(where: { $0.frame.origin == .zero }) ?? NSScreen.screens.first else {
            throw SpikeAbort.missingPrimaryScreen
        }
        let f = window.frame
        return CGRect(
            x: f.minX,
            y: primaryScreen.frame.maxY - f.maxY,
            width: f.width,
            height: f.height
        )
    }

    /// Pumps the main RunLoop in short slices until `condition()` returns true or timeout elapses.
    @discardableResult
    func pumpRunLoop(timeoutSeconds: Double, stepSeconds: Double = 0.002, until condition: () -> Bool) -> Bool {
        let deadline = MonotonicClock.nowNanos() + UInt64(timeoutSeconds * 1_000_000_000)
        while MonotonicClock.nowNanos() < deadline {
            if condition() { return true }
            let next = Date(timeIntervalSinceNow: stepSeconds)
            RunLoop.main.run(mode: .default, before: next)
        }
        return condition()
    }
}
