import Foundation

/// A category of sensitive content recognized before evidence leaves the machine.
public enum RedactionCategory: String, Sendable, Hashable, Codable, CaseIterable {
    case paymentCard
    case secureFieldValue
    case apiKey
    case privateKey
    case bearerToken
    case basicAuth
    case credentialedURL
    case jwt
    case sessionCookie
    case otp
    case governmentID
    case emailAddress
    case phoneNumber
    case postalAddress
    case personName
    case monetaryAmount
    case userDefined
}

/// Counts and categories of redactions. It never contains the sensitive values themselves.
public struct RedactionReport: Sendable, Hashable, Codable {
    public var replacements: Int
    public var categories: Set<RedactionCategory>

    public init(replacements: Int, categories: Set<RedactionCategory>) {
        self.replacements = replacements
        self.categories = categories
    }

    static let empty = RedactionReport(replacements: 0, categories: [])

    mutating func merge(_ other: RedactionReport) {
        replacements += other.replacements
        categories.formUnion(other.categories)
    }

    func merged(_ other: RedactionReport) -> RedactionReport {
        var copy = self
        copy.merge(other)
        return copy
    }
}

/// Redacted text plus its non-sensitive redaction report.
public struct RedactedText: Sendable, Hashable, Codable {
    public var text: String
    public var report: RedactionReport

    public init(text: String, report: RedactionReport) {
        self.text = text
        self.report = report
    }
}

/// Versioned privacy-redaction configuration. Locked categories are fail-closed.
public struct PrivacyRedactionConfiguration: Sendable, Hashable, Codable {
    public var enabledCategories: Set<RedactionCategory>
    public var lockedCategories: Set<RedactionCategory>
    public var additionalSensitiveTerms: [String]
    public var strictMode: Bool

    public init(
        enabledCategories: Set<RedactionCategory>,
        lockedCategories: Set<RedactionCategory>,
        additionalSensitiveTerms: [String],
        strictMode: Bool
    ) {
        self.enabledCategories = enabledCategories
        self.lockedCategories = lockedCategories
        self.additionalSensitiveTerms = additionalSensitiveTerms
        self.strictMode = strictMode
    }

    /// The conservative default configuration defined by the safety policy.
    public static let `default` = PrivacyRedactionConfiguration(
        enabledCategories: [
            .paymentCard, .secureFieldValue, .apiKey, .privateKey, .bearerToken, .basicAuth,
            .credentialedURL, .jwt, .sessionCookie, .otp, .governmentID, .userDefined,
        ],
        lockedCategories: [
            .paymentCard, .secureFieldValue, .apiKey, .privateKey, .bearerToken, .basicAuth,
            .credentialedURL, .jwt, .sessionCookie, .otp,
        ],
        additionalSensitiveTerms: [],
        strictMode: false
    )
}

/// A transcript after privacy redaction.
public struct RedactedTranscript: Sendable, Hashable, Codable {
    public var transcript: Transcript
    public var report: RedactionReport

    public init(transcript: Transcript, report: RedactionReport) {
        self.transcript = transcript
        self.report = report
    }
}

/// An accessibility snapshot after privacy redaction.
public struct RedactedAccessibilitySnapshot: Sendable, Hashable, Codable {
    public var snapshot: AccessibilitySnapshot
    public var report: RedactionReport

    public init(snapshot: AccessibilitySnapshot, report: RedactionReport) {
        self.snapshot = snapshot
        self.report = report
    }
}

/// OCR text associated with a normalized rectangle in the image that would be sent to a provider.
public struct RecognizedTextRegion: Sendable, Hashable, Codable {
    public var text: String
    public var frame: Rect

    public init(text: String, frame: Rect) {
        self.text = text
        self.frame = frame
    }
}

/// One opaque image mask in normalized image coordinates.
public struct RedactionMask: Sendable, Hashable, Codable {
    public var rect: Rect
    public var category: RedactionCategory

    public init(rect: Rect, category: RedactionCategory) {
        self.rect = rect
        self.category = category
    }
}

