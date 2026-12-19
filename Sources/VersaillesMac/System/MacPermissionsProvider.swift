import AppKit
import ApplicationServices
import AVFoundation
import CoreGraphics
import Foundation
import Speech
import VersaillesCore
import VersaillesPlatform

// Value of kAXTrustedCheckOptionPrompt, copied literally because the C global is not annotated
// as concurrency-safe to Swift 6. It has been stable since the API was introduced.
private let axTrustedCheckOptionPromptKey = "AXTrustedCheckOptionPrompt"

/// Reads and requests macOS privacy permissions without ever automating the approval UI.
public struct MacPermissionsProvider: PermissionsProvider, Sendable {
    private let urlOpener: @Sendable (URL) -> Void
    private let osVersion: OSVersion

    public init() {
        self.init(
            urlOpener: { url in
                _ = NSWorkspace.shared.open(url)
            },
            osVersion: Self.currentOSVersion()
        )
    }

    init(urlOpener: @escaping @Sendable (URL) -> Void, osVersion: OSVersion) {
        self.urlOpener = urlOpener
        self.osVersion = osVersion
    }

    public func status(_ permission: Permission) async -> PermissionStatus {
        switch permission {
        case .accessibility:
            // AXIsProcessTrusted is Boolean: macOS does not expose not-determined vs denied here.
            // `.unknown` remains fail-closed because callers require an explicit `.granted`.
            return Self.preflightPermissionStatus(granted: AXIsProcessTrusted())
        case .screenRecording:
            return Self.preflightPermissionStatus(granted: CGPreflightScreenCaptureAccess())
        case .inputMonitoring:
            return Self.preflightPermissionStatus(granted: CGPreflightListenEventAccess())
        case .microphone:
            return Self.permissionStatus(AVCaptureDevice.authorizationStatus(for: .audio))
        case .speechRecognition:
            return Self.permissionStatus(SFSpeechRecognizer.authorizationStatus())
        }
    }

    public func request(_ permission: Permission) async -> PermissionStatus {
        switch permission {
        case .accessibility:
            let options = [axTrustedCheckOptionPromptKey: true] as CFDictionary
            _ = AXIsProcessTrustedWithOptions(options)
            return await status(permission)
        case .screenRecording:
            _ = CGRequestScreenCaptureAccess()
            return await status(permission)
        case .inputMonitoring:
            _ = CGRequestListenEventAccess()
            return await status(permission)
        case .microphone:
            guard Bundle.main.object(forInfoDictionaryKey: "NSMicrophoneUsageDescription") != nil else {
                // AVFoundation traps when a bundle requests microphone access without its usage string.
                return await status(permission)
            }
            let granted = await withCheckedContinuation { continuation in
                AVCaptureDevice.requestAccess(for: .audio) { granted in
                    continuation.resume(returning: granted)
                }
            }
            return granted ? .granted : await status(permission)
        case .speechRecognition:
            guard Bundle.main.object(forInfoDictionaryKey: "NSSpeechRecognitionUsageDescription") != nil else {
                // Speech traps when a bundle requests authorization without its usage string.
                return await status(permission)
            }
            let speechStatus = await withCheckedContinuation { continuation in
                SFSpeechRecognizer.requestAuthorization { status in
                    continuation.resume(returning: status)
                }
            }
            return Self.permissionStatus(speechStatus)
        }
    }

    public func openSystemSettings(for permission: Permission) async {
        guard let url = Self.settingsURL(for: permission, osVersion: osVersion) else { return }
        urlOpener(url)
    }

    static func currentOSVersion() -> OSVersion {
        let version = ProcessInfo.processInfo.operatingSystemVersion
        return OSVersion(major: version.majorVersion, minor: version.minorVersion, patch: version.patchVersion)
    }

    /// The user-visible panel family for diagnostics. The deep-link anchor is stable even when
    /// macOS 27 renamed the ordinary-app control surface.
    static func accessibilityPanelName(osVersion: OSVersion) -> String {
        guard osVersion.major >= 27 else { return "Accessibility" }
        return osVersion.minor >= 3 ? "System & App Protection Override" : "Device Control and Data Access"
    }

    static func settingsURL(for permission: Permission, osVersion: OSVersion) -> URL? {
        let anchor: String
        switch permission {
        case .accessibility:
            // Verified on macOS 27.2.1 and 27.3: Privacy_Accessibility is the ordinary-app
            // control surface (Device Control and Data Access before 27.3, System & App
            // Protection Override in 27.3). Privacy_AccessibilityApps appears only in 27.3 and is
            // the entitlement-only assistive-apps surface, so it is intentionally not used here.
            _ = accessibilityPanelName(osVersion: osVersion)
            anchor = "Privacy_Accessibility"
        case .screenRecording:
            anchor = "Privacy_ScreenCapture"
        case .microphone:
            anchor = "Privacy_Microphone"
        case .speechRecognition:
            anchor = "Privacy_SpeechRecognition"
        case .inputMonitoring:
            anchor = "Privacy_ListenEvent"
        }
        return URL(string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?\(anchor)")
    }

    static func preflightPermissionStatus(granted: Bool) -> PermissionStatus {
        granted ? .granted : .unknown
    }

    static func permissionStatus(_ status: AVAuthorizationStatus) -> PermissionStatus {
        switch status {
        case .authorized: return .granted
        case .denied: return .denied
        case .notDetermined: return .notDetermined
        case .restricted: return .restricted
        @unknown default: return .unknown
        }
    }

    static func permissionStatus(_ status: SFSpeechRecognizerAuthorizationStatus) -> PermissionStatus {
        switch status {
        case .authorized: return .granted
        case .denied: return .denied
        case .notDetermined: return .notDetermined
        case .restricted: return .restricted
        @unknown default: return .unknown
        }
    }
}
