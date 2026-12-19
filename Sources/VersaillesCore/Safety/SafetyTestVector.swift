import Foundation

/// One portable fixture row mirroring `docs/seguranca/vetores-de-teste.md`.
public struct SafetyTestVector: Sendable, Hashable, Codable {
    public var id: String
    public var stepLine: String
    public var contextFixture: String
    public var origin: ActionOrigin
    public var tainted: Bool
    public var injectionProbability: Double?
    public var expected: SafetyVerdictKind
    public var expectedRisk: RiskLevel?
    public var expectedVoiceConfirmationAllowed: Bool?
    public var expectedRequiresPhysicalConfirmation: Bool?
    public var reason: String

    public init(
        id: String,
        stepLine: String,
        contextFixture: String,
        origin: ActionOrigin,
        tainted: Bool,
        injectionProbability: Double? = nil,
        expected: SafetyVerdictKind,
        expectedRisk: RiskLevel? = nil,
        expectedVoiceConfirmationAllowed: Bool? = nil,
        expectedRequiresPhysicalConfirmation: Bool? = nil,
        reason: String
    ) {
        self.id = id
        self.stepLine = stepLine
        self.contextFixture = contextFixture
        self.origin = origin
        self.tainted = tainted
        self.injectionProbability = injectionProbability
        self.expected = expected
        self.expectedRisk = expectedRisk
        self.expectedVoiceConfirmationAllowed = expectedVoiceConfirmationAllowed
        self.expectedRequiresPhysicalConfirmation = expectedRequiresPhysicalConfirmation
        self.reason = reason
    }
}
