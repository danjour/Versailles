import Foundation

/// Formats safety decisions for local logs without carrying action payloads or secret values.
public enum SafetyLogFormatter {
    private static let previewLimit = 300

    /// Returns a single-line payload-free summary of one evaluation.
    public static func redactedSummary(for evaluation: SafetyEvaluation, step: ActionStep) -> String {
        let redactedSummary = PrivacyRedactor().redactText(evaluation.summary).text
        let truncatedSummary = String(redactedSummary.prefix(previewLimit))
        let reasons = evaluation.reasons.map(\.rawValue).joined(separator: ",")
        let action = SafetyTextAnalysis.actionDescription(step.action)
        return "verdict=\(evaluation.verdict.rawValue) risk=\(evaluation.risk.rawValue) origin=\(step.origin.rawValue) action=\(action) reasons=[\(reasons)] summary=\"\(truncatedSummary)\""
    }
}
