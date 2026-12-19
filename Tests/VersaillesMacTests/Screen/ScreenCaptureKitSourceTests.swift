import CoreGraphics
import Foundation
import Testing
@testable import VersaillesMac
import VersaillesCore
import VersaillesPlatform

@Test(
    .tags(.requiresTCC),
    .enabled(if: CGPreflightScreenCaptureAccess(), "Screen Recording permission is required")
)
func screenCaptureKitListsDisplaysInGlobalPoints() async throws {
    let source = ScreenCaptureKitSource()
    let displays = try await source.displays()

    #expect(!displays.isEmpty)
    #expect(displays.contains { $0.isMain })
    #expect(displays.allSatisfy { display in
        display.frame.size.width > 0 &&
        display.frame.size.height > 0 &&
        display.scale > 0 &&
        display.frame.origin.x.isFinite &&
        display.frame.origin.y.isFinite
    })
}

@Test(
    .tags(.requiresTCC),
    .enabled(if: CGPreflightScreenCaptureAccess(), "Screen Recording permission is required")
)
func screenCaptureKitCapturesOneJPEGFrameWithinPixelBudget() async throws {
    let source = ScreenCaptureKitSource()
    let frame = try await source.capture(captureConfiguration(maxDimension: 640, format: .jpeg(quality: 0.75)))

    #expect(frame.image.mimeType == "image/jpeg")
    #expect(frame.image.pixelWidth <= 640)
    #expect(frame.image.pixelHeight <= 640)
    #expect(frame.image.pixelWidth > 0)
    #expect(frame.image.pixelHeight > 0)
    #expect(frame.frameInPoints.size.width > 0)
    #expect(frame.scale > 0)
    #expect(!frame.image.data.isEmpty)
}

@Test(
    .tags(.requiresTCC),
    .enabled(if: CGPreflightScreenCaptureAccess(), "Screen Recording permission is required")
)
func screenCaptureKitStreamsFirstFrameThenHonorsCancellation() async throws {
    let source = ScreenCaptureKitSource()
    let stream = source.frames(captureConfiguration(
        maxDimension: 640,
        format: .jpeg(quality: 0.7),
        activeFPS: 0.2
    ))
    let firstFrameBox = MacLockedState<ScreenFrame?>(nil)
    let consumerFinished = MacLockedState(false)
    let consumerRaisedUnexpectedError = MacLockedState(false)
    let consumer = Task {
        var iterator = stream.makeAsyncIterator()
        do {
            if let frame = try await iterator.next() {
                firstFrameBox.withValue { $0 = frame }
                _ = try await iterator.next()
            }
        } catch is CancellationError {
        } catch {
            consumerRaisedUnexpectedError.withValue { $0 = true }
        }
        consumerFinished.withValue { $0 = true }
    }

    let frame = try await waitForFirstFrame(in: firstFrameBox, timeoutSeconds: 5)
    #expect(frame.image.mimeType == "image/jpeg")
    #expect(frame.image.pixelWidth <= 640)
    #expect(frame.frameInPoints.size.width > 0)

    consumer.cancel()
    #expect(await waitForCondition(timeoutSeconds: 2) {
        consumerFinished.read { $0 }
    })
    #expect(await waitForCondition(timeoutSeconds: 2) {
        source.testingActiveSessionCount == 0
    })
    #expect(!consumerRaisedUnexpectedError.read { $0 })
}

private func captureConfiguration(
    maxDimension: Int,
    format: CaptureFormat,
    activeFPS: Double = 4
) -> CaptureConfiguration {
    CaptureConfiguration(
        maxDimension: maxDimension,
        format: format,
        idleFPS: 1,
        activeFPS: activeFPS,
        changeThreshold: 0,
        excludeOwnWindows: true,
        showsCursor: false
    )
}

private func waitForFirstFrame(
    in box: MacLockedState<ScreenFrame?>,
    timeoutSeconds: UInt64
) async throws -> ScreenFrame {
    let attempts = timeoutSeconds * 20
    for _ in 0..<attempts {
        if let frame = box.read({ $0 }) {
            return frame
        }
        try await Task.sleep(nanoseconds: 50_000_000)
    }
    throw VersaillesError.timeout
}

private func waitForCondition(
    timeoutSeconds: UInt64,
    _ condition: @Sendable () -> Bool
) async -> Bool {
    let attempts = timeoutSeconds * 20
    for _ in 0..<attempts {
        if condition() { return true }
        try? await Task.sleep(nanoseconds: 50_000_000)
    }
    return condition()
}
