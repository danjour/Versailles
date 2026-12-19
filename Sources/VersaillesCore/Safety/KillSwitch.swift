import Foundation

/// A trusted user-input signal adapted by the platform layer. Injected events must never become these signals.
public enum KillSwitchSignal: Sendable, Hashable, Codable {
    case escapePressed(Date)
    case userMouseMoved(Date)
    case userMouseClicked(Date)
    case userKeyPressed(Date)
    case voiceStopRecognized(Date)
}

/// The effect the kill switch state machine asks the loop to apply.
public enum KillSwitchEffect: Sendable, Hashable, Codable {
    case none
    case pause
    case stop
}

/// Local recognition of explicit spoken stop commands.
public enum StopPhraseRecognizer {
    private static let stopPhrases: Set<String> = [
        "para", "para tudo", "pare", "pare tudo", "parar", "interrompe", "interrompa",
        "cancela", "cancelar", "stop", "stop everything", "cancel", "cancel everything",
    ]

    /// Returns true only for an explicit stop command, not for ordinary uses of “para”.
    public static func isStopPhrase(_ normalized: String) -> Bool {
        let text = SafetyTextAnalysis.normalized(normalized)
        if stopPhrases.contains(text) { return true }
        return text.hasPrefix("para agora") || text.hasPrefix("pare agora") || text.hasPrefix("stop now")
    }
}

/// Stateful interpretation of trusted input signals. The platform adapter owns event filtering.
public struct KillSwitchStateMachine: Sendable {
    public var doubleEscapeWindow: Duration
    private var lastEscapeAt: Date?

    public init(doubleEscapeWindow: Duration = .seconds(1)) {
        self.doubleEscapeWindow = doubleEscapeWindow
        self.lastEscapeAt = nil
    }

    /// Consumes one trusted signal and returns the effect to apply.
    public mutating func consume(_ signal: KillSwitchSignal) -> KillSwitchEffect {
        switch signal {
        case let .escapePressed(date):
            guard let previous = lastEscapeAt else {
                lastEscapeAt = date
                return .none
            }
            let elapsed = date.timeIntervalSince(previous)
            guard elapsed >= 0, elapsed <= doubleEscapeWindow.safetyTimeInterval else {
                lastEscapeAt = date
                return .none
            }
            lastEscapeAt = nil
            return .stop
        case .userMouseMoved, .userMouseClicked, .userKeyPressed:
            return .pause
        case .voiceStopRecognized:
            return .stop
        }
    }
}
