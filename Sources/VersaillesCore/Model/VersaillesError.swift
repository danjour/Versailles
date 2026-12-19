import Foundation

/// A portable error type shared by the core, providers and platform adapters.
public enum VersaillesError: Error, Hashable, Codable, Sendable {
    case permissionDenied(Permission)
    case missingCapability(String)
    case providerUnavailable(String)
    case network(String)
    case http(status: Int, bodyPreview: String)
    case decoding(String)
    case timeout
    case cancelled
    case unsupported(String)
    case invalidInput(String)
    case system(operation: String, code: Int32)
    case elementNotFound(ElementID)
}
