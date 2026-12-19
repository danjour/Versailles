import Foundation

/// Shared constants for the HandsSpike input and kill-switch experiments.
enum HandsSpikeConfig {
    /// Fixed tag written to `CGEventField.eventSourceUserData` on agent-generated events.
    /// ASCII "VERS" in the upper 32 bits plus version nibble to avoid colliding with other tools.
    static let agentEventTag: Int64 = 0x5645_5253_0000_0001

    /// Maximum allowed wall-clock duration for injected events in a single run (60 seconds).
    static let maxInjectionDurationSeconds: Double = 60.0

    /// Target string required by the spike briefing to verify accented and punctuation fidelity.
    static let unicodeSample = "Olá, Versailles — ação 123"

    /// Escape double-tap window for the kill switch (1.0 second).
    static let killSwitchWindowNanos: UInt64 = 1_000_000_000
}

/// High-resolution monotonic timestamp helper using `DispatchTime.now().uptimeNanoseconds`.
enum MonotonicClock {
    static func nowNanos() -> UInt64 {
        DispatchTime.now().uptimeNanoseconds
    }

    static func elapsedMillis(from start: UInt64, to end: UInt64) -> Double {
        guard end >= start else { return 0 }
        return Double(end - start) / 1_000_000.0
    }
}

/// Descriptive statistics for latency arrays (in milliseconds).
struct LatencyStats: Codable, Sendable {
    let count: Int
    let minMs: Double
    let medianMs: Double
    let p95Ms: Double
    let maxMs: Double
    let meanMs: Double
    let samplesMs: [Double]

    init(samplesMs: [Double]) {
        self.samplesMs = samplesMs
        self.count = samplesMs.count
        guard !samplesMs.isEmpty else {
            self.minMs = 0
            self.medianMs = 0
            self.p95Ms = 0
            self.maxMs = 0
            self.meanMs = 0
            return
        }
        let sorted = samplesMs.sorted()
        self.minMs = sorted.first ?? 0
        self.maxMs = sorted.last ?? 0
        self.meanMs = sorted.reduce(0, +) / Double(sorted.count)
        self.medianMs = Self.percentile(sorted, p: 0.50)
        self.p95Ms = Self.percentile(sorted, p: 0.95)
    }

    private static func percentile(_ sorted: [Double], p: Double) -> Double {
        guard !sorted.isEmpty else { return 0 }
        if sorted.count == 1 { return sorted[0] }
        let idx = p * Double(sorted.count - 1)
        let lower = Int(floor(idx))
        let upper = Int(ceil(idx))
        if lower == upper { return sorted[lower] }
        let frac = idx - Double(lower)
        return sorted[lower] + (sorted[upper] - sorted[lower]) * frac
    }
}

/// One node in the parent process chain used to diagnose TCC attribution.
struct ProcessChainEntry: Codable, Sendable {
    let pid: Int32
    let ppid: Int32
    let uid: UInt32
    let user: String
    let command: String
}

/// Snapshot of TCC permissions, session context, and live listen-only tap creation checks.
struct ProbeReport: Codable, Sendable {
    let timestampISO8601: String
    let macOSVersion: String
    let architecture: String
    let executablePath: String
    let pid: Int32
    let launchctlManagerName: String
    let guiSessionOnConsole: Bool?
    let guiSessionLoginDone: Bool?
    let sessionDictionaryKeys: [String]
    let axIsProcessTrusted: Bool
    let cgPreflightPostEventAccess: Bool
    let cgPreflightListenEventAccess: Bool
    let sessionListenOnlyTapCreated: Bool
    let hidListenOnlyTapCreated: Bool
    let canPostEvents: Bool
    let canListenEvents: Bool
    let parentChain: [ProcessChainEntry]
    let notes: [String]
}

/// Results for mouse move + click latency into the test button.
struct ClickMeasurement: Codable, Sendable {
    let trials: Int
    let targetButtonCGX: Double
    let targetButtonCGY: Double
    let moveToActionMs: LatencyStats
    let mouseDownToActionMs: LatencyStats
    let mouseUpToActionMs: LatencyStats
    let tapSawDownToActionMs: LatencyStats?
    let tapSawUpToActionMs: LatencyStats?
}

/// Results for one Unicode typing trial.
struct TypingTrial: Codable, Sendable {
    let expected: String
    let actual: String
    let exactMatch: Bool
    let utf8Match: Bool
    let characterCount: Int
    let utf16Count: Int
    let durationMs: Double
    let charsPerSecond: Double
    let missingAccentsOrDiff: String?
}

/// Aggregated Unicode typing benchmark results.
struct TypingMeasurement: Codable, Sendable {
    let sample: String
    let trials: [TypingTrial]
    let allExactMatch: Bool
    let medianCharsPerSecond: Double
    let medianDurationMs: Double
}

/// Results for Cmd+A select-all inside the test text field.
struct SelectAllMeasurement: Codable, Sendable {
    let trials: Int
    let successCount: Int
    let postToSelectedMs: LatencyStats
    let expectedLength: Int
    let lastSelectedLength: Int
}

/// Verification of event tagging via `eventSourceUserData` in a listen-only event tap.
struct EventTagMeasurement: Codable, Sendable {
    let tagValueHex: String
    let tapActive: Bool
    let agentEventsPosted: Int
    let agentEventsSeenTagged: Int
    let untaggedSyntheticPosted: Int
    let untaggedSyntheticSeenUntagged: Int
    let misclassifiedCount: Int
    let distinguishedCleanly: Bool
}

/// Verification and latency measurement of the Esc x 2 in 1 s kill switch.
struct KillSwitchMeasurement: Codable, Sendable {
    let windowMs: Double
    let taggedDoubleEscIgnored: Bool
    let slowUntaggedDoubleEscIgnored: Bool
    let fastUntaggedDoubleEscTriggered: Bool
    let postSecondEscToCallbackMs: Double?
    let tapReceiveToCallbackMs: Double?
    let interTapGapMs: Double
}

/// Optional harmless NSWorkspace Calculator launch benchmark.
struct CalculatorMeasurement: Codable, Sendable {
    let calculatorURL: String?
    let alreadyRunningBefore: Bool
    let launched: Bool
    let launchToFrontmostMs: Double?
    let terminatedAfterTest: Bool
    let error: String?
}

/// Complete report emitted by `hands-spike`.
struct FullSpikeReport: Codable, Sendable {
    let probe: ProbeReport
    let click: ClickMeasurement?
    let typing: TypingMeasurement?
    let selectAll: SelectAllMeasurement?
    let eventTag: EventTagMeasurement?
    let killSwitch: KillSwitchMeasurement?
    let calculator: CalculatorMeasurement?
    let totalInjectedDurationMs: Double?
    let abortedReason: String?
    let verdict: String
}
