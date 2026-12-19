import Foundation
import os
import VersaillesPlatform

/// Thread-safe broadcast hub backing `InputDriver.userActivity` streams.
///
/// Tracks active subscriber count so callers can lazily start and stop an underlying `CGEventTap`.
final class UserActivityHub: @unchecked Sendable {
    private let state = OSAllocatedUnfairLock(initialState: State())
    private let onFirstSubscriber: @Sendable () -> Void
    private let onLastSubscriberRemoved: @Sendable () -> Void

    private struct State {
        var continuations: [UUID: AsyncStream<UserInputEvent>.Continuation] = [:]
    }

    init(
        onFirstSubscriber: @escaping @Sendable () -> Void = {},
        onLastSubscriberRemoved: @escaping @Sendable () -> Void = {}
    ) {
        self.onFirstSubscriber = onFirstSubscriber
        self.onLastSubscriberRemoved = onLastSubscriberRemoved
    }

    var subscriberCount: Int {
        state.withLock { $0.continuations.count }
    }

    func makeStream(bufferSize: Int = 64) -> AsyncStream<UserInputEvent> {
        let id = UUID()
        let (stream, continuation) = AsyncStream.makeStream(
            of: UserInputEvent.self,
            bufferingPolicy: .bufferingNewest(max(1, bufferSize))
        )

        let becameActive = state.withLock { current -> Bool in
            let wasEmpty = current.continuations.isEmpty
            current.continuations[id] = continuation
            return wasEmpty
        }

        continuation.onTermination = { [weak self] _ in
            guard let self else { return }
            self.removeSubscriber(id)
        }

        if becameActive {
            onFirstSubscriber()
        }
        return stream
    }

    func yield(_ event: UserInputEvent) {
        let targets = state.withLock { Array($0.continuations.values) }
        for continuation in targets {
            continuation.yield(event)
        }
    }

    func finishAll() {
        let (targets, shouldStop) = state.withLock { current -> ([AsyncStream<UserInputEvent>.Continuation], Bool) in
            let all = Array(current.continuations.values)
            let hadAny = !current.continuations.isEmpty
            current.continuations.removeAll()
            return (all, hadAny)
        }
        for continuation in targets {
            continuation.finish()
        }
        if shouldStop {
            onLastSubscriberRemoved()
        }
    }

    private func removeSubscriber(_ id: UUID) {
        let becameEmpty = state.withLock { current -> Bool in
            guard current.continuations.removeValue(forKey: id) != nil else { return false }
            return current.continuations.isEmpty
        }
        if becameEmpty {
            onLastSubscriberRemoved()
        }
    }
}
