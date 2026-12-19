import Foundation

/// Stop/pause detection (fastpath.md §2): pre-grammar, verb position only.
public enum StopPhrases: Sendable {
    /// Whether the normalized utterance is a stop/pause command.
    /// Requires the stop phrase at verb position (start, after a politeness
    /// lead like "obrigado,"/"thanks,", or anywhere for the unambiguous forms).
    public static func isStop(normalized: String, config: FastPathConfig) -> Bool {
        let words = TextNormalizer.words(normalized)
        guard !words.isEmpty else { return false }
        let joined = words.joined(separator: " ")

        // Exact full-phrase stops.
        if config.stopPhrases.contains(joined) { return true }

        // Unambiguous stop words at verb position (first token).
        let verbStops: Set<String> = [
            "para", "pare", "chega", "cancela", "aborta", "interrompe",
            "pausa", "pausar", "espera", "aguenta", "segura",
            "stop", "halt", "cancel", "abort", "pause", "wait"
        ]
        if let first = words.first, verbStops.contains(first) {
            // False-positive guards: "para" as preposition ("para onde..."),
            // "espera ele/ele responder" addressed to a third party.
            if first == "para", words.count >= 2, words[1] == "onde" { return false }
            if first == "espera", words.count >= 2, words[1] == "ele" || words[1] == "ela" { return false }
            if first == "wait", words.count >= 2, words[1] == "for" { return false }
            if first == "stop", words.count >= 2, words[1] == "at" { return false }
            return true
        }

        // Polite lead-ins ending in a stop ("obrigado, pode parar", "thanks, you can stop now").
        let leads = ["obrigado", "valeu", "thanks", "thank you"]
        if let first = words.first, leads.contains(first) {
            if joined.contains("pode parar") || joined.contains("can stop") || joined.contains("stop now") {
                return true
            }
        }
        // "pode parar" anywhere as a closing phrase.
        if joined.hasSuffix("pode parar") { return true }
        // "espera, nao faz isso" (stop + veto): first token already handled above.
        return false
    }
}
