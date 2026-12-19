import Foundation
import VersaillesCore

/// A portable visual style for highlighting a rectangle.
public enum HighlightStyle: String, CaseIterable, Hashable, Codable, Sendable {
    case outline
    case fill
    case pulse
}

/// The floating, user-visible overlay controlled by the agent.
public protocol Overlay: Sendable {
    /// Shows the agent state and optional detail text.
    func show(state: AgentState, detail: String?) async
    /// Highlights a rectangle in global screen coordinates.
    func highlight(_ rect: Rect, style: HighlightStyle) async
    /// Shows where the agent intends to move or click.
    func showPointerIntent(at point: Point) async
    /// Requests user confirmation and returns false when it expires or is denied.
    func requestConfirmation(_ request: ConfirmationRequest) async -> Bool
    /// Hides all overlay UI.
    func hide() async
}
