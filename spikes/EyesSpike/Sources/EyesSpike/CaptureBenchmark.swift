import CoreGraphics
import CoreMedia
import CoreVideo
import Foundation
import os
import ScreenCaptureKit

/// Read-only ScreenCaptureKit benchmark. Frames are processed in memory and never written to disk.
enum CaptureBenchmark {
    private static let screenshotIterations = 9
    private static let jpegIterations = 15
    private static let cgImageDiffIterations = 30
    private static let streamMaxDimension = 1280

    static func run(jpegQuality: Double, streamDurationSeconds: Double) async throws -> CaptureBenchmarkReport {
        let shareableStart = MonotonicClock.nowNanos()
        let content = try await SCShareableContent.current
        let shareableEnd = MonotonicClock.nowNanos()
        let shareableLatency = MonotonicClock.elapsedMillis(from: shareableStart, to: shareableEnd)

        guard let display = selectDisplay(content.displays) else {
            throw CaptureBenchmarkError.noDisplay
        }
        let filter = SCContentFilter(display: display, excludingApplications: [], exceptingWindows: [])

        var errors: [String] = []
        var screenshot: ScreenshotBenchmark?
        do {
            screenshot = try await runScreenshotBenchmark(
                filter: filter,
                display: display,
                jpegQuality: jpegQuality
            )
        } catch {
            errors.append("screenshot: \(error.localizedDescription)")
        }

        var streams: [StreamBenchmark] = []
        for fps in [2, 12] {
            do {
                streams.append(try await runStreamBenchmark(
                    filter: filter,
                    display: display,
                    configuredFPS: fps,
                    durationSeconds: streamDurationSeconds
                ))
            } catch {
                errors.append("stream \(fps) fps: \(error.localizedDescription)")
            }
        }

        return CaptureBenchmarkReport(
            shareableContentLatencyMs: shareableLatency,
            displayCount: content.displays.count,
            windowCount: content.windows.count,
            applicationCount: content.applications.count,
            screenshot: screenshot,
            streams: streams,
            captureArtifactsPersisted: false,
            error: errors.isEmpty ? nil : errors.joined(separator: "; ")
        )
    }

    private static func selectDisplay(_ displays: [SCDisplay]) -> SCDisplay? {
        let mainID = CGMainDisplayID()
        return displays.first(where: { $0.displayID == mainID }) ?? displays.first
    }

    private static func runScreenshotBenchmark(
        filter: SCContentFilter,
        display: SCDisplay,
        jpegQuality: Double
    ) async throws -> ScreenshotBenchmark {
        let scale = Double(SCShareableContent.info(for: filter).pointPixelScale)
        let outputWidth = max(1, Int((Double(display.width) * scale).rounded()))
        let outputHeight = max(1, Int((Double(display.height) * scale).rounded()))

        let configuration = SCStreamConfiguration()
        configuration.width = outputWidth
        configuration.height = outputHeight
        configuration.pixelFormat = kCVPixelFormatType_32BGRA
        configuration.showsCursor = true
        configuration.scalesToFit = true
        configuration.preservesAspectRatio = true
        configuration.queueDepth = 4

        var firstImage: CGImage?
        var firstCaptureMs = 0.0
        var repeatedDurations: [Double] = []

        for iteration in 0..<screenshotIterations {
            let start = MonotonicClock.nowNanos()
            let image = try await captureImage(contentFilter: filter, configuration: configuration)
            let end = MonotonicClock.nowNanos()
            let elapsed = MonotonicClock.elapsedMillis(from: start, to: end)
            if iteration == 0 {
                firstCaptureMs = elapsed
                firstImage = image
            } else {
                repeatedDurations.append(elapsed)
            }
        }

        guard let image = firstImage else {
            throw CaptureBenchmarkError.screenshotReturnedNoImage
        }

        return ScreenshotBenchmark(
            displayID: display.displayID,
            displayWidthPoints: display.width,
            displayHeightPoints: display.height,
            outputWidthPixels: image.width,
            outputHeightPixels: image.height,
            pointPixelScale: scale,
            firstCaptureMs: firstCaptureMs,
            repeatedCaptureMs: LatencyStats(samplesMs: repeatedDurations),
            jpeg: benchmarkJPEG(image: image, quality: jpegQuality),
            changeRatio: benchmarkCGImageChangeRatio(image: image)
        )
    }

