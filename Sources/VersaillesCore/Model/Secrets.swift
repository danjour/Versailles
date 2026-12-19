import Foundation

/// An opaque secret value whose textual representations are always redacted.
public struct Secret: Sendable, Hashable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    private let value: String

    public init(_ value: String) {
        self.value = value
    }

    /// Reveals the secret for the narrow scope that needs to authenticate.
    public func reveal() -> String { value }

    public var description: String { "<redacted>" }
    public var debugDescription: String { "<redacted>" }

    /// A childless mirror so reflection and dump cannot expose the stored value.
    public var customMirror: Mirror {
        Mirror(self, children: [:])
    }

    public static func == (lhs: Secret, rhs: Secret) -> Bool {
        lhs.value == rhs.value
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(value)
    }
}

/// A stable reference to a secret in a secret store.
public struct SecretRef: Hashable, Codable, Sendable, RawRepresentable {
    public var name: String

    public init(name: String) {
        self.name = name
    }

    public init(rawValue: String) {
        self.name = rawValue
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        self.name = try container.decode(String.self)
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(name)
    }

    public var rawValue: String { name }
}
