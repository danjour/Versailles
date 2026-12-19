import Foundation
import VersaillesCore
import VersaillesProviders

/// A scripted decision rule; returning nil passes the request to the next rule.
public typealias DecisionRule = @Sendable (DecisionRequest) -> DecisionResponse?

/// A scripted decision provider with configurable simulated latency.
public actor FakeDecisionProvider: DecisionProvider {
    public nonisolated let id: ProviderID
    public nonisolated let kind = ProviderKind.decision
    public nonisolated let displayName: String
    public nonisolated let capabilities: Set<Capability>
    public nonisolated let limits: DecisionLimits

    private let rules: [DecisionRule]
    private let latency: Duration
    private let failure: VersaillesError?
    private var requests: [DecisionRequest] = []
    private var warmUps = 0

    public init(
        id: ProviderID = ProviderID(rawValue: "fake-decision"),
        displayName: String = "Fake Decision Provider",
        capabilities: Set<Capability> = [.decisionNoul, .decisionChoice, .decisionScore, .decisionBox],
        limits: DecisionLimits = DecisionLimits(maxQuestions: 16, contextTokens: 128_000),
        rules: [DecisionRule] = [],
        latency: Duration = .zero,
        failure: VersaillesError? = nil
    ) {
        self.id = id
        self.displayName = displayName
        self.capabilities = capabilities
        self.limits = limits
        self.rules = rules
        self.latency = latency
        self.failure = failure
    }

    /// Creates a provider that always returns the same answers.
    public init(
        id: ProviderID = ProviderID(rawValue: "fake-decision"),
        answers: [String: DecisionAnswer],
        model: String = "fake-decision-model",
        latency: Duration = .zero,
        capabilities: Set<Capability> = [.decisionNoul, .decisionChoice, .decisionScore, .decisionBox]
    ) {
        let response = DecisionResponse(
            answers: answers,
            usage: DecisionUsage(model: model, inputTokens: 0, latency: latency, estimatedCostUSD: 0)
        )
        self.init(
            id: id,
            capabilities: capabilities,
            rules: [{ _ in response }],
            latency: latency
        )
    }

    /// Returns requests received so far.
    public func recordedRequests() -> [DecisionRequest] {
        requests
    }

    /// Returns how many warm-up calls were received.
    public func warmUpCount() -> Int {
        warmUps
    }

    public func decide(_ request: DecisionRequest) async throws -> DecisionResponse {
        requests.append(request)
        if latency > .zero {
            try await Task.sleep(for: latency)
        }
        if let failure {
            throw failure
        }
        for rule in rules {
            if let response = rule(request) {
                return response
            }
        }
        return defaultResponse(for: request)
    }

    public func warmUp() async {
        warmUps += 1
    }

    private func defaultResponse(for request: DecisionRequest) -> DecisionResponse {
        var answers: [String: DecisionAnswer] = [:]
        for (key, question) in request.questions {
            switch question.kind {
            case .noul:
                answers[key] = .noul(1)
            case let .choice(options, allowNone):
                let scores = Dictionary(uniqueKeysWithValues: options.map { ($0.key, 0.5) })
                answers[key] = .choice(key: allowNone ? nil : options.first?.key, scores: scores)
            case .score:
                answers[key] = .score(1)
            case .box:
                answers[key] = .box(Rect(x: 0, y: 0, width: 1, height: 1), confidence: 1)
            }
        }
        return DecisionResponse(
            answers: answers,
            usage: DecisionUsage(model: "fake-decision-model", inputTokens: 0, latency: latency, estimatedCostUSD: 0)
        )
    }
}
