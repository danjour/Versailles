import Foundation

/// Descriptive statistics for latency arrays, in milliseconds.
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
        let index = p * Double(sorted.count - 1)
        let lower = Int(floor(index))
        let upper = Int(ceil(index))
        if lower == upper { return sorted[lower] }
        let fraction = index - Double(lower)
        return sorted[lower] + (sorted[upper] - sorted[lower]) * fraction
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

/// A TCC row relevant to the binaries involved in this remote execution chain.
struct TCCRow: Codable, Sendable {
    let service: String
    let client: String
    let clientType: Int
    let authValue: Int
    let authReason: Int
    let lastModifiedUnix: String?
}

/// Result of probing `SCShareableContent.current` without asking TCC for a prompt.
struct ShareableContentProbe: Codable, Sendable {
    let success: Bool
    let latencyMs: Double
    let displayCount: Int?
    let windowCount: Int?
    let applicationCount: Int?
    let errorDomain: String?
    let errorCode: Int?
    let errorDescription: String?
    let errorDebugDescription: String?
    let errorFailureReason: String?
}

/// Snapshot of AX/Screen Recording permission state and remote session context.
struct PermissionProbeReport: Codable, Sendable {
    let timestampISO8601: String
    let hostName: String
    let macOSVersion: String
    let architecture: String
    let executablePath: String
    let executableTeamIdentifier: String?
    let executableSigningIdentifier: String?
    let pid: Int32
    let launchctlManagerName: String
    let guiSessionOnConsole: Bool?
    let guiSessionLoginDone: Bool?
    let sshConnectionPresent: Bool
    let sshTTY: String?
    let termProgram: String?
    let cfBundleIdentifier: String?
    let axIsProcessTrusted: Bool
    let cgPreflightScreenCaptureAccess: Bool
    let shareableContent: ShareableContentProbe
    let parentChain: [ProcessChainEntry]
    let relevantTCCRows: [TCCRow]
    let responsibilityAssessment: [String]
    let notes: [String]
}

/// Aggregate accessibility benchmark report. Element contents are intentionally not persisted.
struct AccessibilityBenchmarkReport: Codable, Sendable {
    struct ApplicationInfo: Codable, Sendable {
        let pid: Int32
        let name: String?
        let bundleIdentifier: String?
    }

    struct TreeModeResult: Codable, Sendable {
        let iterations: Int
        let elementCountMedian: Double
        let elementCountMin: Int
        let elementCountMax: Int
        let scannedNodeCountMedian: Double
        let maxDepthObserved: Int
        let interactiveElementCountMedian: Double
        let actionableElementCountMedian: Double
        let truncated: Bool
        let truncationReasons: [String]
        let timeMs: LatencyStats
    }

    struct HitTestResult: Codable, Sendable {
        let iterations: Int
        let successCount: Int
        let testedX: Double
        let testedY: Double
        let timeMs: LatencyStats
        let lastElementRole: String?
    }

    let application: ApplicationInfo?
    let applicationSource: String
    let fullTree: TreeModeResult?
    let prunedInteractiveTree: TreeModeResult?
    let hitTest: HitTestResult?
    let error: String?
}

/// JPEG encoding measurement for one max-dimension setting.
struct JPEGEncodingBenchmark: Codable, Sendable {
    let maxDimension: Int
    let quality: Double
    let outputWidth: Int
    let outputHeight: Int
    let resizeMs: LatencyStats
    let encodeMs: LatencyStats
    let resizeAndEncodeMs: LatencyStats
    let bytesMedian: Double
    let bytesMin: Int
    let bytesMax: Int
}

/// Reduced diff measurement. The reduced image itself is not retained.
struct ChangeRatioBenchmark: Codable, Sendable {
    let reducedWidth: Int
    let reducedHeight: Int
    let thresholdOutOf255: Int
    let iterations: Int
    let computeMs: LatencyStats
    let unchangedRatio: Double
    let modifiedRatio: Double
}

/// One-shot screenshot benchmark using `SCScreenshotManager`.
struct ScreenshotBenchmark: Codable, Sendable {
    let displayID: UInt32
    let displayWidthPoints: Int
    let displayHeightPoints: Int
    let outputWidthPixels: Int
    let outputHeightPixels: Int
    let pointPixelScale: Double
    let firstCaptureMs: Double
    let repeatedCaptureMs: LatencyStats
    let jpeg: [JPEGEncodingBenchmark]
    let changeRatio: ChangeRatioBenchmark?
}

/// Stream measurement for one configured frames-per-second setting.
struct StreamBenchmark: Codable, Sendable {
    let configuredFPS: Int
    let durationSeconds: Double
    let outputWidthPixels: Int
    let outputHeightPixels: Int
    let callbackCount: Int
    let completeFrameCount: Int
    let contentFrameCount: Int
    let idleFrameCount: Int
    let blankFrameCount: Int
    let suspendedFrameCount: Int
    let startedFrameCount: Int
    let stoppedFrameCount: Int
    let unknownStatusCount: Int
    let callbacksPerSecond: Double
    let completeFramesPerSecond: Double
    let contentFramesPerSecond: Double
    let completeFrameIntervalMs: LatencyStats
    let diffComputeMs: LatencyStats
    let changeRatioAverage: Double?
    let cpuPercentOfOneCore: Double
    let cpuUserSecondsDelta: Double
    let cpuSystemSecondsDelta: Double
    let residentMemoryBytesBefore: UInt64
    let residentMemoryBytesAfter: UInt64
    let residentMemoryBytesDelta: Int64
    let peakRSSBytesAfter: UInt64
    let startError: String?
    let stopError: String?
}

/// Aggregate capture benchmark report. Images and pixel bytes are never persisted.
struct CaptureBenchmarkReport: Codable, Sendable {
    let shareableContentLatencyMs: Double
    let displayCount: Int
    let windowCount: Int
    let applicationCount: Int
    let screenshot: ScreenshotBenchmark?
    let streams: [StreamBenchmark]
    let captureArtifactsPersisted: Bool
    let error: String?
}

/// Direct reduced-diff measurement for a generated BGRA pixel buffer.
struct DirectBGRADiffBenchmark: Codable, Sendable {
    let inputWidthPixels: Int
    let inputHeightPixels: Int
    let reducedWidth: Int
    let reducedHeight: Int
    let thresholdOutOf255: Int
    let iterations: Int
    let computeMs: LatencyStats
    let unchangedRatio: Double
    let modifiedRatio: Double
}

/// Synthetic in-memory pipeline measurement. It contains no screen-derived data.
struct SyntheticBenchmarkReport: Codable, Sendable {
    let inputWidthPixels: Int
    let inputHeightPixels: Int
    let jpegQuality: Double
    let imageDescription: String
    let jpeg: [JPEGEncodingBenchmark]
    let cgImageChangeRatio: ChangeRatioBenchmark?
    let directBGRAStreamDiff: DirectBGRADiffBenchmark?
}

/// Complete report emitted by `eyes-spike`.
struct EyesSpikeReport: Codable, Sendable {
    let generatedAtISO8601: String
    let command: String
    let outputDirectory: String
    let probe: PermissionProbeReport
    let accessibility: AccessibilityBenchmarkReport?
    let capture: CaptureBenchmarkReport?
    let synthetic: SyntheticBenchmarkReport?
    let skipped: [String]
    let notes: [String]
}
