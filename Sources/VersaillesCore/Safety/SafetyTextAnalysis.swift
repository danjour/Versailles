import Foundation

/// Shared text, shell and URL analysis helpers for the deterministic safety rules.
enum SafetyTextAnalysis {
    private static let posix = Locale(identifier: "en_US_POSIX")

    /// Normalizes case, diacritics, whitespace, quotes and invisible Unicode characters.
    static func normalized(_ text: String) -> String {
        let replaced = text
            .replacingOccurrences(of: "“", with: "\"")
            .replacingOccurrences(of: "”", with: "\"")
            .replacingOccurrences(of: "‘", with: "'")
            .replacingOccurrences(of: "’", with: "'")
        let initiallyMapped = replaceCommonConfusables(in: replaced)
        let folded = initiallyMapped.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: posix)
        // Case folding can turn uppercase Cyrillic/Greek lookalikes into lowercase ones;
        // map once more after folding so uppercase confusables cannot bypass matching.
        let confusableMapped = replaceCommonConfusables(in: folded)
        let scalars = confusableMapped.unicodeScalars.compactMap { scalar -> Unicode.Scalar? in
            switch scalar.value {
            case 0x00AD, 0x200B...0x200F, 0x202A...0x202E, 0x2060...0x206F, 0xFEFF:
                return nil
            case 0xFF01...0xFF5E:
                return Unicode.Scalar(scalar.value - 0xFEE0)
            default:
                return CharacterSet.controlCharacters.contains(scalar) ? nil : scalar
            }
        }
        let cleaned = String(String.UnicodeScalarView(scalars))
        return cleaned
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
    }

    /// Maps common Cyrillic/Greek lookalikes used in command and label evasion.
    /// This affects only matching; the original user-visible text is never mutated.
    private static func replaceCommonConfusables(in text: String) -> String {
        let pairs: [(UInt32, Character)] = [
            (0x0430, "a"), (0x0435, "e"), (0x043E, "o"), (0x0440, "p"), (0x0441, "c"),
            (0x0445, "x"), (0x0443, "y"), (0x043C, "m"), (0x0442, "t"), (0x043D, "h"),
            (0x043A, "k"), (0x0432, "b"), (0x0455, "s"), (0x0456, "i"), (0x0458, "j"),
            (0x03B1, "a"), (0x03B5, "e"), (0x03BF, "o"), (0x03C1, "p"), (0x03C4, "t"),
            (0x03C7, "x"), (0x03BD, "v"), (0x03BC, "m"), (0x03B9, "i"), (0x03BA, "k"), (0x03C5, "u"),
        ]
        var map: [Character: Character] = [:]
        for (scalarValue, replacement) in pairs {
            if let scalar = Unicode.Scalar(scalarValue) {
                map[Character(scalar)] = replacement
            }
        }
        return String(text.map { map[$0] ?? $0 })
    }

    /// Concatenates user-visible element text that can disclose the semantic effect of a target.
    static func elementText(_ element: ScreenElement?) -> String {
        guard let element else { return "" }
        return normalized([
            element.title,
            element.label,
            element.value,
            element.placeholder,
            element.help,
            element.subrole,
            element.rawRole,
        ].compactMap { $0 }.joined(separator: " "))
    }

    /// Extracts the payload text of typing-like actions.
    static func typedPayload(_ action: Action) -> String? {
        switch action {
        case let .typeText(text, _): return text
        case let .setValue(_, value): return value
        default: return nil
        }
    }

    /// Returns true when the action can produce a material UI effect on the resolved target.
    static func isMaterialInteraction(_ action: Action) -> Bool {
        switch action {
        case .click, .drag, .typeText, .press, .performElementAction, .setValue, .scroll:
            return true
        case .moveMouse, .openApplication, .openURL, .activate, .wait:
            return false
        }
    }

    /// Returns true when a target resolution is needed before classification can be trusted.
    static func requiresResolvedTarget(_ action: Action) -> Bool {
        switch action {
        case .click, .scroll, .typeText, .performElementAction, .setValue:
            return true
        case .press, .drag:
            return true
        case .moveMouse, .openApplication, .openURL, .activate, .wait:
            return false
        }
    }

    /// Whether a key combo is any common paste shortcut. Additional modifiers do not make paste safe.
    static func isPaste(_ combo: KeyCombo) -> Bool {
        combo.key == "v" && combo.modifiers.contains(.command)
    }

    /// Whether a key combo is any common copy shortcut. Additional modifiers do not make copy safe.
    static func isCopy(_ combo: KeyCombo) -> Bool {
        combo.key == "c" && combo.modifiers.contains(.command)
    }

    /// Whether the target is a secure text field by resolver flag or by direct element evidence.
    static func isSecureTextField(_ target: TargetContext) -> Bool {
        target.isSecureTextField || isSecureElementEvidence(target.element)
    }

    /// Whether accessibility role, subrole or input labels identify a secure text field.
    static func isSecureElementEvidence(_ element: ScreenElement?) -> Bool {
        guard let element else { return false }
        let roleEvidence = normalized([element.rawRole, element.subrole].compactMap { $0 }.joined(separator: " "))
        if roleEvidence.contains("axsecuretextfield") || roleEvidence.contains("securetextfield")
            || containsTerm(roleEvidence, "secure text") {
            return true
        }
        guard element.role == .textField else { return false }
        let labelEvidence = normalized([
            element.title,
            element.label,
            element.placeholder,
            element.help,
        ].compactMap { $0 }.joined(separator: " "))
        return containsAnyTerm(labelEvidence, [
            "password", "senha", "otp", "2fa", "verification code", "codigo de verificacao",
        ])
    }

    /// Returns the best available final field or shell line, or nil when it cannot be reconstructed.
    ///
    /// Shell surfaces are strict: an absent or incomplete final line means an unknown command.
    /// Absolute-block analysis may still inspect a typed payload separately as a fragment.
    static func reconstructedInput(step: ActionStep, context: SafetyContext) -> String? {
        if let effective = context.target.effectiveInput {
            guard effective.isComplete else { return nil }
            return effective.text
        }

        if context.target.isShellSurface {
            return nil
        }
        if case let .typeText(text, _) = step.action {
            return text
        }
        if case let .setValue(_, value) = step.action {
            return value
        }
        return nil
    }

    /// Normalizes shell text before matching anti-evasion rules.
    static func normalizedShell(_ text: String) -> String {
        let continued = text
            .replacingOccurrences(of: "\\\n", with: " ")
            .replacingOccurrences(of: "\\\r\n", with: " ")
        // Expand the shell variables most commonly abused for matcher evasion before
        // punctuation is stripped. `${IFS}` is whitespace and `$HOME` is the home prefix.
        let ifsExpanded = SecretPatternMatcher.replacingMatches(
            pattern: #"(?i)\$(?:\{ifs\}|ifs)(?![a-z0-9_])"#,
            in: continued,
            template: " "
        ).text
        let homeExpanded = SecretPatternMatcher.replacingMatches(
            pattern: #"(?i)\$(?:\{home\}|home)(?![a-z0-9_])"#,
            in: ifsExpanded,
            template: "~"
        ).text
        // Shell quotes do not change the command word in constructions such as r"m".
        // Removing them here is a matcher normalization, not shell parsing or execution.
        let unquoted = homeExpanded
            .replacingOccurrences(of: "\"", with: "")
            .replacingOccurrences(of: "'", with: "")
        // A backslash can escape one character at a time (r\m). Remove it after line
        // continuations have already been folded so the matcher sees the effective text.
        let unescaped = unquoted.replacingOccurrences(of: "\\", with: "")
        return normalized(unescaped)
    }

    /// Returns shell tokens after whitespace normalization. This is not a shell interpreter; it is a conservative classifier.
    static func shellTokens(_ text: String) -> [String] {
        normalizedShell(text).split(separator: " ").map(String.init)
    }

    /// Returns whether a simple command line is within the strict read-only shell allowlist.
    static func isSimpleReadOnlyShellCommand(_ command: String, allowlist: Set<String>) -> Bool {
        let normalized = normalizedShell(command)
        guard !normalized.isEmpty else { return false }
        let forbiddenCharacters: [Character] = ["|", "&", ";", "<", ">", "(", ")", "`", "$", "\\"]
        guard !normalized.contains(where: { forbiddenCharacters.contains($0) }) else { return false }
        let tokens = normalized.split(separator: " ").map(String.init)
        guard let executableToken = tokens.first, allowlist.contains(executableBasename(executableToken)) else { return false }
        let sensitiveFragments = ["~", ".ssh", ".aws", ".kube", ".env", ".netrc", "cookies", "keychain", "keys.env"]
        return !tokens.dropFirst().contains { token in
            sensitiveFragments.contains { fragment in token.contains(fragment) }
        }
    }

    /// Whether a URL scheme executes content or embeds active markup.
    static func isDangerousURLScheme(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased() else { return false }
        if scheme == "javascript" { return true }
        if scheme == "data" {
            let mimeAndBody = normalized(url.absoluteString)
            return mimeAndBody.hasPrefix("data:text/html") || mimeAndBody.contains("script") || mimeAndBody.contains("%3cscript")
        }
        return false
    }

    /// Whether opening this URL would already expose a credential to its destination.
    static func urlContainsEmbeddedSecret(_ url: URL) -> Bool {
        if let password = url.password, !password.isEmpty { return true }
        if containsPossiblyEncodedSecret(url.absoluteString) { return true }
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let items = components.queryItems else { return false }
        let sensitiveNames = ["token", "key", "apikey", "api_key", "secret", "password", "passwd", "cookie", "session", "auth"]
        return items.contains { item in
            let value = item.value ?? ""
            if !value.isEmpty && containsPossiblyEncodedSecret(value) { return true }
            let name = normalized(item.name).replacingOccurrences(of: "-", with: "_")
            return sensitiveNames.contains(where: { name == $0 || name.hasSuffix("_\($0)") }) && !value.isEmpty
        }
    }

    /// Returns whether raw, normalized or repeatedly percent-decoded text contains a credential shape.
    static func containsPossiblyEncodedSecret(_ text: String) -> Bool {
        var current = text
        for _ in 0...3 {
            if containsSecretRespectingEvasion(current) { return true }
            guard let decoded = current.removingPercentEncoding, decoded != current else { break }
            current = decoded
        }
        return false
    }

    /// Returns whether raw or Unicode-normalized text contains a credential shape.
    static func containsSecretRespectingEvasion(_ text: String) -> Bool {
        if SecretPatternMatcher.containsSecret(text) { return true }
        let normalizedText = normalized(text)
        return normalizedText != text && SecretPatternMatcher.containsSecret(normalizedText)
    }

    /// Whether path, query or fragment carry a substantial encoded blob that can exfiltrate local data.
    static func urlCarriesBulkEncodedData(_ url: URL) -> Bool {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return false }
        var candidates: [String] = []
        if let query = components.percentEncodedQuery { candidates.append(query) }
        if let fragment = components.percentEncodedFragment { candidates.append(fragment) }
        candidates.append(components.percentEncodedPath)

        for candidate in candidates {
            for piece in candidate.split(whereSeparator: { "=&#/?".contains($0) }) {
                let value = String(piece)
                guard value.count >= 32 else { continue }
                let base64Like = value.allSatisfy { character in
                    character.isLetter || character.isNumber || character == "+" || character == "/" || character == "=" || character == "-" || character == "_"
                }
                let hexLike = value.allSatisfy(\.isHexDigit)
                if base64Like || hexLike { return true }
            }
        }
        return false
    }

    /// Whether a file URL names a common executable, installer or script.
    static func isExecutableFileURL(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "file" else { return false }
        let pathExtension = url.pathExtension.lowercased()
        return ["app", "pkg", "dmg", "sh", "bash", "zsh", "command", "bin", "exe", "scpt", "applescript", "jar"].contains(pathExtension)
    }

    /// Whether an http(s) URL is ordinary navigation rather than a custom external scheme.
    static func isOrdinaryWebURL(_ url: URL) -> Bool {
        ["http", "https"].contains(url.scheme?.lowercased() ?? "")
    }

    /// Returns the final path component of an executable token.
    static func executableBasename(_ token: String) -> String {
        token.split(separator: "/").last.map(String.init) ?? token
    }

    /// Whether normalized text contains any normalized term as a whole word or phrase.
    static func containsAnyTerm(_ text: String, _ terms: [String]) -> Bool {
        terms.contains { containsTerm(text, $0) }
    }

    /// Whether normalized text contains one normalized term bounded by non-alphanumeric characters.
    static func containsTerm(_ text: String, _ term: String) -> Bool {
        let words = normalized(term).split(separator: " ").map(String.init)
        guard !words.isEmpty else { return false }
        let body = words
            .map { NSRegularExpression.escapedPattern(for: $0) }
            .joined(separator: #"\s+"#)
        return SecretPatternMatcher.containsMatch(
            pattern: "(?<![A-Za-z0-9])" + body + "(?![A-Za-z0-9])",
            in: text
        )
    }

    /// A compact human target description that intentionally omits element values and payloads.
    static func targetDescription(_ context: SafetyContext) -> String {
        PrivacyRedactor().redactText(unredactedTargetDescription(context)).text
    }

    private static func unredactedTargetDescription(_ context: SafetyContext) -> String {
        let base: String
        if let app = context.target.app {
            if let host = context.target.url?.host, !host.isEmpty {
                base = "\(app.name) (\(host))"
            } else if let title = displayText(context.target.windowTitle, limit: 80) {
                base = "\(app.name) (\(title))"
            } else {
                base = displayText(app.name, limit: 80) ?? "the application"
            }
        } else if let host = context.target.url?.host, !host.isEmpty {
            base = host
        } else if let title = displayText(context.target.windowTitle, limit: 80) {
            base = title
        } else {
            base = "the current target"
        }

        let elementLabel = displayText(
            context.target.element?.label ?? context.target.element?.title ?? context.target.element?.placeholder,
            limit: 60
        )
        if let elementLabel, !base.contains(elementLabel) {
            return "\(base) – \(elementLabel)"
        }
        return base
    }

    /// Sanitizes whitespace/control characters and truncates local UI text for a confirmation summary.
    private static func displayText(_ text: String?, limit: Int) -> String? {
        guard let text else { return nil }
        let whitespaceNormalized = text
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        let scalars = whitespaceNormalized.unicodeScalars.filter { scalar in
            switch scalar.value {
            case 0x00AD, 0x200B...0x200F, 0x202A...0x202E, 0x2060...0x206F, 0xFEFF:
                return false
            default:
                return !CharacterSet.controlCharacters.contains(scalar)
            }
        }
        let cleaned = String(String.UnicodeScalarView(scalars))
        guard !cleaned.isEmpty else { return nil }
        return String(cleaned.prefix(limit))
    }

    /// A payload-free, user-facing action label suitable for confirmations and logs.
    static func actionDescription(_ action: Action) -> String {
        PrivacyRedactor().redactText(unredactedActionDescription(action)).text
    }

    private static func unredactedActionDescription(_ action: Action) -> String {
        switch action {
        case let .click(_, button, count):
            let base: String
            switch button {
            case .left: base = "clicar"
            case .right: base = "clicar com o botão direito"
            case .middle: base = "clicar com o botão do meio"
            }
            if count == 2 { return button == .left ? "clicar duas vezes" : "\(base) duas vezes" }
            if count > 2 { return "\(base) \(count) vezes" }
            return base
        case .moveMouse:
            return "mover o cursor"
        case .drag:
            return "arrastar"
        case .scroll:
            return "rolar"
        case .typeText:
            return "digitar texto"
        case let .press(combo):
            return "pressionar \(keyComboDescription(combo))"
        case let .openApplication(name):
            if let name = displayText(name, limit: 60) {
                return "abrir o app \(name)"
            }
            return "abrir um app"
        case .openURL:
            return "abrir uma URL"
        case let .activate(app):
            if let name = displayText(app.name, limit: 60) {
                return "ativar o app \(name)"
            }
            return "ativar um app"
        case let .performElementAction(_, name):
            if let name = displayText(name, limit: 60) {
                return "executar a ação de acessibilidade \(name)"
            }
            return "executar uma ação de acessibilidade"
        case .setValue:
            return "definir o valor de um campo"
        case .wait:
            return "aguardar"
        }
    }

    private static func keyComboDescription(_ combo: KeyCombo) -> String {
        var parts: [String] = []
        if combo.modifiers.contains(.command) { parts.append("cmd") }
        if combo.modifiers.contains(.option) { parts.append("option") }
        if combo.modifiers.contains(.control) { parts.append("control") }
        if combo.modifiers.contains(.shift) { parts.append("shift") }
        if combo.modifiers.contains(.function) { parts.append("fn") }
        parts.append(combo.key)
        return parts.joined(separator: "+")
    }
}
