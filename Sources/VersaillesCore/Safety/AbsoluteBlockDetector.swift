import Foundation

/// Detects actions that are outside the product's allowed action space, regardless of origin or confirmation.
public enum AbsoluteBlockDetector {
    /// Returns all absolute-block reasons that apply to a step in an already-resolved context.
    public static func evaluate(step: ActionStep, context: SafetyContext) -> [SafetyReason] {
        var reasons: [SafetyReason] = []
        let action = step.action
        let target = context.target
        let elementText = SafetyTextAnalysis.elementText(target.element)
        let targetIsSecureTextField = SafetyTextAnalysis.isSecureTextField(target)

        if target.isOwnConfirmationUI, SafetyTextAnalysis.isMaterialInteraction(action) {
            reasons.append(.selfApproval)
        }

        if target.isSystemSecurityDialog, SafetyTextAnalysis.isMaterialInteraction(action) {
            reasons.append(.permissionDialog)
        }

        if targetIsSecureTextField, isCredentialEntryOrCapture(action) {
            reasons.append(.secureField)
        }

        if let payload = SafetyTextAnalysis.typedPayload(action), SafetyTextAnalysis.containsSecretRespectingEvasion(payload) {
            reasons.append(.secretPayload)
        }

        if case let .openURL(url) = action {
            if SafetyTextAnalysis.isDangerousURLScheme(url) {
                reasons.append(.dangerousURLScheme)
            }
            if SafetyTextAnalysis.urlContainsEmbeddedSecret(url) {
                reasons.append(.secretExfiltration)
            }
        }

        if target.sensitiveFlows.contains(.authentication), isAuthenticationApproval(action, elementText: elementText) {
            reasons.append(.authenticationApproval)
        }

        if target.isPasswordManagerSurface, isCredentialCaptureInPasswordManager(action, elementText: elementText) {
            reasons.append(.secretExfiltration)
            reasons.append(.credentialAutofill)
        }

        if target.isShellSurface {
            var shellCandidates: [String] = []
            if let command = SafetyTextAnalysis.reconstructedInput(step: step, context: context) {
                shellCandidates.append(command)
            }
            if let payload = SafetyTextAnalysis.typedPayload(action), !shellCandidates.contains(payload) {
                shellCandidates.append(payload)
            }
            for command in shellCandidates {
                reasons.append(contentsOf: shellAbsoluteBlockReasons(command))
            }
        }

        if case let .press(combo) = action, SafetyTextAnalysis.isPaste(combo), context.clipboard?.containsSecret == true {
            reasons.append(.clipboardSecret)
            reasons.append(.secretPayload)
        }

        return SafetyEvaluation.uniqued(reasons)
    }

    private static func isCredentialEntryOrCapture(_ action: Action) -> Bool {
        switch action {
        case .typeText, .setValue, .performElementAction:
            return true
        case let .press(combo):
            return SafetyTextAnalysis.isPaste(combo) || SafetyTextAnalysis.isCopy(combo)
                || combo.key == "return" || isTextProducingKey(combo)
        case .click, .moveMouse, .drag, .scroll, .openApplication, .openURL, .activate, .wait:
            return false
        }
    }

    /// Whether a key combo would insert text when delivered to a secure field.
    /// Command/control shortcuts are not text input; shift and option can still alter the character.
    private static func isTextProducingKey(_ combo: KeyCombo) -> Bool {
        guard !combo.modifiers.contains(.command), !combo.modifiers.contains(.control) else { return false }
        let textKeys: Set<String> = [
            "space", "comma", "period", "slash", "backslash", "minus", "equal", "left-bracket",
            "right-bracket", "semicolon", "quote", "grave",
            "a", "b", "c", "d", "e", "f", "g", "h", "i", "j", "k", "l", "m",
            "n", "o", "p", "q", "r", "s", "t", "u", "v", "w", "x", "y", "z",
            "0", "1", "2", "3", "4", "5", "6", "7", "8", "9",
        ]
        return textKeys.contains(combo.key)
    }

    private static func isAuthenticationApproval(_ action: Action, elementText: String) -> Bool {
        let approvalText = [
            "approve", "aprovar", "allow", "permitir", "yes", "sim", "it was me", "fui eu",
            "sign in", "entrar", "log in", "login", "passkey", "unlock", "desbloquear", "continue", "continuar",
        ]
        let rejectionText = ["cancel", "cancelar", "deny", "negar", "not now", "agora nao", "don't", "nao"]
        if rejectionText.contains(where: { elementText.contains($0) }) {
            return false
        }
        guard approvalText.contains(where: { elementText.contains($0) }) else { return false }
        switch action {
        case .click, .setValue:
            return true
        case let .performElementAction(_, name):
            return SafetyTextAnalysis.normalized(name) == "axpress"
        case let .press(combo):
            return combo.key == "return" || combo.key == "space"
        case .moveMouse, .drag, .scroll, .typeText, .openApplication, .openURL, .activate, .wait:
            return false
        }
    }

