import AppKit
import Foundation

/// Optional harmless benchmark measuring `NSWorkspace` launch-to-frontmost time for Calculator.
@MainActor
enum CalculatorBenchmark {
    static let bundleID = "com.apple.calculator"

    static func run(timeoutSeconds: Double = 10.0) -> CalculatorMeasurement {
        let workspace = NSWorkspace.shared
        guard let appURL = workspace.urlForApplication(withBundleIdentifier: bundleID) else {
            return CalculatorMeasurement(
                calculatorURL: nil,
                alreadyRunningBefore: false,
                launched: false,
                launchToFrontmostMs: nil,
                terminatedAfterTest: false,
                error: "Calculator.app not found via NSWorkspace."
            )
        }

        let alreadyRunning = !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true

        final class Box: @unchecked Sendable {
            var app: NSRunningApplication?
            var error: Error?
            var finished = false
        }
        let box = Box()

        let startNanos = MonotonicClock.nowNanos()
        workspace.openApplication(at: appURL, configuration: config) { runningApp, err in
            box.app = runningApp
            box.error = err
            box.finished = true
        }

        let deadline = MonotonicClock.nowNanos() + UInt64(timeoutSeconds * 1_000_000_000)
        var frontmostNanos: UInt64?
        while MonotonicClock.nowNanos() < deadline {
            if workspace.frontmostApplication?.bundleIdentifier == bundleID {
                frontmostNanos = MonotonicClock.nowNanos()
                break
            }
            if box.finished && box.error != nil {
                break
            }
            RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 0.005))
        }

        let elapsed = frontmostNanos.map { MonotonicClock.elapsedMillis(from: startNanos, to: $0) }
        var terminated = false

        // Only close Calculator if this test launched it.
        if !alreadyRunning, let app = box.app ?? NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first {
            terminated = app.terminate()
            let termDeadline = MonotonicClock.nowNanos() + 3_000_000_000
            while !app.isTerminated && MonotonicClock.nowNanos() < termDeadline {
                RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 0.02))
            }
            terminated = app.isTerminated
        }

        return CalculatorMeasurement(
            calculatorURL: appURL.path,
            alreadyRunningBefore: alreadyRunning,
            launched: box.app != nil || alreadyRunning,
            launchToFrontmostMs: elapsed,
            terminatedAfterTest: terminated,
            error: box.error?.localizedDescription
        )
    }
}
