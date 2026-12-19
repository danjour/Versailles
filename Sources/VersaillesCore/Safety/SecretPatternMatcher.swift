import Foundation

/// Local, deterministic matchers for credential and payment-card shapes.
///
/// These matchers are intentionally conservative helper rules. They never prove that a string is safe;
/// they only recognize shapes that must not become agent payloads or provider evidence.
public enum SecretPatternMatcher {
    /// Replaces exact occurrences of known secrets without exposing their values in the report.
    public static func redactKnownSecrets(in text: String, secrets: [Secret]) -> RedactedText {
        var redacted = text
        var replacements = 0
        var categories = Set<RedactionCategory>()

        for secret in secrets {
            let value = secret.reveal()
            guard !value.isEmpty else { continue }
            let count = redacted.components(separatedBy: value).count - 1
            guard count > 0 else { continue }
            redacted = redacted.replacingOccurrences(of: value, with: "<redacted:known-secret>")
            replacements += count
            categories.insert(.apiKey)
        }

        return RedactedText(text: redacted, report: RedactionReport(replacements: replacements, categories: categories))
    }

    /// Returns whether text contains a common credential, token, key, cookie or credentialed URL shape.
    public static func containsSecret(_ text: String) -> Bool {
        if containsMatch(pattern: #"(?is)-----BEGIN [A-Z ]*PRIVATE KEY-----.*?-----END [A-Z ]*PRIVATE KEY-----"#, in: text) {
            return true
        }
        if containsMatch(pattern: #"(?i)\beyJ[A-Za-z0-9_\-]{8,}\.[A-Za-z0-9_\-]{8,}\.[A-Za-z0-9_\-]{8,}\b"#, in: text) {
            return true
        }
        if containsMatch(pattern: #"(?i)\b(Bearer|Basic|Token)\s+[A-Za-z0-9._~+/=\-]{8,}"#, in: text) {
            return true
        }
        if containsMatch(pattern: #"(?i)\b([a-z][a-z0-9+.\-]*)://[^\s:/@]+:[^\s@]+@"#, in: text) {
            return true
        }
        if containsMatch(pattern: #"(?i)\b(?:api[_-]?key|access[_-]?token|auth[_-]?token|session[_-]?token|secret|password|passwd|cookie)\b\s*[:=]\s*[^\s,;]+"#, in: text) {
            return true
        }
        if containsMatch(pattern: #"(?i)(sk-ant-[A-Za-z0-9_\-]{8,}|sk-or-[A-Za-z0-9_\-]{8,}|sk-proj-[A-Za-z0-9_\-]{8,}|sk-live-[A-Za-z0-9_\-]{8,}|sk_live_[A-Za-z0-9]{8,}|rk_live_[A-Za-z0-9]{8,}|sk-[A-Za-z0-9_\-]{8,}|github_pat_[A-Za-z0-9_]{8,}|gh[opusra]_[A-Za-z0-9_]{8,}|glpat-[A-Za-z0-9_\-]{8,}|hf_[A-Za-z0-9]{8,}|npm_[A-Za-z0-9]{8,}|pypi-[A-Za-z0-9_\-]{8,}|AIza[0-9A-Za-z_\-]{8,}|(?:AKIA|ASIA)[0-9A-Z]{8,}|xox[baprs]-[A-Za-z0-9\-]{8,}|gsk_[A-Za-z0-9_\-]{8,}|xai-[A-Za-z0-9_\-]{8,})"#, in: text) {
            return true
        }
        return false
    }

    /// Returns whether a digit sequence has the length and Luhn checksum of a payment card.
    public static func isLikelyPaymentCardNumber(_ digits: String) -> Bool {
        let onlyDigits = digits.filter(\.isNumber)
        return (12...19).contains(onlyDigits.count) && passesLuhn(onlyDigits)
    }

    /// Runs the Luhn checksum over a digit sequence.
    public static func passesLuhn(_ digits: String) -> Bool {
        let values = digits.compactMap { $0.wholeNumberValue }
        guard values.count == digits.count, !values.isEmpty else { return false }
        var sum = 0
        for (offset, digit) in values.reversed().enumerated() {
            var value = digit
            if offset % 2 == 1 {
                value *= 2
                if value > 9 { value -= 9 }
            }
            sum += value
        }
        return sum % 10 == 0
    }

    /// Finds payment-card-like digit sequences in free text, including spaces and common separators.
    static func paymentCardMatches(in text: String) -> [NSTextCheckingResult] {
        guard let regex = try? NSRegularExpression(pattern: #"(?<!\d)(?:\d[ .-]?){11,18}\d(?!\d)"#) else { return [] }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return regex.matches(in: text, range: range).filter { match in
            guard let swiftRange = Range(match.range, in: text) else { return false }
            return isLikelyPaymentCardNumber(String(text[swiftRange]))
        }
    }

    static func containsMatch(pattern: String, in text: String) -> Bool {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return false }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return regex.firstMatch(in: text, range: range) != nil
    }

    static func replacingMatches(
        pattern: String,
        in text: String,
        template: String
    ) -> (text: String, count: Int) {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return (text, 0) }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        let count = regex.numberOfMatches(in: text, range: range)
        guard count > 0 else { return (text, 0) }
        return (regex.stringByReplacingMatches(in: text, range: range, withTemplate: template), count)
    }
}
