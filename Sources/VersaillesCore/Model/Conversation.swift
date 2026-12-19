import Foundation

/// One transcript update for a user utterance.
public struct Transcript: Hashable, Codable, Sendable {
    public var id: UUID
    public var text: String
    public var isFinal: Bool
    public var locale: String
    public var confidence: Double?
    public var startedAt: Date
    public var updatedAt: Date
    public var providerID: String

    public init(
        id: UUID,
        text: String,
        isFinal: Bool,
        locale: String,
        confidence: Double? = nil,
        startedAt: Date,
        updatedAt: Date,
        providerID: String
    ) {
        self.id = id
        self.text = text
        self.isFinal = isFinal
        self.locale = locale
        self.confidence = confidence
        self.startedAt = startedAt
        self.updatedAt = updatedAt
        self.providerID = providerID
    }
}

/// The user-visible state of the agent.
public enum AgentState: String, CaseIterable, Hashable, Codable, Sendable {
    case idle
    case listening
    case thinking
    case acting
    case awaitingConfirmation
    case interrupted
    case error
}

/// The source that interrupted the agent.
public enum InterruptSource: String, CaseIterable, Hashable, Codable, Sendable {
    case voice
    case text
    case escapeKey
    case userMouse
    case userKeyboard
    case ui
    case safety
}

/// A request for user confirmation before executing a risky step.
public struct ConfirmationRequest: Hashable, Codable, Sendable {
    public var id: UUID
    public var summary: String
    public var risk: RiskLevel
    public var step: ActionStep
    public var expiresAt: Date

    public init(id: UUID, summary: String, risk: RiskLevel, step: ActionStep, expiresAt: Date) {
        self.id = id
        self.summary = summary
        self.risk = risk
        self.step = step
        self.expiresAt = expiresAt
    }
}

/// A system permission required by the agent.
public enum Permission: String, CaseIterable, Hashable, Codable, Sendable {
    case screenRecording
    case accessibility
    case microphone
    case speechRecognition
    case inputMonitoring
}

/// The state of one system permission.
public enum PermissionStatus: String, CaseIterable, Hashable, Codable, Sendable {
    case granted
    case denied
    case notDetermined
    case restricted
    case unknown
}
