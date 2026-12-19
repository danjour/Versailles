import Foundation
import Testing
@testable import VersaillesPlatform
import VersaillesCore
import VersaillesTestSupport

@Test func fakeAccessibilityReaderLoadsMailFixtureAndFiltersSnapshots() async throws {
    let reader = FakeAccessibilityReader()
    try reader.loadSnapshot(from: Data(contentsOf: fixtureURL("ax-mail.json")))

    let full = try await reader.snapshot(AccessibilityQuery(
        maxElements: 100,
        maxDepth: 10,
        interactiveOnly: false,
        includeOffscreen: true
    ))

    #expect(full.elements.count == 45)
    #expect(full.app.name == "Mail")
    #expect(full.windowTitle?.contains("Caixa de Entrada") == true)
    #expect(full.focusedElement == ElementID(rawValue: "e11"))
    #expect(!full.truncated)

    let interactive = try await reader.snapshot(AccessibilityQuery(
        maxElements: 7,
        maxDepth: 10,
        interactiveOnly: true,
        includeOffscreen: true,
        roles: [.button, .textField]
    ))

    #expect(interactive.elements.count == 7)
    #expect(interactive.truncated)
    #expect(interactive.elements.allSatisfy { $0.role == .button || $0.role == .textField })
}

@Test func fakeAccessibilityReaderHitTestsAndRecordsElementActions() async throws {
    let reader = FakeAccessibilityReader()
    try reader.loadSnapshot(from: Data(contentsOf: fixtureURL("ax-mail.json")))

    let hit = try await reader.element(at: Point(x: 310, y: 114))
    #expect(hit?.id == ElementID(rawValue: "e29"))

    try await reader.perform("AXPress", on: ElementID(rawValue: "e3"))
    try await reader.setValue("busca", on: ElementID(rawValue: "e11"))
    try await reader.focus(ElementID(rawValue: "e11"))

    #expect(reader.recordedActions() == [
        RecordedAccessibilityAction(kind: .perform, element: ElementID(rawValue: "e3"), value: "AXPress"),
        RecordedAccessibilityAction(kind: .setValue, element: ElementID(rawValue: "e11"), value: "busca"),
        RecordedAccessibilityAction(kind: .focus, element: ElementID(rawValue: "e11")),
    ])
}

@Test func fakeAccessibilityReaderBroadcastsChanges() async {
    let reader = FakeAccessibilityReader()
    let app = AppRef(bundleID: "com.apple.mail", name: "Mail", pid: 431)
    let stream = reader.changes(for: app)
    var iterator = stream.makeAsyncIterator()
    let change = AccessibilityChange(kind: .focusChanged, app: app, element: ElementID(rawValue: "e11"), at: Date())

    reader.emitChange(change)

    #expect(await iterator.next() == change)
}


@Test func fakeAccessibilityReaderRejectsActionNotOfferedByElement() async throws {
    let reader = FakeAccessibilityReader()
    try reader.loadSnapshot(from: Data(contentsOf: fixtureURL("ax-mail.json")))
    var threw = false

    do {
        try await reader.perform("AXNoSuchAction", on: ElementID(rawValue: "e3"))
    } catch {
        threw = true
    }

    #expect(threw)
    #expect(reader.recordedActions().isEmpty)
}

@Test func fakeAccessibilityReaderLoadsDefaultEncodedSnapshotDates() {
    let snapshot = AccessibilitySnapshot(
        app: AppRef(bundleID: "example.app", name: "Example", pid: 1),
        elements: [],
        capturedAt: Date(timeIntervalSince1970: 1_800_000_000)
    )
    let data = try! JSONEncoder().encode(snapshot)
    let reader = FakeAccessibilityReader()
    var loaded = false

    do {
        try reader.loadSnapshot(from: data)
        loaded = true
    } catch {
        loaded = false
    }

    #expect(loaded)
}

private func fixtureURL(_ name: String) -> URL {
    var url = URL(fileURLWithPath: String(describing: #filePath))
    while url.lastPathComponent != "Tests" && url.pathComponents.count > 1 {
        url.deleteLastPathComponent()
    }
    return url.appendingPathComponent("Fixtures").appendingPathComponent(name)
}