/// The platform-independent plan used by the platform layer to paint image masks.
public struct ImageRedactionPlan: Sendable, Hashable, Codable {
    public var masks: [RedactionMask]

    public init(masks: [RedactionMask]) {
        self.masks = masks
    }
}

/// Portable privacy redactor for text, transcripts, accessibility trees and OCR-derived image masks.
public struct PrivacyRedactor: Sendable {
    public var configuration: PrivacyRedactionConfiguration
    private let knownSecrets: [Secret]

    private static let mandatoryCategories: Set<RedactionCategory> = [
        .paymentCard, .secureFieldValue, .apiKey, .privateKey, .bearerToken, .basicAuth,
        .credentialedURL, .jwt, .sessionCookie, .otp,
    ]

    private static let strictOptionalCategories: Set<RedactionCategory> = [
        .emailAddress, .phoneNumber, .postalAddress, .personName, .monetaryAmount,
    ]

    private static let orderedCategories: [RedactionCategory] = [
        .privateKey, .credentialedURL, .jwt, .bearerToken, .basicAuth, .sessionCookie,
        .apiKey, .otp, .paymentCard, .governmentID, .emailAddress, .phoneNumber,
        .postalAddress, .personName, .monetaryAmount, .userDefined,
    ]

    public init(configuration: PrivacyRedactionConfiguration = .default, knownSecrets: [Secret] = []) {
        self.configuration = configuration
        self.knownSecrets = knownSecrets
    }

    /// Redacts sensitive shapes from free text. The result is suitable for provider evidence, not for logs by itself.
    public func redactText(_ text: String) -> RedactedText {
        var working = text
        var report = RedactionReport.empty

        let known = SecretPatternMatcher.redactKnownSecrets(in: working, secrets: knownSecrets)
        working = known.text
        report.merge(known.report)

        for category in Self.orderedCategories where isEnabled(category) {
            if category == .userDefined {
                for term in configuration.additionalSensitiveTerms where !term.isEmpty {
                    let count = working.components(separatedBy: term).count - 1
                    guard count > 0 else { continue }
                    working = working.replacingOccurrences(of: term, with: placeholder(for: category))
                    report.replacements += count
                    report.categories.insert(.userDefined)
                }
                continue
            }

            let redacted: RedactedText
            if category == .paymentCard {
                redacted = redactPaymentCards(in: working)
            } else if let pattern = pattern(for: category) {
                redacted = redactPattern(pattern, category: category, in: working)
            } else {
                redacted = RedactedText(text: working, report: .empty)
            }
            working = redacted.text
            report.merge(redacted.report)
        }

        return RedactedText(text: working, report: report)
    }

    /// Redacts the text of a transcript while preserving timing, locale, confidence and provenance.
    public func redactTranscript(_ transcript: Transcript) -> RedactedTranscript {
        let redacted = redactText(transcript.text)
        var copy = transcript
        copy.text = redacted.text
        return RedactedTranscript(transcript: copy, report: redacted.report)
    }

    /// Redacts user-visible text in an accessibility snapshot while preserving structure, geometry and state.
    public func redactAccessibilitySnapshot(_ snapshot: AccessibilitySnapshot) -> RedactedAccessibilitySnapshot {
        var report = RedactionReport.empty
        var windowTitle = snapshot.windowTitle
        if let title = windowTitle {
            let redacted = redactText(title)
            windowTitle = redacted.text
            report.merge(redacted.report)
        }

        let elements = snapshot.elements.map { element -> ScreenElement in
            var copy = element
            if isSecureElement(element) {
                if copy.value != nil {
                    copy.value = nil
                    report.replacements += 1
                    report.categories.insert(.secureFieldValue)
                }
            } else if let value = copy.value {
                let redacted = redactText(value)
                copy.value = redacted.text
                report.merge(redacted.report)
            }

            if let title = copy.title {
                let redacted = redactText(title)
                copy.title = redacted.text
                report.merge(redacted.report)
            }
            if let label = copy.label {
                let redacted = redactText(label)
                copy.label = redacted.text
                report.merge(redacted.report)
            }
            if let placeholder = copy.placeholder {
                let redacted = redactText(placeholder)
                copy.placeholder = redacted.text
                report.merge(redacted.report)
            }
            if let help = copy.help {
                let redacted = redactText(help)
                copy.help = redacted.text
                report.merge(redacted.report)
            }
            return copy
        }

        let redactedSnapshot = AccessibilitySnapshot(
            app: snapshot.app,
            windowTitle: windowTitle,
            elements: elements,
            capturedAt: snapshot.capturedAt,
            truncated: snapshot.truncated,
            focusedElement: snapshot.focusedElement
        )
        return RedactedAccessibilitySnapshot(snapshot: redactedSnapshot, report: report)
    }