    private static func captureImage(contentFilter: SCContentFilter, configuration: SCStreamConfiguration) async throws -> CGImage {
        try await withCheckedThrowingContinuation { continuation in
            SCScreenshotManager.captureImage(contentFilter: contentFilter, configuration: configuration) { image, error in
                if let error {
                    continuation.resume(throwing: error)
                } else if let image {
                    continuation.resume(returning: image)
                } else {
                    continuation.resume(throwing: CaptureBenchmarkError.screenshotReturnedNoImage)
                }
            }
        }
    }

    static func benchmarkJPEG(image: CGImage, quality: Double) -> [JPEGEncodingBenchmark] {
        [1280, 1568].compactMap { maxDimension in
            guard let fixedResized = ImageProcessing.resize(image, maxDimension: maxDimension) else { return nil }
            var resizeDurations: [Double] = []
            var encodeDurations: [Double] = []
            var combinedDurations: [Double] = []
            var byteCounts: [Int] = []

            for _ in 0..<jpegIterations {
                let resizeStart = MonotonicClock.nowNanos()
                _ = ImageProcessing.resize(image, maxDimension: maxDimension)
                let resizeEnd = MonotonicClock.nowNanos()
                resizeDurations.append(MonotonicClock.elapsedMillis(from: resizeStart, to: resizeEnd))

                let encodeStart = MonotonicClock.nowNanos()
                _ = ImageProcessing.encodeJPEG(fixedResized, quality: quality)
                let encodeEnd = MonotonicClock.nowNanos()
                encodeDurations.append(MonotonicClock.elapsedMillis(from: encodeStart, to: encodeEnd))

                let combinedStart = MonotonicClock.nowNanos()
                if let resized = ImageProcessing.resize(image, maxDimension: maxDimension),
                   let encoded = ImageProcessing.encodeJPEG(resized, quality: quality) {
                    byteCounts.append(encoded.count)
                }
                let combinedEnd = MonotonicClock.nowNanos()
                combinedDurations.append(MonotonicClock.elapsedMillis(from: combinedStart, to: combinedEnd))
            }

            return JPEGEncodingBenchmark(
                maxDimension: maxDimension,
                quality: quality,
                outputWidth: fixedResized.width,
                outputHeight: fixedResized.height,
                resizeMs: LatencyStats(samplesMs: resizeDurations),
                encodeMs: LatencyStats(samplesMs: encodeDurations),
                resizeAndEncodeMs: LatencyStats(samplesMs: combinedDurations),
                bytesMedian: median(of: byteCounts.map(Double.init)),
                bytesMin: byteCounts.min() ?? 0,
                bytesMax: byteCounts.max() ?? 0
            )
        }
    }

    static func benchmarkCGImageChangeRatio(image: CGImage) -> ChangeRatioBenchmark? {
        guard let baseline = ImageProcessing.reducedSamples(from: image) else { return nil }
        var durations: [Double] = []
        var unchangedRatio = 0.0

        for _ in 0..<cgImageDiffIterations {
            let start = MonotonicClock.nowNanos()
            guard let current = ImageProcessing.reducedSamples(from: image) else { return nil }
            unchangedRatio = ImageProcessing.compare(current, baseline)
            let end = MonotonicClock.nowNanos()
            durations.append(MonotonicClock.elapsedMillis(from: start, to: end))
        }

        var modifiedRatio = 1.0
        if let modified = ImageProcessing.imageWithCenterMarker(image),
           let modifiedReduced = ImageProcessing.reducedSamples(from: modified) {
            modifiedRatio = ImageProcessing.compare(modifiedReduced, baseline)
        }

        return ChangeRatioBenchmark(
            reducedWidth: baseline.width,
            reducedHeight: baseline.height,
            thresholdOutOf255: ImageProcessing.diffThresholdOutOf255,
            iterations: cgImageDiffIterations,
            computeMs: LatencyStats(samplesMs: durations),
            unchangedRatio: unchangedRatio,
            modifiedRatio: modifiedRatio
        )
    }