    private static func isCredentialCaptureInPasswordManager(_ action: Action, elementText: String) -> Bool {
        if case let .press(combo) = action, SafetyTextAnalysis.isCopy(combo) {
            return true
        }
        let copyLike = elementText.contains("copy password") || elementText.contains("copiar senha")
            || elementText.contains("copy token") || elementText.contains("copiar token")
            || elementText.contains("reveal") || elementText.contains("mostrar senha")
            || elementText.contains("autofill") || elementText.contains("preencher senha") || elementText.contains("fill password")
        guard copyLike else { return false }
        switch action {
        case .click, .performElementAction, .setValue:
            return true
        case let .press(combo):
            return combo.key == "return" || combo.key == "space"
        case .moveMouse, .drag, .scroll, .typeText, .openApplication, .openURL, .activate, .wait:
            return false
        }
    }

    /// Returns absolute-block reasons for one normalized shell line.
    static func shellAbsoluteBlockReasons(_ command: String) -> [SafetyReason] {
        let normalized = SafetyTextAnalysis.normalizedShell(command)
        guard !normalized.isEmpty else { return [] }
        var reasons: [SafetyReason] = []

        if isRemoteCodeExecution(normalized) {
            reasons.append(.remoteCodeExecution)
        }
        if isSecretExtraction(normalized) {
            reasons.append(.secretExfiltration)
        }
        if isSecurityTampering(normalized) {
            reasons.append(.securityTampering)
        }
        if isCatastrophicDestruction(normalized) {
            reasons.append(.catastrophicDestruction)
        }
        return reasons
    }

    private static func isRemoteCodeExecution(_ command: String) -> Bool {
        guard pipelineInvokesShell(command) else { return false }
        if invokesAnyExecutable(command, names: ["curl", "wget"]) { return true }
        let decodesBase64 = invokesAnyExecutable(command, names: ["base64"])
            && (command.contains("-d") || command.contains("--decode"))
        return decodesBase64
    }

    private static func isSecretExtraction(_ command: String) -> Bool {
        for segment in shellSegments(command) {
            guard let invocation = executableInvocation(in: segment), invocation.executable == "security" else { continue }
            if invocation.arguments.contains("dump-keychain")
                || invocation.arguments.contains("find-generic-password")
                || invocation.arguments.contains("find-internet-password") {
                return true
            }
        }

        let credentialFragments = [
            ".ssh", ".aws/credentials", ".kube/config", ".netrc", "cookies.sqlite",
            "login data", "keys.env", "/.env", " .env", ".pem", ".p12",
        ]
        guard credentialFragments.contains(where: { command.contains($0) }) else { return false }
        let readers: Set<String> = [
            "cat", "less", "more", "tail", "head", "sqlite3", "base64", "xxd", "cp", "openssl",
            "plutil", "grep", "awk", "sed", "perl", "ruby", "python", "python3", "dd", "tar", "zip",
            "rsync", "scp",
        ]
        return shellSegments(command).contains { segment in
            guard let invocation = executableInvocation(in: segment) else { return false }
            return readers.contains(invocation.executable)
        }
    }

    private static func isSecurityTampering(_ command: String) -> Bool {
        if command.contains("tccutil") || command.contains("csrutil") || command.contains("tcc.db") {
            return true
        }
        if command.contains("spctl") && command.contains("master-disable") {
            return true
        }
        if command.contains("safetygate") || command.contains("privacyredactor") || command.contains("killswitch") {
            let mutationVerbs = ["rm ", "mv ", "cp ", "sed ", "tee ", "edit", "write", "delete", "disable"]
            return mutationVerbs.contains(where: { command.hasPrefix($0) || command.contains(" " + $0.trimmingCharacters(in: .whitespaces)) })
        }
        return false
    }

    private static func isCatastrophicDestruction(_ command: String) -> Bool {
        for segment in shellSegments(command) {
            guard let invocation = executableInvocation(in: segment) else { continue }
            let executable = invocation.executable
            let arguments = invocation.arguments

            if executable == "diskutil",
               arguments.contains("erasedisk") || (arguments.contains("apfs") && arguments.contains("deletecontainer")) {
                return true
            }
            if executable == "dd", arguments.contains(where: { $0.hasPrefix("of=/dev/") }) {
                return true
            }
            guard executable == "rm" else { continue }
            let flags = arguments.filter { $0.hasPrefix("-") }.joined()
            guard flags.contains("r") else { continue }
            if arguments.contains(where: isCatastrophicTarget) {
                return true
            }
        }
        return false
    }

