import Foundation
import VersaillesCore
import VersaillesPlatform

/// Tracks double-Escape presses within a bounded time window to trigger a stop interrupt.
public struct DoubleEscapeTracker: Sendable {
    public let window: Duration
    private var lastEscapeAt: Date?

    public init(window: Duration = .seconds(1)) {
        self.window = window
    }

    /// Consumes an Escape press timestamp and returns `true` when two presses fall within `window`.
    public mutating func recordEscape(at timestamp: Date) -> Bool {
        let windowSeconds = Self.seconds(from: window)
        if let previous = lastEscapeAt {
            let elapsed = timestamp.timeIntervalSince(previous)
            if elapsed >= 0 && elapsed <= windowSeconds {
                lastEscapeAt = nil
                return true
            }
        }
        lastEscapeAt = timestamp
        return false
    }

    /// Clears any remembered Escape press.
    public mutating func reset() {
        lastEscapeAt = nil
    }

    private static func seconds(from duration: Duration) -> TimeInterval {
        let components = duration.components
        return Double(components.seconds) + Double(components.attoseconds) / 1e18
    }
}

/// Converts real user input events into optional interruption sources for the executor.
public struct ExecutionInterruptDetector: Sendable {
    public var doubleEscapeTracker: DoubleEscapeTracker
    public var interruptOnMouseMove: Bool
    public var interruptOnMouseClick: Bool
    public var interruptOnKeyPress: Bool

    public init(
        doubleEscapeWindow: Duration = .seconds(1),
        interruptOnMouseMove: Bool = true,
        interruptOnMouseClick: Bool = true,
        interruptOnKeyPress: Bool = true
    ) {
        self.doubleEscapeTracker = DoubleEscapeTracker(window: doubleEscapeWindow)
        self.interruptOnMouseMove = interruptOnMouseMove
        self.interruptOnMouseClick = interruptOnMouseClick
        self.interruptOnKeyPress = interruptOnKeyPress
    }

    /// Evaluates one real user event and returns the interruption source when execution must stop.
    public mutating func consume(_ event: UserInputEvent) -> InterruptSource? {
        switch event {
        case .mouseMoved:
            return interruptOnMouseMove ? .userMouse : nil
        case .mouseClicked:
            return interruptOnMouseClick ? .userMouse : nil
        case .keyPressed:
            return interruptOnKeyPress ? .userKeyboard : nil
        case let .escapePressed(timestamp):
            return doubleEscapeTracker.recordEscape(at: timestamp) ? .escapeKey : nil
        }
    }
}
