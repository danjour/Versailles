import Foundation
import VersaillesCore

/// A stable provider identifier such as `jev` or `gemini-decision`.
public struct ProviderID: RawRepresentable, Hashable, Codable, Sendable, CustomStringConvertible {
    public var rawValue: String

    public init(rawValue: String) {
        self.rawValue = rawValue
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        self.rawValue = try container.decode(String.self)
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }

    public var description: String { rawValue }
}

/// The broad function a provider performs.
public enum ProviderKind: String, CaseIterable, Hashable, Codable, Sendable {
    case decision
    case generator
    case speechToText
    case textToSpeech
}

/// A model or service capability that can be required during routing.
public enum Capability: String, CaseIterable, Hashable, Codable, Sendable {
    case decisionNoul
    case decisionChoice
    case decisionScore
    case decisionBox
    case textInput
    case imageInput
    case audioInput
    case videoInput
    case pdfInput
    case textGeneration
    case streamingOutput
    case speechToText
    case streamingSpeechToText
    case textToSpeech
    case realtimeVoice
}

/// Common identification and capability metadata shared by every provider.
public protocol Provider: Sendable {
    /// The stable provider identifier.
    var id: ProviderID { get }
    /// The broad function performed by the provider.
    var kind: ProviderKind { get }
    /// A human-readable provider name.
    var displayName: String { get }
    /// The capabilities advertised by this provider.
    var capabilities: Set<Capability> { get }
}
