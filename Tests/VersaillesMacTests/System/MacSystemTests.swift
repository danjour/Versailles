import AVFoundation
import Foundation
import Speech
import Testing
import VersaillesCore
import VersaillesPlatform
@testable import VersaillesMac

@Test func macPermissionSettingsURLsUseExpectedPrivacyAnchors() {
    let version = OSVersion(major: 27, minor: 3, patch: 0)
    let expected: [Permission: String] = [
        .accessibility: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_Accessibility",
        .screenRecording: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_ScreenCapture",
        .microphone: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_Microphone",
        .speechRecognition: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_SpeechRecognition",
        .inputMonitoring: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_ListenEvent",
    ]

    for (permission, url) in expected {
        #expect(MacPermissionsProvider.settingsURL(for: permission, osVersion: version)?.absoluteString == url)
    }
    #expect(MacPermissionsProvider.settingsURL(for: .accessibility, osVersion: version)?.absoluteString.contains("Privacy_AccessibilityApps") == false)
}

@Test func macAccessibilityPanelNamesReflectMacOS27Renames() {
    #expect(MacPermissionsProvider.accessibilityPanelName(osVersion: OSVersion(major: 27, minor: 3, patch: 0)) == "System & App Protection Override")
    #expect(MacPermissionsProvider.accessibilityPanelName(osVersion: OSVersion(major: 27, minor: 2, patch: 1)) == "Device Control and Data Access")
    #expect(MacPermissionsProvider.accessibilityPanelName(osVersion: OSVersion(major: 14, minor: 0, patch: 0)) == "Accessibility")
}

@Test func macBooleanPreflightPermissionMappingIsFailClosedUnknown() {
    #expect(MacPermissionsProvider.preflightPermissionStatus(granted: true) == .granted)
    #expect(MacPermissionsProvider.preflightPermissionStatus(granted: false) == .unknown)
}

@Test func macPermissionStatusMappingsCoverAllFrameworkStates() {
    #expect(MacPermissionsProvider.permissionStatus(AVAuthorizationStatus.authorized) == .granted)
    #expect(MacPermissionsProvider.permissionStatus(AVAuthorizationStatus.denied) == .denied)
    #expect(MacPermissionsProvider.permissionStatus(AVAuthorizationStatus.notDetermined) == .notDetermined)
    #expect(MacPermissionsProvider.permissionStatus(AVAuthorizationStatus.restricted) == .restricted)

    #expect(MacPermissionsProvider.permissionStatus(SFSpeechRecognizerAuthorizationStatus.authorized) == .granted)
    #expect(MacPermissionsProvider.permissionStatus(SFSpeechRecognizerAuthorizationStatus.denied) == .denied)
    #expect(MacPermissionsProvider.permissionStatus(SFSpeechRecognizerAuthorizationStatus.notDetermined) == .notDetermined)
    #expect(MacPermissionsProvider.permissionStatus(SFSpeechRecognizerAuthorizationStatus.restricted) == .restricted)
}

private final class URLRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var urls: [URL] = []

    func record(_ url: URL) {
        lock.lock()
        urls.append(url)
        lock.unlock()
    }

    func recorded() -> [URL] {
        lock.lock()
        defer { lock.unlock() }
        return urls
    }
}

@Test func macPermissionsProviderOpensSettingsThroughInjectedOpenerOnly() async {
    let recorder = URLRecorder()
    let provider = MacPermissionsProvider(
        urlOpener: { url in recorder.record(url) },
        osVersion: OSVersion(major: 27, minor: 3, patch: 0)
    )

    await provider.openSystemSettings(for: .accessibility)
    await provider.openSystemSettings(for: .inputMonitoring)

    #expect(recorder.recorded().map(\.absoluteString) == [
        "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_Accessibility",
        "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_ListenEvent",
    ])
}

@Test func macHardwareProfileReportsCurrentMachineBasics() async {
    let info = await MacHardwareProfileProvider().current()

    #expect(!info.chip.isEmpty)
    #expect(info.chip != "unknown")
    #expect(!info.architecture.isEmpty)
    #expect(info.physicalMemoryBytes > 0)
    #expect(info.osName == "macOS")
    #expect(info.osVersion.major >= 14)
    if info.architecture == "arm64" {
        #expect(info.hasNeuralEngine)
        #expect((info.performanceCores ?? 0) + (info.efficiencyCores ?? 0) > 0)
    }
}

@Test func macHardwareSysctlHelpersReadStableValues() {
    #expect(MacHardwareProfileProvider.sysctlString("hw.machine")?.isEmpty == false)
    #expect((MacHardwareProfileProvider.sysctlUInt64("hw.memsize") ?? 0) > 0)
    #expect(MacHardwareProfileProvider.sysctlString("definitely.no.such.sysctl") == nil)
}

@Test func keychainSecretStoreMapsOSStatusFailuresToSystemErrors() {
    let error = KeychainSecretStore.keychainError("write", status: -34_018)

    #expect(error == .system(operation: "keychain.write", code: -34_018))
    #expect(String(describing: error).contains("keychain.write"))
    #expect(String(describing: error).contains("-34018"))
}

@Test(.tags(.requiresTCC)) func keychainSecretStoreRoundTripsAndDeletesTestSecret() async throws {
    let store = KeychainSecretStore(service: "dev.versailles.tests")
    let ref = SecretRef(name: "versailles.test.roundtrip")
    let testValue = Secret("test-only-not-a-real-secret")

    do {
        try await store.setSecret(testValue, for: ref)
    } catch {
        try Test.cancel("Data-protection keychain is unavailable in this session (expected over SSH): \(error)")
    }

    let stored = try await store.secret(for: ref)
    #expect(stored == testValue)

    try await store.removeSecret(for: ref)
    let removed = try await store.secret(for: ref)
    #expect(removed == nil)
}
