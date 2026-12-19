import AppKit
import Foundation
import VersaillesCore
import VersaillesPlatform

/// Pure helpers for validating and sorting application references without touching `NSWorkspace`.
public enum ApplicationResolutionHelper: Sendable {
    /// Returns whether an input string looks like a reverse-DNS bundle identifier.
    public static func looksLikeBundleID(_ identifier: String) -> Bool {
        let trimmed = identifier.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains("/"), !trimmed.contains(" ") else { return false }
        let parts = trimmed.split(separator: ".", omittingEmptySubsequences: false)
        return parts.count >= 2 && parts.allSatisfy { !$0.isEmpty }
    }

    /// Validates that a URL has a non-empty scheme before opening it via `NSWorkspace`.
    public static func validateURL(_ url: URL) throws {
        guard let scheme = url.scheme, !scheme.isEmpty else {
            throw VersaillesError.invalidInput("URL must include a scheme: \(url.absoluteString)")
        }
    }

    /// Outcome of comparing a running process found by PID against an expected `AppRef`.
    public enum PIDMatchResult: Equatable, Sendable {
        case match
        case mismatch(reason: String)
    }

    /// Verifies that a live process found by PID matches the expected bundle ID (or name when bundle ID is absent).
    public static func verifyPIDIdentity(
        expected: AppRef,
        actualBundleID: String?,
        actualName: String?
    ) -> PIDMatchResult {
        if let expectedBundle = expected.bundleID, !expectedBundle.isEmpty {
            guard let actualBundleID, actualBundleID == expectedBundle else {
                let found = actualBundleID ?? actualName ?? "<unknown>"
                return .mismatch(
                    reason: "PID \(expected.pid) belongs to '\(found)', expected bundle '\(expectedBundle)'"
                )
            }
            return .match
        }

        let expectedName = expected.name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !expectedName.isEmpty {
            guard let actualName, actualName.caseInsensitiveCompare(expectedName) == .orderedSame else {
                let found = actualName ?? actualBundleID ?? "<unknown>"
                return .mismatch(
                    reason: "PID \(expected.pid) belongs to '\(found)', expected '\(expectedName)'"
                )
            }
        }
        return .match
    }

    /// Normalizes and deterministically sorts running applications by name then PID.
    public static func sortedApps(_ apps: [AppRef]) -> [AppRef] {
        apps.sorted { lhs, rhs in
            let order = lhs.name.localizedCaseInsensitiveCompare(rhs.name)
            if order != .orderedSame { return order == .orderedAscending }
            return lhs.pid < rhs.pid
        }
    }
}

/// Manages macOS applications via `NSWorkspace`.
public final class WorkspaceApplicationController: ApplicationController, @unchecked Sendable {
    private let workspace: NSWorkspace

    public init(workspace: NSWorkspace = .shared) {
        self.workspace = workspace
    }

    /// Opens an application by bundle identifier, absolute `.app` path, or display name.
    public func open(application: String) async throws -> AppRef {
        try Task.checkCancellation()
        let trimmed = application.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw VersaillesError.invalidInput("Application name must not be empty")
        }

        guard let appURL = resolveApplicationURL(for: trimmed) else {
            throw VersaillesError.invalidInput("Application not found: \(trimmed)")
        }

        let config = NSWorkspace.OpenConfiguration()
        config.activates = true