    /// Produces normalized masks for OCR regions whose text matches enabled sensitive categories.
    public func planImageRedactions(_ regions: [RecognizedTextRegion]) -> ImageRedactionPlan {
        var masks: [RedactionMask] = []
        for region in regions {
            let redacted = redactText(region.text)
            guard redacted.report.replacements > 0 else { continue }
            for category in redacted.report.categories.sorted(by: { $0.rawValue < $1.rawValue }) {
                masks.append(RedactionMask(rect: region.frame, category: category))
            }
        }
        return ImageRedactionPlan(masks: masks)
    }

    private func isEnabled(_ category: RedactionCategory) -> Bool {
        if Self.mandatoryCategories.contains(category) { return true }
        if configuration.lockedCategories.contains(category) { return true }
        if configuration.enabledCategories.contains(category) { return true }
        return configuration.strictMode && Self.strictOptionalCategories.contains(category)
    }

    private func placeholder(for category: RedactionCategory) -> String {
        switch category {
        case .paymentCard: return "<redacted:credit-card>"
        case .secureFieldValue: return "<redacted:secure-field>"
        case .apiKey: return "<redacted:api-key>"
        case .privateKey: return "<redacted:private-key>"
        case .bearerToken: return "<redacted:bearer-token>"
        case .basicAuth: return "<redacted:basic-auth>"
        case .credentialedURL: return "<redacted:credentialed-url>"
        case .jwt: return "<redacted:jwt>"
        case .sessionCookie: return "<redacted:session-cookie>"
        case .otp: return "<redacted:otp>"
        case .governmentID: return "<redacted:government-id>"
        case .emailAddress: return "<redacted:email>"
        case .phoneNumber: return "<redacted:phone>"
        case .postalAddress: return "<redacted:address>"
        case .personName: return "<redacted:person>"
        case .monetaryAmount: return "<redacted:monetary-amount>"
        case .userDefined: return "<redacted:user-defined>"
        }
    }