    private static func runStreamBenchmark(
        filter: SCContentFilter,
        display: SCDisplay,
        configuredFPS: Int,
        durationSeconds: Double
    ) async throws -> StreamBenchmark {
        let outputSize = streamOutputSize(display: display, maxDimension: streamMaxDimension)
        let configuration = SCStreamConfiguration()
        configuration.width = outputSize.width
        configuration.height = outputSize.height
        configuration.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(configuredFPS))
        configuration.pixelFormat = kCVPixelFormatType_32BGRA
        configuration.showsCursor = true
        configuration.scalesToFit = true
        configuration.preservesAspectRatio = true
        configuration.queueDepth = 4

        let handler = StreamSampleHandler()
        let stream = SCStream(filter: filter, configuration: configuration, delegate: nil)
        try stream.addStreamOutput(handler, type: .screen, sampleHandlerQueue: DispatchQueue(label: "eyes-spike.stream.\(configuredFPS)"))

        var startError: String?
        var stopError: String?
        let usageBefore = ResourceUsage.current()
        let start = MonotonicClock.nowNanos()
        do {
            try await startCapture(stream)
        } catch {
            startError = error.localizedDescription
        }

        if startError == nil {
            try await Task.sleep(nanoseconds: UInt64(durationSeconds * 1_000_000_000))
        }
        let end = MonotonicClock.nowNanos()
        let usageAfter = ResourceUsage.current()

        if startError == nil {
            do {
                try await stopCapture(stream)
            } catch {
                stopError = error.localizedDescription
            }
        }

        let state = handler.snapshot()
        let wallSeconds = max(0.001, Double(end - start) / 1_000_000_000.0)
        let userDelta = max(0, usageAfter.userSeconds - usageBefore.userSeconds)
        let systemDelta = max(0, usageAfter.systemSeconds - usageBefore.systemSeconds)
        let cpuPercent = 100.0 * (userDelta + systemDelta) / wallSeconds
        let residentDelta = Int64(usageAfter.residentMemoryBytes) - Int64(usageBefore.residentMemoryBytes)
        let contentCount = state.completeFrameCount + state.startedFrameCount
        let averageRatio = state.changeRatios.isEmpty ? nil : state.changeRatios.reduce(0, +) / Double(state.changeRatios.count)

        return StreamBenchmark(
            configuredFPS: configuredFPS,
            durationSeconds: wallSeconds,
            outputWidthPixels: outputSize.width,
            outputHeightPixels: outputSize.height,
            callbackCount: state.callbackCount,
            completeFrameCount: state.completeFrameCount,
            contentFrameCount: contentCount,
            idleFrameCount: state.idleFrameCount,
            blankFrameCount: state.blankFrameCount,
            suspendedFrameCount: state.suspendedFrameCount,
            startedFrameCount: state.startedFrameCount,
            stoppedFrameCount: state.stoppedFrameCount,
            unknownStatusCount: state.unknownStatusCount,
            callbacksPerSecond: Double(state.callbackCount) / wallSeconds,
            completeFramesPerSecond: Double(state.completeFrameCount) / wallSeconds,
            contentFramesPerSecond: Double(contentCount) / wallSeconds,
            completeFrameIntervalMs: LatencyStats(samplesMs: state.contentIntervalsMs),
            diffComputeMs: LatencyStats(samplesMs: state.diffComputeMs),
            changeRatioAverage: averageRatio,
            cpuPercentOfOneCore: cpuPercent,
            cpuUserSecondsDelta: userDelta,
            cpuSystemSecondsDelta: systemDelta,
            residentMemoryBytesBefore: usageBefore.residentMemoryBytes,
            residentMemoryBytesAfter: usageAfter.residentMemoryBytes,
            residentMemoryBytesDelta: residentDelta,
            peakRSSBytesAfter: usageAfter.peakRSSBytes,
            startError: startError,
            stopError: stopError
        )
    }

    private static func startCapture(_ stream: SCStream) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            stream.startCapture { error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume()
                }
            }
        }
    }

    private static func stopCapture(_ stream: SCStream) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            stream.stopCapture { error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume()
                }
            }
        }
    }

    private static func streamOutputSize(display: SCDisplay, maxDimension: Int) -> (width: Int, height: Int) {
        let sourceWidth = max(1, display.width)
        let sourceHeight = max(1, display.height)
        let scale = min(1.0, Double(maxDimension) / Double(max(sourceWidth, sourceHeight)))
        return (
            max(1, Int((Double(sourceWidth) * scale).rounded())),
            max(1, Int((Double(sourceHeight) * scale).rounded()))
        )
    }

    private static func median(of values: [Double]) -> Double {
        guard !values.isEmpty else { return 0 }
        let sorted = values.sorted()
        if sorted.count % 2 == 1 { return sorted[sorted.count / 2] }
        return (sorted[sorted.count / 2 - 1] + sorted[sorted.count / 2]) / 2
    }
}

