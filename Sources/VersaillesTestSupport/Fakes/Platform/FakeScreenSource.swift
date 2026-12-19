import Foundation
import VersaillesCore
import VersaillesPlatform

/// A scripted screen source used by tests; frames repeat cyclically for one-shot captures.
public final class FakeScreenSource: ScreenSource, @unchecked Sendable {
    private struct State {
        var displays: [DisplayInfo]
        var frames: [ScreenFrame]
        var nextCaptureIndex = 0
        var activities: [CaptureActivity] = []
        var streamConfigurations: [CaptureConfiguration] = []
    }

    private let state: LockedState<State>

    public init(displays: [DisplayInfo] = [], frames: [ScreenFrame] = []) {
        self.state = LockedState(State(displays: displays, frames: frames))
    }

    /// Appends a frame to the script.
    public func enqueueFrame(_ frame: ScreenFrame) {
        state.withValue { $0.frames.append(frame) }
    }

    /// Returns the activity levels requested so far.
    public func recordedActivities() -> [CaptureActivity] {
        state.withValue { $0.activities }
    }

    /// Returns configurations passed to streaming capture.
    public func recordedStreamConfigurations() -> [CaptureConfiguration] {
        state.withValue { $0.streamConfigurations }
    }

    public func displays() async throws -> [DisplayInfo] {
        state.withValue { $0.displays }
    }

    public func capture(_ config: CaptureConfiguration) async throws -> ScreenFrame {
        try state.withValue { value in
            let matchingFrames = value.frames.filter { frame in
                config.display == nil || frame.display == config.display
            }
            guard !matchingFrames.isEmpty else {
                throw VersaillesError.invalidInput("FakeScreenSource has no scripted frames for the requested display")
            }
            let frame = matchingFrames[value.nextCaptureIndex % matchingFrames.count]
            value.nextCaptureIndex += 1
            return frame
        }
    }

    public func frames(_ config: CaptureConfiguration) -> AsyncThrowingStream<ScreenFrame, Error> {
        state.withValue { value in
            value.streamConfigurations.append(config)
        }

        return AsyncThrowingStream(bufferingPolicy: .bufferingNewest(16)) { continuation in
            let task = Task {
                var nextFrameIndex = 0
                while !Task.isCancelled {
                    let frame = self.state.withValue { value -> ScreenFrame? in
                        guard nextFrameIndex < value.frames.count else { return nil }
                        return value.frames[nextFrameIndex]
                    }

                    guard let frame else {
                        do {
                            try await Task.sleep(for: .milliseconds(5))
                        } catch {
                            break
                        }
                        continue
                    }
                    nextFrameIndex += 1

                    if let display = config.display, frame.display != display {
                        continue
                    }
                    if let ratio = frame.changeRatio, ratio < config.changeThreshold {
                        continue
                    }
                    continuation.yield(frame)
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    public func setActivity(_ level: CaptureActivity) async {
        state.withValue { $0.activities.append(level) }
    }
}
