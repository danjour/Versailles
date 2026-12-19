import CoreGraphics
import Foundation
import os

/// Classification of an observed CGEvent based on `eventSourceUserData`.
enum EventOrigin: Sendable, Equatable {
    case agent
    case user
}

/// Detects double-Escape within a fixed time window from untagged (user) events only.
final class KillSwitchDetector: Sendable {
    struct State: Sendable {
        var lastUserEscapeNanos: UInt64?
        var triggeredCount: Int = 0
        var lastTriggeredNanos: UInt64?
        var lastGapNanos: UInt64?
    }

    static let escapeKeyCode: Int64 = 53 // kVK_Escape

    let agentTag: Int64
    let windowNanos: UInt64
    private let state = OSAllocatedUnfairLock(initialState: State())

    init(
        agentTag: Int64 = HandsSpikeConfig.agentEventTag,
        windowNanos: UInt64 = HandsSpikeConfig.killSwitchWindowNanos
    ) {
        self.agentTag = agentTag
        self.windowNanos = windowNanos
    }

    func origin(forUserData userData: Int64) -> EventOrigin {
        userData == agentTag ? .agent : .user
    }

    func reset() {
        state.withLock { $0 = State() }
    }

    /// Processes a keyDown event. Returns `true` when the double-Escape kill switch fires.
    @discardableResult
    func processKeyDown(
        keyCode: Int64,
        isAutoRepeat: Bool,
        userData: Int64,
        timestampNanos: UInt64 = MonotonicClock.nowNanos()
    ) -> Bool {
        guard origin(forUserData: userData) == .user else { return false }
        guard keyCode == Self.escapeKeyCode, !isAutoRepeat else { return false }

        return state.withLock { s in
            if let previous = s.lastUserEscapeNanos,
               timestampNanos >= previous,
               (timestampNanos - previous) <= windowNanos {
                s.lastGapNanos = timestampNanos - previous
                s.lastUserEscapeNanos = nil
                s.triggeredCount += 1
                s.lastTriggeredNanos = timestampNanos
                return true
            }
            s.lastUserEscapeNanos = timestampNanos
            return false
        }
    }

    func snapshot() -> State {
        state.withLock { $0 }
    }
}