/// Errors local to the capture benchmark.
enum CaptureBenchmarkError: Error, CustomStringConvertible {
    case noDisplay
    case screenshotReturnedNoImage

    var description: String {
        switch self {
        case .noDisplay: return "SCShareableContent returned no display."
        case .screenshotReturnedNoImage: return "SCScreenshotManager returned neither an image nor an error."
        }
    }
}

/// SCStream output collector. It stores only counters and reduced grayscale samples, never screen images.
final class StreamSampleHandler: NSObject, SCStreamOutput, @unchecked Sendable {
    struct State: Sendable {
        var callbackCount = 0
        var completeFrameCount = 0
        var idleFrameCount = 0
        var blankFrameCount = 0
        var suspendedFrameCount = 0
        var startedFrameCount = 0
        var stoppedFrameCount = 0
        var unknownStatusCount = 0
        var contentIntervalsMs: [Double] = []
        var diffComputeMs: [Double] = []
        var changeRatios: [Double] = []
        var previousReduced: ReducedFrame?
        var lastContentCallbackNanos: UInt64?
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    private enum FrameKind: Sendable {
        case complete
        case idle
        case blank
        case suspended
        case started
        case stopped
        case unknown
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen else { return }
        let now = MonotonicClock.nowNanos()
        let status = Self.frameStatus(of: sampleBuffer)
        let kind: FrameKind
        switch status {
        case .complete: kind = .complete
        case .idle: kind = .idle
        case .blank: kind = .blank
        case .suspended: kind = .suspended
        case .started: kind = .started
        case .stopped: kind = .stopped
        case nil: kind = .unknown
        case .some(_): kind = .unknown
        }
        let isContentFrame = kind == .complete || kind == .started
        let previousReduced: ReducedFrame? = state.withLock { current in
            current.callbackCount += 1
            switch kind {
            case .complete: current.completeFrameCount += 1
            case .idle: current.idleFrameCount += 1
            case .blank: current.blankFrameCount += 1
            case .suspended: current.suspendedFrameCount += 1
            case .started: current.startedFrameCount += 1
            case .stopped: current.stoppedFrameCount += 1
            case .unknown: current.unknownStatusCount += 1
            }

            guard isContentFrame else { return nil }
            if let previousNanos = current.lastContentCallbackNanos {
                current.contentIntervalsMs.append(MonotonicClock.elapsedMillis(from: previousNanos, to: now))
            }
            current.lastContentCallbackNanos = now
            return current.previousReduced
        }

        guard isContentFrame,
              let imageBuffer = CMSampleBufferGetImageBuffer(sampleBuffer),
              let diff = ImageProcessing.computeDiff(pixelBuffer: imageBuffer, previous: previousReduced) else {
            return
        }
        state.withLock { current in
            current.previousReduced = diff.reduced
            current.diffComputeMs.append(diff.elapsedMs)
            if let ratio = diff.changeRatio {
                current.changeRatios.append(ratio)
            }
        }
    }

    func snapshot() -> State {
        state.withLock { $0 }
    }

    private static func frameStatus(of sampleBuffer: CMSampleBuffer) -> SCFrameStatus? {
        guard let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let first = attachments.first,
              let raw = first[.status] as? Int else {
            return nil
        }
        return SCFrameStatus(rawValue: raw)
    }
}
