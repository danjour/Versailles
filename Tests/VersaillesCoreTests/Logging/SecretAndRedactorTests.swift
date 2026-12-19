import Foundation
import Testing
@testable import VersaillesCore

@Test func secretNeverAppearsInDescriptionOrDebugDescription() {
    let secret = Secret("sk-test-super-secret")

    #expect(secret.description == "<redacted>")
    #expect(secret.debugDescription == "<redacted>")
    #expect(!secret.description.contains("sk-test"))
    #expect(secret.reveal() == "sk-test-super-secret")
}

@Test func redactorMasksBearerKeyParametersAndKnownTokenShapes() {
    let input = #"authorization: Bearer abcdefghijklmnop key=abcdef123456 token=sk-abcdef1234567890 github=ghp_abcdef123456"#
    let output = Redactor.httpBodyPreview(input)

    #expect(!output.contains("abcdefghijklmnop"))
    #expect(!output.contains("abcdef123456"))
    #expect(!output.contains("sk-abcdef1234567890"))
    #expect(!output.contains("ghp_abcdef123456"))
    #expect(output.contains("Bearer <redacted>"))
    #expect(output.contains("key=<redacted>"))
}


@Test func redactorMasksStructuredSecretsAndKnownCredentialShapes() {
    let input = #"url=https://user:password@example.com Authorization: Basic abcdefghijklmnop jwt=eyJabcdefghij.abcdefghijkl.abcdefghijkl json={"apiKey":"abcdef1234567890"} stripe=sk_live_abcdef123456"#
    let output = Redactor.httpBodyPreview(input)

    #expect(!output.contains("user:password@"))
    #expect(!output.contains("abcdefghijklmnop"))
    #expect(!output.contains("eyJabcdefghij"))
    #expect(!output.contains("abcdef1234567890"))
    #expect(!output.contains("sk_live_abcdef123456"))
    #expect(output.contains("https://<redacted>@example.com"))
    #expect(output.contains("Basic <redacted>"))
    #expect(output.contains(#""apiKey":"<redacted>""#))
}


@Test func redactorMasksHeadersAssignmentsAndAlternateFieldForms() {
    let input = """
    x-api-key: hsecretvalue123
    Authorization: Token toksecretvalue123
    {"password": 12345678}
    password: pwdsecretvalue123
    'apiKey': 'singlesecretvalue123'
    api_key = "spacedsecretvalue123"
    client_secret=clientsecretvalue123
    """

    let output = Redactor.httpBodyPreview(input, limit: 1_000)

    for leaked in [
        "hsecretvalue123",
        "toksecretvalue123",
        "12345678",
        "pwdsecretvalue123",
        "singlesecretvalue123",
        "spacedsecretvalue123",
        "clientsecretvalue123",
    ] {
        #expect(!output.contains(leaked), "Leaked sensitive value: \(leaked)")
    }
    #expect(output.contains("x-api-key: <redacted>"))
    #expect(output.contains("Authorization: Token <redacted>"))
    #expect(output.contains("client_secret=<redacted>"))
}

@Test func secretDoesNotExposeItsValueThroughMirrorOrDump() {
    let secret = Secret("mirror-secret-value-123")
    let mirror = Mirror(reflecting: secret)
    var dumpOutput = ""
    dump(secret, to: &dumpOutput)

    #expect(mirror.children.isEmpty)
    #expect(!mirror.children.contains { String(describing: $0.value).contains("mirror-secret-value-123") })
    #expect(!dumpOutput.contains("mirror-secret-value-123"))
}

@Test func redactorMasksSchemeNamesUsedAsAssignmentOrHeaderFields() {
    let input = """
    token=compacttokensecret123
    token = spacedtokensecret123
    token = "quotedtokensecret123"
    token: colontokensecret123
    Token = schemecasetokensecret123
    Bearer=compactbearersecret123
    Bearer = spacedbearersecret123
    Bearer = "quotedbearersecret123"
    Bearer: colonbearersecret123
    Basic = spacedbasicsecret123
    Basic: colonbasicsecret123
    passwd: passwdsecret123
    pwd = pwdsecret123
    auth: authsecret123
    x-auth: xauthsecret123
    auth = authassignmentsecret123
    """

    let output = Redactor.httpBodyPreview(input, limit: 2_000)

    for leaked in [
        "compacttokensecret123",
        "spacedtokensecret123",
        "quotedtokensecret123",
        "colontokensecret123",
        "schemecasetokensecret123",
        "compactbearersecret123",
        "spacedbearersecret123",
        "quotedbearersecret123",
        "colonbearersecret123",
        "spacedbasicsecret123",
        "colonbasicsecret123",
        "passwdsecret123",
        "pwdsecret123",
        "authsecret123",
        "xauthsecret123",
        "authassignmentsecret123",
    ] {
        #expect(!output.contains(leaked), "Leaked sensitive value: \(leaked)")
    }
    #expect(output.contains("token=<redacted>"))
    #expect(output.contains("token: <redacted>"))
    #expect(output.contains("Token=<redacted>"))
    #expect(output.contains("Bearer=<redacted>"))
    #expect(output.contains("Bearer: <redacted>"))
    #expect(output.contains("Basic=<redacted>"))
    #expect(output.contains("Basic: <redacted>"))
    #expect(output.contains("passwd: <redacted>"))
    #expect(output.contains("pwd=<redacted>"))
    #expect(output.contains("auth: <redacted>"))
    #expect(output.contains("x-auth: <redacted>"))
    #expect(output.contains("auth=<redacted>"))
}

@Test func redactorTruncatesAfterRedaction() {
    let input = String(repeating: "a", count: 500)
    #expect(Redactor.httpBodyPreview(input).count == 300)
    #expect(Redactor.httpBodyPreview(input, limit: 20).count == 20)
}
