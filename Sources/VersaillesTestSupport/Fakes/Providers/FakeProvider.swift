import Foundation
import VersaillesProviders

/// A minimal provider fake useful for tests of identification metadata and registry descriptors.
public struct FakeProvider: Provider, Hashable, Sendable {
    public var id: ProviderID
    public var kind: ProviderKind
    public var displayName: String
    public var capabilities: Set<Capability>

    public init(
        id: ProviderID = ProviderID(rawValue: "fake-provider"),
        kind: ProviderKind = .decision,
        displayName: String = "Fake Provider",
        capabilities: Set<Capability> = []
    ) {
        self.id = id
        self.kind = kind
        self.displayName = displayName
        self.capabilities = capabilities
    }
}