        do {
            let running = try await workspace.openApplication(at: appURL, configuration: config)
            return Self.makeAppRef(from: running, fallbackName: trimmed)
        } catch is CancellationError {
            throw VersaillesError.cancelled
        } catch {
            throw VersaillesError.providerUnavailable("Failed to open application '\(trimmed)': \(error.localizedDescription)")
        }
    }

    /// Opens a URL in its default macOS handler.
    public func open(url: URL) async throws {
        try Task.checkCancellation()
        try ApplicationResolutionHelper.validateURL(url)

        let config = NSWorkspace.OpenConfiguration()
        config.activates = true

        do {
            _ = try await workspace.open(url, configuration: config)
        } catch is CancellationError {
            throw VersaillesError.cancelled
        } catch {
            throw VersaillesError.providerUnavailable("Failed to open URL '\(url.absoluteString)': \(error.localizedDescription)")
        }
    }

    /// Activates an already running application matching PID, bundle ID or name.
    ///
    /// Fails with `VersaillesError.invalidInput` if `app.pid` is currently owned by a different app.
    public func activate(_ app: AppRef) async throws {
        try Task.checkCancellation()
        guard let target = try findRunningApplication(matching: app) else {
            throw VersaillesError.invalidInput("Application is not running: \(app.name)")
        }
        guard !target.isTerminated else {
            throw VersaillesError.invalidInput("Application is terminated: \(app.name)")
        }
        guard target.activate() else {
            throw VersaillesError.providerUnavailable("Failed to activate application: \(app.name)")
        }
    }

    /// Returns regular user-visible running applications sorted by name then PID.
    public func runningApplications() async throws -> [AppRef] {
        try Task.checkCancellation()
        let apps = workspace.runningApplications
            .filter { $0.activationPolicy == .regular && !$0.isTerminated }
            .map { Self.makeAppRef(from: $0, fallbackName: $0.bundleIdentifier ?? "pid-\($0.processIdentifier)") }
        return ApplicationResolutionHelper.sortedApps(apps)
    }

    private func resolveApplicationURL(for identifier: String) -> URL? {
        let fileManager = FileManager.default
        if identifier.hasPrefix("/") || identifier.hasSuffix(".app") {
            let url = URL(fileURLWithPath: identifier)
            if fileManager.fileExists(atPath: url.path) {
                return url
            }
        }

        if let url = workspace.urlForApplication(withBundleIdentifier: identifier) {
            return url
        }

        if let runningURL = workspace.runningApplications.first(where: {
            !$0.isTerminated && $0.localizedName?.caseInsensitiveCompare(identifier) == .orderedSame
        })?.bundleURL {
            return runningURL
        }

        let bundleName = identifier.hasSuffix(".app") ? identifier : "\(identifier).app"
        let searchRoots = [
            URL(fileURLWithPath: "/Applications", isDirectory: true),
            URL(fileURLWithPath: "/System/Applications", isDirectory: true),
            URL(fileURLWithPath: "/System/Applications/Utilities", isDirectory: true),
            fileManager.homeDirectoryForCurrentUser.appendingPathComponent("Applications", isDirectory: true),
        ]

        for root in searchRoots {
            let direct = root.appendingPathComponent(bundleName, isDirectory: true)
            if fileManager.fileExists(atPath: direct.path) {
                return direct
            }
            guard let children = try? fileManager.contentsOfDirectory(
                at: root,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]
            ) else {
                continue
            }
            if let match = children.first(where: {
                $0.lastPathComponent.caseInsensitiveCompare(bundleName) == .orderedSame
            }) {
                return match
            }
        }

        return nil
    }

    private func findRunningApplication(matching app: AppRef) throws -> NSRunningApplication? {
        if let byPID = NSRunningApplication(processIdentifier: app.pid), !byPID.isTerminated {
            let match = ApplicationResolutionHelper.verifyPIDIdentity(
                expected: app,
                actualBundleID: byPID.bundleIdentifier,
                actualName: byPID.localizedName
            )
            if case let .mismatch(reason) = match {
                throw VersaillesError.invalidInput("Cannot activate recycled PID: \(reason)")
            }
            return byPID
        }
        if let bundleID = app.bundleID,
           let byBundle = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
            .first(where: { !$0.isTerminated }) {
            return byBundle
        }
        return workspace.runningApplications.first { running in
            !running.isTerminated &&
            running.localizedName?.caseInsensitiveCompare(app.name) == .orderedSame
        }
    }

    private static func makeAppRef(from running: NSRunningApplication, fallbackName: String) -> AppRef {
        AppRef(
            bundleID: running.bundleIdentifier,
            name: running.localizedName ?? fallbackName,
            pid: running.processIdentifier
        )
    }
}
