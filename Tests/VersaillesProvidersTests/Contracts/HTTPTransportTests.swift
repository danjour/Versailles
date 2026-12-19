import Foundation
import Testing
@testable import VersaillesProviders
import VersaillesCore
import VersaillesTestSupport

@Test func mockHTTPTransportMatchesURLAndBodyAndRecordsRequests() async throws {
    let url = URL(string: "https://example.com/decision")!
    let body = Data("{\"question\":true}".utf8)
    let transport = MockHTTPTransport(routes: [
        MockHTTPRoute(
            url: url,
            bodyMatcher: .exact(body),
            response: HTTPResponse(statusCode: 200, headers: ["content-type": "application/json"], body: Data("{\"ok\":true}".utf8))
        ),
    ])
    let request = HTTPRequest(url: url, method: "post", headers: ["authorization": "Bearer redacted"], body: body)

    let response = try await transport.send(request)

    #expect(response.statusCode == 200)
    #expect(String(data: response.body, encoding: .utf8) == "{\"ok\":true}")
    #expect(transport.recordedRequests() == [request])
    #expect(transport.recordedRequests().first?.method == "POST")
}

@Test func mockHTTPTransportStreamsScriptedChunks() async throws {
    let url = URL(string: "https://example.com/stream")!
    let transport = MockHTTPTransport(routes: [
        MockHTTPRoute(
            url: url,
            response: HTTPResponse(statusCode: 200),
            streamChunks: [Data("data: one\n".utf8), Data("data: two\n".utf8)]
        ),
    ])

    var chunks: [String] = []
    for try await chunk in transport.stream(HTTPRequest(url: url)) {
        chunks.append(String(data: chunk, encoding: .utf8) ?? "")
    }

    #expect(chunks == ["data: one\n", "data: two\n"])
    #expect(transport.recordedRequests().count == 1)
}

@Test func mockHTTPTransportThrowsWhenNoRouteMatches() async {
    let transport = MockHTTPTransport()
    do {
        _ = try await transport.send(HTTPRequest(url: URL(string: "https://example.com")!))
        Issue.record("Expected no matching route to throw")
    } catch {
        #expect(error is VersaillesError)
    }
}

@Test func httpRequestAndResponseDescriptionsAndDumpsRedactSensitiveMaterial() {
    let secretHeader = "headersecretvalue123"
    let secretCookie = "cookiesecretvalue123"
    let secretBody = "bodysecretvalue123"
    let request = HTTPRequest(
        url: URL(string: "https://user:passwordsecret123@example.com/path?api_key=querysecret123")!,
        method: "POST",
        headers: [
            "Authorization": "Bearer \(secretHeader)",
            "X-API-Key": secretHeader,
            "Cookie": secretCookie,
        ],
        body: Data(secretBody.utf8)
    )
    let response = HTTPResponse(
        statusCode: 401,
        headers: ["X-API-Key": secretHeader],
        body: Data(secretBody.utf8)
    )

    var requestDump = ""
    var responseDump = ""
    dump(request, to: &requestDump)
    dump(response, to: &responseDump)
    let surfaces = [
        String(describing: request),
        String(reflecting: request),
        requestDump,
        String(describing: response),
        String(reflecting: response),
        responseDump,
    ]

    for surface in surfaces {
        for leaked in [secretHeader, secretCookie, secretBody, "passwordsecret123", "querysecret123"] {
            #expect(!surface.contains(leaked), "Leaked \(leaked) in \(surface)")
        }
    }
}


@Test func httpRequestAndResponseRoundTripThroughCodable() throws {
    let request = HTTPRequest(
        url: URL(string: "https://example.com/api?q=versailles")!,
        method: "post",
        headers: ["Content-Type": "application/json"],
        body: Data(#"{"hello":"world"}"#.utf8),
        timeout: .milliseconds(250)
    )
    let response = HTTPResponse(
        statusCode: 201,
        headers: ["Content-Type": "application/json"],
        body: Data(#"{"ok":true}"#.utf8)
    )

    let encoder = JSONEncoder()
    let decoder = JSONDecoder()
    #expect(try decoder.decode(HTTPRequest.self, from: encoder.encode(request)) == request)
    #expect(try decoder.decode(HTTPResponse.self, from: encoder.encode(response)) == response)
}

@Test func urlSessionTransportSendReturnsLoopbackResponse() async throws {
    let server = try LocalHTTPServer()
    defer { server.stop() }
    let transport = URLSessionTransport()

    let response = try await transport.send(HTTPRequest(url: server.url("/ok")))

    #expect(response.statusCode == 200)
    #expect(String(data: response.body, encoding: .utf8) == "ok")
}

@Test func urlSessionTransportStreamsLoopbackChunks() async throws {
    let server = try LocalHTTPServer()
    defer { server.stop() }
    let transport = URLSessionTransport()

    var received = Data()
    for try await chunk in transport.stream(HTTPRequest(url: server.url("/stream"))) {
        received.append(chunk)
    }

    #expect(String(data: received, encoding: .utf8) == "data: one\n\ndata: two\n\n")
}

@Test func urlSessionTransportStreamEndsAsRedactedHTTPErrorForNon2xx() async throws {
    let server = try LocalHTTPServer()
    defer { server.stop() }
    let transport = URLSessionTransport()
    var caught: VersaillesError?

    do {
        for try await _ in transport.stream(HTTPRequest(url: server.url("/teapot"))) {}
    } catch let error as VersaillesError {
        caught = error
    }

    guard case let .http(status, bodyPreview) = caught else {
        Issue.record("Expected redacted HTTP error, got \(String(describing: caught))")
        return
    }
    #expect(status == 418)
    #expect(!bodyPreview.contains("urlsessionsecretvalue123"))
    #expect(bodyPreview.contains("api_key=<redacted>"))
}

@Test func urlSessionTransportStreamCancellationReachesLoopbackConnection() async throws {
    let server = try LocalHTTPServer()
    defer { server.stop() }
    let transport = URLSessionTransport()
    let stream = transport.stream(HTTPRequest(url: server.url("/stream-endless")))
    let consumer = Task {
        do {
            for try await _ in stream {}
        } catch {
            // Cancellation is the expected outcome; the server-side close is asserted below.
        }
    }

    try await Task.sleep(for: .milliseconds(50))
    consumer.cancel()
    _ = await consumer.value

    var observedClose = false
    for _ in 0..<100 {
        if server.observedWriteFailures > 0 {
            observedClose = true
            break
        }
        try await Task.sleep(for: .milliseconds(5))
    }
    #expect(observedClose)
}
