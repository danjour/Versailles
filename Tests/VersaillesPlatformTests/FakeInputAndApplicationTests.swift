import Foundation
import Testing
@testable import VersaillesPlatform
import VersaillesCore
import VersaillesTestSupport

@Test func fakeInputDriverRecordsPrimitivesAndBroadcastsOnlySimulatedUserActivity() async throws {
    let input = FakeInputDriver()
    var iterator = input.userActivity.makeAsyncIterator()

    let escapeCombo = try KeyCombo(key: "escape")
    try await input.execute(.click(button: .left, at: Point(x: 10, y: 20), count: 1))
    try await input.execute(.press(escapeCombo))

    #expect(input.recordedPrimitives() == [
        .click(button: .left, at: Point(x: 10, y: 20), count: 1),
        .press(escapeCombo),
    ])

    let event = UserInputEvent.escapePressed(Date(timeIntervalSince1970: 1_800_000_000))
    input.simulateUserActivity(event)
    #expect(await iterator.next() == event)
}

@Test func fakeApplicationControllerOpensActivatesAndRecordsApplications() async throws {
    let controller = FakeApplicationController()
    let safari = try await controller.open(application: "Safari")
    let url = URL(string: "https://example.com")!

    try await controller.open(url: url)
    try await controller.activate(safari)

    #expect(controller.recordedOpenedApplications() == ["Safari"])
    #expect(controller.recordedOpenedURLs() == [url])
    #expect(controller.recordedActivatedApplications() == [safari])
    #expect(try await controller.runningApplications() == [safari])
}
