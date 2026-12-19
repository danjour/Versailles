import ApplicationServices
import CoreGraphics
import Foundation

/// Queries and optionally prompts for macOS TCC permissions from inside `VersaillesTestHost.app`.
public enum PermissionChecker {
    public static func currentStatus(activeJobCount: Int, queuedJobCount: Int) -> TestHostStatus {
        let axTrusted = AXIsProcessTrusted()
        let screenAccess = CGPreflightScreenCaptureAccess()
        let listenAccess = CGPreflightListenEventAccess()
        let postAccess = CGPreflightPostEventAccess()
        let tapOK = probeListenOnlyTap()

        let sessionDict = CGSessionCopyCurrentDictionary() as? [String: Any]
        let onConsole = sessionDict?[kCGSessionOnConsoleKey as String] as? Bool
        let loginDone = sessionDict?[kCGSessionLoginDoneKey as String] as? Bool
        let managerName = runShortCommand("/bin/launchctl", arguments: ["managername"]) ?? "unknown"

        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]

        return TestHostStatus(
            version: TestHostPaths.version,
            bundleIdentifier: Bundle.main.bundleIdentifier ?? "unknown",
            executablePath: CommandLine.arguments.first ?? "VersaillesTestHost",
            pid: getpid(),
            uid: getuid(),
            launchctlManagerName: managerName,
            guiSessionOnConsole: onConsole,
            guiSessionLoginDone: loginDone,
            axIsProcessTrusted: axTrusted,
            screenCaptureAccess: screenAccess,
            listenEventAccess: listenAccess,
            postEventAccess: postAccess,
            sessionListenOnlyTapCreated: tapOK,
            activeJobCount: activeJobCount,
            queuedJobCount: queuedJobCount,
            allowlistFilePath: TestHostPaths.allowlistFileURL.path,
            repoRootPath: TestHostPaths.repoRootURL.path,
            timestampISO8601: formatter.string(from: Date())
        )
    }

    /// Triggers standard macOS permission requests so the app appears in System Settings lists.
    /// Does NOT automate or bypass user approval.
    public static func requestAllPermissions() {
        let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
        _ = CGRequestScreenCaptureAccess()
        _ = CGRequestListenEventAccess()
        _ = CGRequestPostEventAccess()
    }

    private static func probeListenOnlyTap() -> Bool {
        let mask: CGEventMask = (1 << CGEventType.keyDown.rawValue)
        let callback: CGEventTapCallBack = { _, _, event, _ in
            Unmanaged.passUnretained(event)
        }
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .listenOnly,
            eventsOfInterest: mask,
            callback: callback,
            userInfo: nil
        ) else {
            return false
        }
        CGEvent.tapEnable(tap: tap, enable: false)
        CFMachPortInvalidate(tap)
        return true
    }

    private static func runShortCommand(_ path: String, arguments: [String]) -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        let out = Pipe()
        process.standardOutput = out
        process.standardError = Pipe()
        do {
            try process.run()
            let data = out.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else { return nil }
            return String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
        } catch {
            return nil
        }
    }
}
