import Foundation
import Testing
@testable import VersaillesPlatform
import VersaillesCore
import VersaillesTestSupport

@Test func fakeScreenSourceCapturesFramesCyclicallyAndRecordsActivity() async throws {
    let display = DisplayInfo(id: DisplayID(rawValue: 1), frame: Rect(x: 0, y: 0, width: 100, height: 100), scale: 2, isMain: true)
    let first = screenFrame(id: 1, changeRatio: 1)
    let second = screenFrame(id: 2, changeRatio: 1)
    let source = FakeScreenSource(displays: [display], frames: [first, second])
    let config = captureConfiguration()

    #expect(try await source.displays() == [display])
    #expect(try await source.capture(config) == first)
    #expect(try await source.capture(config) == second)
    #expect(try await source.capture(config) == first)

    await source.setActivity(.active)
    await source.setActivity(.idle)
    #expect(source.recordedActivities() == [.active, .idle])
}

@Test func fakeScreenSourceStreamsOnlyFramesAboveChangeThreshold() async throws {
    let frames = [
        screenFrame(id: 1, changeRatio: 0.01),
        screenFrame(id: 2, changeRatio: 0.2),
        screenFrame(id: 3, changeRatio: nil),
    ]
    let source = FakeScreenSource(frames: frames)
    let config = captureConfiguration(changeThreshold: 0.1)

    var emitted: [ScreenFrame] = []
    for try await frame in source.frames(config) {
        emitted.append(frame)
        if emitted.count == 2 { break }
    }

    #expect(emitted.map(\.id) == [2, 3])
    #expect(source.recordedStreamConfigurations() == [config])
}


@Test func fakeScreenSourceStreamReceivesFramesEnqueuedAfterSubscription() async throws {
    let first = screenFrame(id: 1, changeRatio: nil)
    let late = screenFrame(id: 2, changeRatio: nil)
    let source = FakeScreenSource(frames: [first])
    let stream = source.frames(captureConfiguration())

    source.enqueueFrame(late)

    var emitted: [ScreenFrame] = []
    for try await frame in stream {
        emitted.append(frame)
        if emitted.count == 2 { break }
    }

    #expect(emitted == [first, late])
}

@Test func fakeScreenSourceCaptureHonorsRequestedDisplay() async throws {
    let otherDisplayFrame = screenFrame(id: 1, changeRatio: 1, displayID: 2)
    let source = FakeScreenSource(frames: [otherDisplayFrame])
    var threw = false

    do {
        _ = try await source.capture(captureConfiguration())
    } catch {
        threw = true
    }

    #expect(threw)
}

private func captureConfiguration(changeThreshold: Double = 0.1) -> CaptureConfiguration {
    CaptureConfiguration(
        display: DisplayID(rawValue: 1),
        maxDimension: 1024,
        format: .jpeg(quality: 0.8),
        idleFPS: 2,
        activeFPS: 12,
        changeThreshold: changeThreshold,
        excludeOwnWindows: true,
        showsCursor: true
    )
}

private func screenFrame(id: UInt64, changeRatio: Double?, displayID: UInt32 = 1) -> ScreenFrame {
    ScreenFrame(
        id: id,
        display: DisplayID(rawValue: displayID),
        capturedAt: Date(timeIntervalSince1970: 1_800_000_000),
        frameInPoints: Rect(x: 0, y: 0, width: 100, height: 100),
        scale: 1,
        image: ImagePayload(data: Data([UInt8(id)]), mimeType: "image/png", pixelWidth: 100, pixelHeight: 100),
        changeRatio: changeRatio
    )
}
