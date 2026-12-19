import Foundation

/// A multi-subscriber event bus; a slow subscriber drops its oldest buffered events instead of blocking others.
public actor EventBus {
    private var subscribers: [UUID: AsyncStream<AgentEvent>.Continuation] = [:]
    private let bufferSize: Int

    public init(bufferSize: Int = 128) {
        self.bufferSize = max(1, bufferSize)
    }

    /// Publishes an event to every current subscriber.
    public func publish(_ event: AgentEvent) {
        for continuation in subscribers.values {
            continuation.yield(event)
        }
    }

    /// Subscribes to events with a bounded buffer that discards the oldest events first.
    public func subscribe() -> AsyncStream<AgentEvent> {
        let id = UUID()
        let (stream, continuation) = AsyncStream.makeStream(of: AgentEvent.self, bufferingPolicy: .bufferingNewest(bufferSize))
        continuation.onTermination = { [weak self] _ in
            Task { await self?.removeSubscription(id) }
        }
        subscribers[id] = continuation
        return stream
    }

    private func removeSubscription(_ id: UUID) {
        subscribers.removeValue(forKey: id)
    }
}
