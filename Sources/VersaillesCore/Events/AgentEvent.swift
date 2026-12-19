import Foundation

/// An event emitted by the agent loop for the interface, journal and observers.
public enum AgentEvent: Hashable, Codable, Sendable {
    case stateChanged(AgentState)
    case transcript(Transcript)
    case stepProposed(ActionStep)
    case stepFinished(ActionStep, ActionOutcome)
    case confirmationRequested(ConfirmationRequest)
    case interrupted(InterruptSource)
    case assistantSpeech(String)
    case failure(VersaillesError)
}
