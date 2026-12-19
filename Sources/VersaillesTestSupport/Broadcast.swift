import Foundation

/// A small locked state box used by fakes to remain portable without platform-specific synchronization APIs.
final class LockedState<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Value

    init(_ value: Value) {
        self.stored = value
    }

    func withValue<T>(_ body: (inout Value) throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        return try body(&stored)
    }
}

/// Broadcasts non-throwing stream elements to any number of fake consumers.
final class Broadcast<Element: Sendable>: @unchecked Sendable {
    private let subscribers = LockedState<[UUID: AsyncStream<Element>.Continuation]>([:])

    func makeStream() -> AsyncStream<Element> {
        let id = UUID()
        return AsyncStream(Element.self) { continuation in
            subscribers.withValue { $0[id] = continuation }
            continuation.onTermination = { _ in
                _ = self.subscribers.withValue { $0.removeValue(forKey: id) }
            }
        }
    }

    func yield(_ element: Element) {
        let continuations = subscribers.withValue { Array($0.values) }
        for continuation in continuations {
            continuation.yield(element)
        }
    }

    func finish() {
        let continuations = subscribers.withValue { value -> [AsyncStream<Element>.Continuation] in
            let all = Array(value.values)
            value.removeAll()
            return all
        }
        for continuation in continuations {
            continuation.finish()
        }
    }
}

/// Broadcasts throwing stream elements to any number of fake consumers.
final class ThrowingBroadcast<Element: Sendable>: @unchecked Sendable {
    private let subscribers = LockedState<[UUID: AsyncThrowingStream<Element, Error>.Continuation]>([:])

    func makeStream() -> AsyncThrowingStream<Element, Error> {
        let id = UUID()
        return AsyncThrowingStream(Element.self) { continuation in
            subscribers.withValue { $0[id] = continuation }
            continuation.onTermination = { _ in
                _ = self.subscribers.withValue { $0.removeValue(forKey: id) }
            }
        }
    }

    func yield(_ element: Element) {
        let continuations = subscribers.withValue { Array($0.values) }
        for continuation in continuations {
            continuation.yield(element)
        }
    }

    func finish(throwing error: (any Error)? = nil) {
        let continuations = subscribers.withValue { value -> [AsyncThrowingStream<Element, Error>.Continuation] in
            let all = Array(value.values)
            value.removeAll()
            return all
        }
        for continuation in continuations {
            if let error {
                continuation.finish(throwing: error)
            } else {
                continuation.finish()
            }
        }
    }
}