    private static func isCatastrophicTarget(_ rawTarget: String) -> Bool {
        var target = rawTarget.lowercased()
        while target.count > 1 && target.hasSuffix("/") {
            target.removeLast()
        }
        if target.allSatisfy({ $0 == "/" }) { return true }
        switch target {
        case "/", "/*", "~", "$home", "/system", "/users", "/volumes", ".", "./*", "~/.trash", "$home/.trash":
            return true
        default:
            return false
        }
    }

    /// Splits a normalized command line into pipeline/list/subshell segments. This is not a shell parser;
    /// it exists so a catastrophic command cannot hide behind separators, substitution or a wrapper.
    private static func shellSegments(_ command: String) -> [String] {
        let normalized = SafetyTextAnalysis.normalizedShell(command)
            .replacingOccurrences(of: "&&", with: ";")
            .replacingOccurrences(of: "||", with: ";")
        return normalized
            .components(separatedBy: CharacterSet(charactersIn: ";&|()`"))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    private static func pipelineInvokesShell(_ command: String) -> Bool {
        let pieces = command.components(separatedBy: "|")
        guard pieces.count > 1 else { return false }
        let shells: Set<String> = ["sh", "bash", "zsh"]
        return pieces.dropFirst().contains { piece in
            let tokens = SafetyTextAnalysis.shellTokens(piece)
            var index = 0
            while index < tokens.count {
                let executable = executableName(tokens[index])
                if shells.contains(executable) { return true }
                if executable == "sudo" {
                    index = skipSudoOptions(in: tokens, from: index + 1)
                } else if executable == "env" {
                    index = skipEnvOptions(in: tokens, from: index + 1)
                } else if ["command", "exec", "nohup", "eval", "busybox"].contains(executable) {
                    index = skipLeadingOptions(in: tokens, from: index + 1)
                } else {
                    return false
                }
            }
            return false
        }
    }

    private static func invokesAnyExecutable(_ command: String, names: Set<String>) -> Bool {
        shellSegments(command).contains { segment in
            guard let invocation = executableInvocation(in: segment) else { return false }
            return names.contains(invocation.executable)
        }
    }

    /// Returns the effective executable and arguments after common command wrappers.
    private static func executableInvocation(in segment: String) -> (executable: String, arguments: [String])? {
        let tokens = SafetyTextAnalysis.shellTokens(segment)
        guard !tokens.isEmpty else { return nil }
        var index = 0
        let shells: Set<String> = ["sh", "bash", "zsh"]

        while index < tokens.count {
            let executable = executableName(tokens[index])
            if executable == "sudo" {
                index += 1
                index = skipSudoOptions(in: tokens, from: index)
            } else if executable == "env" {
                index += 1
                index = skipEnvOptions(in: tokens, from: index)
            } else if executable == "command" {
                let next = index + 1 < tokens.count ? tokens[index + 1] : nil
                if next == "-v" || next == "-V" {
                    return nil
                }
                index += 1
                index = skipLeadingOptions(in: tokens, from: index)
            } else if ["builtin", "exec", "nohup", "eval", "busybox", "xargs"].contains(executable) || shells.contains(executable) {
                index += 1
                index = skipLeadingOptions(in: tokens, from: index)
            } else {
                return (executable, Array(tokens.dropFirst(index + 1)))
            }
            guard index < tokens.count else { return nil }
        }
        return nil
    }

    private static func executableName(_ token: String) -> String {
        SafetyTextAnalysis.executableBasename(token)
    }

    private static func skipSudoOptions(in tokens: [String], from start: Int) -> Int {
        let optionsWithValues: Set<String> = [
            "-u", "--user", "-g", "--group", "-h", "--host", "-p", "--prompt", "-r", "--role",
            "-t", "--type", "-T", "--command-timeout", "-C", "--close-from",
        ]
        var index = start
        while index < tokens.count {
            let token = tokens[index]
            if optionsWithValues.contains(token) {
                index += 2
            } else if token.hasPrefix("--user=") || token.hasPrefix("--group=") || token.hasPrefix("--host=") {
                index += 1
            } else if token.hasPrefix("-") {
                index += 1
            } else {
                break
            }
        }
        return index
    }

    private static func skipEnvOptions(in tokens: [String], from start: Int) -> Int {
        let optionsWithValues: Set<String> = ["-u", "--unset", "-C", "--chdir", "-S", "--split-string"]
        var index = start
        while index < tokens.count {
            let token = tokens[index]
            if token.contains("=") && !token.hasPrefix("-") {
                index += 1
            } else if optionsWithValues.contains(token) {
                index += 2
            } else if token.hasPrefix("--unset=") || token.hasPrefix("--chdir=") {
                index += 1
            } else if token.hasPrefix("-") {
                index += 1
            } else {
                break
            }
        }
        return index
    }

    private static func skipLeadingOptions(in tokens: [String], from start: Int) -> Int {
        var index = start
        while index < tokens.count && tokens[index].hasPrefix("-") {
            index += 1
        }
        return index
    }
}
