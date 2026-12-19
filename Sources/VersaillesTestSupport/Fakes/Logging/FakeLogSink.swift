import Foundation
import VersaillesCore

/// One log entry recorded by `FakeLogSink`.
public struct LogRecord: Hashable, Sendable {
    public var level: LogLevel
    public var category: String
    public var message: String

    public init(level: LogLevel, category: String, message: String) {
        self.level = level
        self.category = category
        self.message = message
    }
}

/// A log sink fake that records entries without writing to any output stream.
public final class FakeLogSink: LogSink, @unchecked Sendable {
    private let recordsState = LockedState<[LogRecord]>([])

    public init() {}

    /// Returns log entries received so far.
    public func records() -> [LogRecord] {
        recordsState.withValue { $0 }
    }

    public func log(_ level: LogLevel, category: String, _ message: String) {
        recordsState.withValue { $0.append(LogRecord(level: level, category: category, message: message)) }
    }
}
