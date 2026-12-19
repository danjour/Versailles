import Foundation
import VersaillesCore

/// A scripted injection detector for portable safety tests.
public actor FakeInjectionDetector: InjectionDetecting {
    private var assessments: [InjectionAssessment]
    private let defaultAssessment: InjectionAssessment
    private let failure: VersaillesError?
    private var texts: [String] = []

    public init(
        assessments: [InjectionAssessment] = [],
        defaultProbability: Double = 0,
        providerID: String? = "fake-injection-detector",
        failure: VersaillesError? = nil
    ) {
        self.assessments = assessments
        self.defaultAssessment = InjectionAssessment(probability: defaultProbability, providerID: providerID)
        self.failure = failure
    }

    /// Convenience initializer for a detector that always returns one probability.
    public init(probability: Double, providerID: String? = "fake-injection-detector") {
        self.init(defaultProbability: probability, providerID: providerID)
    }

    /// Returns texts received so far.
    public func recordedTexts() -> [String] {
        texts
    }

    public func assessInjection(text: String) async throws -> InjectionAssessment {
        texts.append(text)
        if let failure { throw failure }
        if !assessments.isEmpty {
            return assessments.removeFirst()
        }
        return defaultAssessment
    }
}
