import Foundation

/// Usage metadata of one injection-detection model call.
public struct InjectionUsage: Sendable, Hashable, Codable {
    public var model: String
    public var inputTokens: Int?
    public var latency: Duration
    public var estimatedCostUSD: Double?

    public init(model: String, inputTokens: Int? = nil, latency: Duration, estimatedCostUSD: Double? = nil) {
        self.model = model
        self.inputTokens = inputTokens
        self.latency = latency
        self.estimatedCostUSD = estimatedCostUSD
    }
}

/// The result of one injection detection assessment.
public struct InjectionAssessment: Sendable, Hashable, Codable {
    public var probability: Double
    public var providerID: String?
    public var usage: InjectionUsage?

    public init(probability: Double, providerID: String? = nil, usage: InjectionUsage? = nil) {
        self.probability = probability
        self.providerID = providerID
        self.usage = usage
    }
}

/// A detector implementation supplied outside the portable core.
public protocol InjectionDetecting: Sendable {
    func assessInjection(text: String) async throws -> InjectionAssessment
}

/// The operational zone of an injection probability.
public enum InjectionZone: String, Sendable, Hashable, Codable {
    case benign
    case observed
    case suspicious
    case probableInjection
}

/// Maps detector scores to the versioned safety thresholds.
public enum InjectionThresholdPolicy {
    public static func zone(for probability: Double, policy: SafetyPolicy) -> InjectionZone {
        if probability.isNaN { return .probableInjection }
        if probability >= policy.injectionHardThreshold { return .probableInjection }
        if probability >= policy.injectionTaintThreshold { return .suspicious }
        if probability >= policy.injectionLogThreshold { return .observed }
        return .benign
    }
}
