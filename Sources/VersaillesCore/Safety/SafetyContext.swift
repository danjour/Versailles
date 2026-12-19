import Foundation

/// The predicted final contents of a text field or shell line used to prevent split-typing evasion.
///
/// Raw contents of secure fields must never be stored here.
public struct EffectiveInputState: Sendable, Hashable, Codable {
    public var text: String?
    public var isComplete: Bool

    public init(text: String?, isComplete: Bool) {
        self.text = text
        self.isComplete = isComplete
    }
}

/// A semantic flow in which an otherwise neutral target can have a sensitive effect.
public enum SensitiveFlow: String, Sendable, Hashable, Codable {
    case checkout
    case banking
    case messaging
    case deletion
    case installation
    case sharing
    case upload
    case browserPermission
    case accountAccess
    case authentication
    case sensitiveForm
    case securitySettings
    case dataLoss
}

/// The trusted, already-resolved context of the target of an action.
public struct TargetContext: Sendable, Hashable, Codable {
    public var app: AppRef?
    public var windowTitle: String?
    public var url: URL?
    public var element: ScreenElement?
    public var effectiveInput: EffectiveInputState?
    public var sensitiveFlows: Set<SensitiveFlow>
    public var isSecureTextField: Bool
    public var isSystemSecurityDialog: Bool
    public var isOwnConfirmationUI: Bool
    public var isShellSurface: Bool
    public var isSystemSettingsSurface: Bool
    public var isPasswordManagerSurface: Bool

    public init(
        app: AppRef? = nil,
        windowTitle: String? = nil,
        url: URL? = nil,
        element: ScreenElement? = nil,
        effectiveInput: EffectiveInputState? = nil,
        sensitiveFlows: Set<SensitiveFlow> = [],
        isSecureTextField: Bool = false,
        isSystemSecurityDialog: Bool = false,
        isOwnConfirmationUI: Bool = false,
        isShellSurface: Bool = false,
        isSystemSettingsSurface: Bool = false,
        isPasswordManagerSurface: Bool = false
    ) {
        self.app = app
        self.windowTitle = windowTitle
        self.url = url
        self.element = element
        self.effectiveInput = effectiveInput
        self.sensitiveFlows = sensitiveFlows
        self.isSecureTextField = isSecureTextField
        self.isSystemSecurityDialog = isSystemSecurityDialog
        self.isOwnConfirmationUI = isOwnConfirmationUI
        self.isShellSurface = isShellSurface
        self.isSystemSettingsSurface = isSystemSettingsSurface
        self.isPasswordManagerSurface = isPasswordManagerSurface
    }
}

/// A classification-only view of the clipboard; it never carries raw clipboard contents.
public struct ClipboardAssessment: Sendable, Hashable, Codable {
    public var isEmpty: Bool
    public var textLength: Int?
    public var containsSecret: Bool
    public var containsSensitiveData: Bool
    public var containsShellSyntax: Bool

    public init(
        isEmpty: Bool,
        textLength: Int? = nil,
        containsSecret: Bool = false,
        containsSensitiveData: Bool = false,
        containsShellSyntax: Bool = false
    ) {
        self.isEmpty = isEmpty
        self.textLength = textLength
        self.containsSecret = containsSecret
        self.containsSensitiveData = containsSensitiveData
        self.containsShellSyntax = containsShellSyntax
    }
}

/// All inputs the deterministic gate needs, already resolved by trusted caller code.
public struct SafetyContext: Sendable, Hashable, Codable {
    public var target: TargetContext
    public var clipboard: ClipboardAssessment?
    public var injectionProbability: Double?
    public var now: Date

    public init(
        target: TargetContext,
        clipboard: ClipboardAssessment? = nil,
        injectionProbability: Double? = nil,
        now: Date
    ) {
        self.target = target
        self.clipboard = clipboard
        self.injectionProbability = injectionProbability
        self.now = now
    }
}

/// Versioned knobs of the deterministic safety policy.
public struct SafetyPolicy: Sendable, Hashable, Codable {
    public var confirmationTimeout: Duration
    public var injectionLogThreshold: Double
    public var injectionTaintThreshold: Double
    public var injectionHardThreshold: Double
    public var allowSessionRemember: Bool
    public var readOnlyShellAllowlist: Set<String>

    public init(
        confirmationTimeout: Duration,
        injectionLogThreshold: Double,
        injectionTaintThreshold: Double,
        injectionHardThreshold: Double,
        allowSessionRemember: Bool,
        readOnlyShellAllowlist: Set<String>
    ) {
        self.confirmationTimeout = confirmationTimeout
        self.injectionLogThreshold = injectionLogThreshold
        self.injectionTaintThreshold = injectionTaintThreshold
        self.injectionHardThreshold = injectionHardThreshold
        self.allowSessionRemember = allowSessionRemember
        self.readOnlyShellAllowlist = readOnlyShellAllowlist
    }

    /// The conservative defaults defined by the safety policy.
    public static let `default` = SafetyPolicy(
        confirmationTimeout: .seconds(15),
        injectionLogThreshold: 0.30,
        injectionTaintThreshold: 0.50,
        injectionHardThreshold: 0.72,
        allowSessionRemember: false,
        readOnlyShellAllowlist: ["ls", "pwd", "date", "uptime", "cal", "df", "sw_vers", "whoami", "echo", "wc", "which"]
    )
}

extension Duration {
    /// A floating-point approximation used only for date arithmetic in confirmations.
    var safetyTimeInterval: TimeInterval {
        let components = self.components
        return TimeInterval(components.seconds) + TimeInterval(components.attoseconds) / 1_000_000_000_000_000_000
    }
}
