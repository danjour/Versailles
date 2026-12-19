import Foundation
import Testing
@testable import VersaillesCore
import VersaillesTestSupport

@Test func fakeLogSinkRecordsEntriesWithoutWritingOutput() {
    let sink = FakeLogSink()

    sink.log(.warning, category: "test", "mensagem registrada")

    #expect(sink.records() == [LogRecord(level: .warning, category: "test", message: "mensagem registrada")])
}