    private func pattern(for category: RedactionCategory) -> String? {
        switch category {
        case .privateKey:
            return #"(?is)-----BEGIN [A-Z ]*PRIVATE KEY-----.*?-----END [A-Z ]*PRIVATE KEY-----"#
        case .credentialedURL:
            return #"(?i)\b([a-z][a-z0-9+.\-]*)://[^\s:/@]+:[^\s@]+@[^\s]+"#
        case .jwt:
            return #"(?i)\beyJ[A-Za-z0-9_\-]{8,}\.[A-Za-z0-9_\-]{8,}\.[A-Za-z0-9_\-]{8,}\b"#
        case .bearerToken:
            return #"(?i)\b(?:Bearer|Token)\s+[A-Za-z0-9._~+/=\-]{8,}"#
        case .basicAuth:
            return #"(?i)\bBasic\s+[A-Za-z0-9._~+/=\-]{8,}"#
        case .sessionCookie:
            return #"(?i)\b(?:session[_-]?token|sessionid|sid|cookie)\b\s*[:=]\s*[^\s,;]+"#
        case .apiKey:
            let keyShapes = #"(?i)(sk-ant-[A-Za-z0-9_\-]{8,}|sk-or-[A-Za-z0-9_\-]{8,}|sk-proj-[A-Za-z0-9_\-]{8,}|sk-live-[A-Za-z0-9_\-]{8,}|sk_live_[A-Za-z0-9]{8,}|rk_live_[A-Za-z0-9]{8,}|sk-[A-Za-z0-9_\-]{8,}|github_pat_[A-Za-z0-9_]{8,}|gh[opusra]_[A-Za-z0-9_]{8,}|glpat-[A-Za-z0-9_\-]{8,}|hf_[A-Za-z0-9]{8,}|npm_[A-Za-z0-9]{8,}|pypi-[A-Za-z0-9_\-]{8,}|AIza[0-9A-Za-z_\-]{8,}|(?:AKIA|ASIA)[0-9A-Z]{8,}|xox[baprs]-[A-Za-z0-9\-]{8,}|gsk_[A-Za-z0-9_\-]{8,}|xai-[A-Za-z0-9_\-]{8,})"#
            let keyValues = #"(?i)\b(?:api[_-]?key|access[_-]?token|auth[_-]?token|secret|password|passwd)\b\s*[:=]\s*[^\s,;]+"#
            return keyShapes + "|" + keyValues
        case .otp:
            return #"(?i)\b(?:otp|2fa|verification code|security code|código(?: de verificação)?|codigo(?: de verificacao)?)\s*(?:is|é|:)?\s*\d{6,8}\b"#
        case .governmentID:
            return #"(?<!\d)(?:\d{3}\.?\d{3}\.?\d{3}-?\d{2}|\d{3}-\d{2}-\d{4})(?!\d)"#
        case .emailAddress:
            return #"(?i)\b[A-Z0-9._%+\-]+@[A-Z0-9.\-]+\.[A-Z]{2,}\b"#
        case .phoneNumber:
            return #"(?<!\d)(?:\+?\d[ .()-]?){8,14}\d(?!\d)"#
        case .postalAddress:
            return #"(?i)\b\d{1,6}\s+[A-Za-z0-9 .'\-]{2,80}\s(?:street|st|avenue|ave|road|rd|rua|avenida|av|estrada|alameda)\b[^\n,;]{0,80}"#
        case .personName:
            return #"\b[A-ZÁÀÂÃÉÈÊÍÏÓÔÕÖÚÇ][a-záàâãéèêíïóôõöúç]+(?:\s+[A-ZÁÀÂÃÉÈÊÍÏÓÔÕÖÚÇ][a-záàâãéèêíïóôõöúç]+){1,3}\b"#
        case .monetaryAmount:
            return #"(?i)\b(?:R\$|US\$|\$|€|£)\s?\d+(?:[.,]\d{2})?\b|\b\d+(?:[.,]\d{2})\s?(?:reais|usd|dollars|euros)\b"#
        case .paymentCard, .secureFieldValue, .userDefined:
            return nil
        }
    }

    private func redactPattern(_ pattern: String, category: RedactionCategory, in text: String) -> RedactedText {
        let result = SecretPatternMatcher.replacingMatches(
            pattern: pattern,
            in: text,
            template: placeholder(for: category)
        )
        guard result.count > 0 else { return RedactedText(text: text, report: .empty) }
        return RedactedText(
            text: result.text,
            report: RedactionReport(replacements: result.count, categories: [category])
        )
    }

    private func redactPaymentCards(in text: String) -> RedactedText {
        let matches = SecretPatternMatcher.paymentCardMatches(in: text)
        guard !matches.isEmpty else { return RedactedText(text: text, report: .empty) }
        var redacted = text
        for match in matches.reversed() {
            guard let range = Range(match.range, in: redacted) else { continue }
            redacted.replaceSubrange(range, with: placeholder(for: .paymentCard))
        }
        return RedactedText(
            text: redacted,
            report: RedactionReport(replacements: matches.count, categories: [.paymentCard])
        )
    }

    private func isSecureElement(_ element: ScreenElement) -> Bool {
        SafetyTextAnalysis.isSecureElementEvidence(element)
    }
}
