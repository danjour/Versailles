import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif os(Windows)
import WinSDK
#endif
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesRuntime
import VersaillesTestSupport
#if os(Windows)
@testable import VersaillesWindows
#else
@testable import VersaillesLinux
#endif

/// A 2048-bit RSA key and an RS256 signature over "versailles-rs256-teste", made with OpenSSL
/// (`genrsa 2048`, `dgst -sha256 -sign`); `otherModulus` is a second key's modulus.
private enum RS256Vector {
    static let message = Data("versailles-rs256-teste".utf8)
    static let modulusHex = "95058c9196003500a7d6a4dccf85f24583787e2bcd67e2d010b3bdca7ebac6ac5d0ee2fa8bc9087dc7ba2d5ad4bba90cbb7eac314d56737da3529668010dde6c830949f733938a8cc14b11b50f5b97146c301c7bffa521ffbd27439dd3c891ed6fda8cd8d0973aa6693c5d413774948a3cf8710e5503f589caa47daf76d7d925b0c19cc58d0c5be400610fb1bd7f8fd8eecfaac5e8d17583bdfb5fbc1ba80ea86cf77c025f6c41a2cc4a6d9b5c85a036d03d6ee12466cdc30399b4f985acb804c88efb734097e8b9d845dd9067d2fbdf5e90d5fb33d196effa578c01820c702dcbdbf25337e05fdec11dd63a277411fe00d649ddfba4dce73b2a2e62b0b1a715"
    static let otherModulusHex = "8b4b62a9233d6d7183dc742302299bd8f60d57ce67c9d1b85b763f5fcbfae336ed3c1353ff5dccdda78a7d5f9bd6d63b862566613f81ceeff1c773e36b30e9d783af7729ddff07a62e12bee07261d0fffddfbe76d3eb8d5b7d28440e48e37406c4de874f4af7759380c67c7c5ff3991c76c7befa05392d43809323426dfa665b75e171eea1d24ab54765917275dfcf72acf74fd48894cb3ff3373aed4c2bccff463e9dc3ee1bc26b3df2cc837a487a1dd5e06ffe32d34568dc16d716dd452798b4dfa827d51c5eefa4f319b55f405722c0ebe35145c6d8c3d0f2e47f705e1b5d273f4eeee189dd14f80528031ed34ba523fd67b5f029840d7db1e7a8b7d548c7"
    static let signature = Data(base64Encoded: "UHOQJvIZZ/AenB2QjDxinuwJfnRURcpwG/MQdacE4JJE0GUNsBh1F0UHHshp3NK57X9exlmlDBhHIG71j1GSduX599CadJA1mZDw/uX4UItrObPkubruL2topwZqtJ3zLhT1O9hH1biO4uHnJd4XdisWt3CHjfu2UMXtU6NIY3HUm2+DmvLmroRc/xhGretTwkNuOSSniHXwrR523RQC+0v0Oo00qUmbGUhKoVGl5pN8rYNqvAu1YVlGY0th4OB7G9fhQYOI4Akpo5Y16Ex7ui95eVZo2MC1VCr6v1h8DXskwvGH2H+36rHF0ZxGQE0p9VmHKxtP7Vh/cd8JBzgUBg==")!
    static let exponent = Data([0x01, 0x00, 0x01])

    static func key(_ modulusHex: String = modulusHex) -> ChatGPTSigningKey {
        ChatGPTSigningKey(modulus: Data(hexBytes(modulusHex)), exponent: exponent)
    }

    static func hexBytes(_ hex: String) -> [UInt8] {
        var bytes: [UInt8] = []
        var index = hex.startIndex
        while index < hex.endIndex {
            let next = hex.index(index, offsetBy: 2)
            bytes.append(UInt8(hex[index..<next], radix: 16)!)
            index = next
        }
        return bytes
    }
}

private func hex(_ data: Data) -> String { data.map { String(format: "%02x", $0) }.joined() }

/// The account the fakes of a test share, as the saved keychain would.
private final class FakeAccount: @unchecked Sendable {
    private let lock = NSLock()
    private var state: ChatGPTAccountState = .signedOut(lastEmail: nil)
    private var asked: [Bool] = []

    var current: ChatGPTAccountState { lock.withLock { state } }
    var newAccountRequests: [Bool] { lock.withLock { asked } }

    func set(_ next: ChatGPTAccountState) { lock.withLock { state = next } }
    func note(newAccount: Bool) { lock.withLock { asked.append(newAccount) } }
}

/// No server is called in these tests.
private struct NoTransport: HTTPTransport {
    struct Unused: Error {}
    func send(_ request: HTTPRequest) async throws -> HTTPResponse { throw Unused() }
    func stream(_ request: HTTPRequest) -> AsyncThrowingStream<Data, Error> {
        AsyncThrowingStream { $0.finish() }
    }
}

#if os(Windows)
private typealias TestFamily = UInt16
#else
private typealias TestFamily = sa_family_t
#endif

/// A TCP connection that connects and sends nothing, as browsers do when preconnecting.
private final class IdleConnection: @unchecked Sendable {
    struct Failed: Error {}

    #if os(Windows)
    private let fd: SOCKET
    #else
    private let fd: Int32
    #endif

    init(port: UInt16) throws {
        #if os(Windows)
        var wsaData = WSADATA()
        guard WSAStartup(0x0202, &wsaData) == 0 else { throw Failed() }
        let streamType = SOCK_STREAM
        let invalid = SOCKET.max
        #elseif canImport(Darwin)
        let streamType = SOCK_STREAM
        let invalid: Int32 = -1
        #else
        let streamType = Int32(SOCK_STREAM.rawValue)
        let invalid: Int32 = -1
        #endif
        let socketFD = socket(AF_INET, streamType, 0)
        guard socketFD != invalid else { throw Failed() }
        var address = sockaddr_in()
        #if canImport(Darwin)
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        #endif
        address.sin_family = TestFamily(AF_INET)
        address.sin_port = port.bigEndian
        #if os(Windows)
        withUnsafeMutablePointer(to: &address.sin_addr) { pointer in
            pointer.withMemoryRebound(to: UInt32.self, capacity: 1) { $0.pointee = UInt32(0x7f00_0001).bigEndian }
        }
        #else
        address.sin_addr = in_addr(s_addr: UInt32(0x7f00_0001).bigEndian)
        #endif
        let connected = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { socketAddress in
                #if os(Windows)
                connect(socketFD, socketAddress, Int32(MemoryLayout<sockaddr_in>.size))
                #else
                connect(socketFD, socketAddress, socklen_t(MemoryLayout<sockaddr_in>.size))
                #endif
            }
        }
        guard connected == 0 else {
            #if os(Windows)
            _ = closesocket(socketFD)
            #else
            _ = Glibc.close(socketFD)
            #endif
            throw Failed()
        }
        fd = socketFD
    }

    func close() {
        #if os(Windows)
        _ = closesocket(fd)
        #else
        _ = Glibc.close(fd)
        #endif
    }
}

private final class Box<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Value?
    var value: Value? { lock.withLock { stored } }
    func set(_ next: Value) { lock.withLock { stored = next } }
}

@Suite struct ChatGPTLoginTests {
    // MARK: The pieces

    @Test func sha256MatchesTheKnownVectors() {
        #expect(hex(SHA256Hash.hash(Data())) == "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
        #expect(hex(SHA256Hash.hash(Data("abc".utf8))) == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        #expect(hex(SHA256Hash.hash(Data("abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq".utf8)))
            == "248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1")
    }

    @Test func pkceFollowsRFC7636() {
        #expect(PKCE.challenge(for: Secret("dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk")) == "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")
        let token = PKCE.randomToken().reveal()
        #expect(token.count == 43)
        #expect(token.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" })
        #expect(PKCE.randomToken().reveal() != PKCE.randomToken().reveal())
    }

    @Test func rs256ChecksTheSignature() {
        let key = RS256Vector.key()
        #expect(RS256Verifier.isValid(RS256Vector.message, RS256Vector.signature, key))
        #expect(!RS256Verifier.isValid(Data("outra mensagem".utf8), RS256Vector.signature, key))
        #expect(!RS256Verifier.isValid(RS256Vector.message, RS256Vector.signature, RS256Vector.key(RS256Vector.otherModulusHex)))
        var corrupted = RS256Vector.signature
        corrupted[10] ^= 0x40
        #expect(!RS256Verifier.isValid(RS256Vector.message, corrupted, key))
        #expect(!RS256Verifier.isValid(RS256Vector.message, RS256Vector.signature.dropLast(), key))
        #expect(!RS256Verifier.isValid(RS256Vector.message, Data([0x00] + RS256Vector.signature.dropFirst()), key), "not below the modulus")
    }

    // MARK: The loopback callback

    @Test func theListenerAnswersOnlyTheExpectedCallback() async throws {
        let listener = try LoopbackAuthListener(path: "/auth/callback")
        defer { listener.close() }
        listener.expect { items in items.contains { $0.name == "state" && $0.value == "combinado" } }
        let waiting = Task { await listener.waitForCallback() }

        let wrongState = try await Self.get("\(listener.redirectURI)?state=outro&code=a")
        #expect(wrongState == 400)
        let wrongPath = try await Self.get("http://127.0.0.1:\(listener.port)/outra?state=combinado")
        #expect(wrongPath == 404)

        let right = try await Self.get("\(listener.redirectURI)?state=combinado&code=uma+coisa")
        #expect(right == 200)
        let callback = try #require(await waiting.value)
        #expect(callback.contains { $0.name == "state" && $0.value == "combinado" })
        #expect(callback.contains { $0.name == "code" && $0.value == "uma coisa" }, "a plus in a query is a space")
    }

    @Test func anIdlePreconnectDoesNotHoldBackTheCallback() async throws {
        let listener = try LoopbackAuthListener(path: "/auth/callback")
        defer { listener.close() }
        listener.expect { items in items.contains { $0.name == "state" && $0.value == "combinado" } }
        let idle = try IdleConnection(port: listener.port)
        defer { idle.close() }
        let waiting = Task { await listener.waitForCallback() }
        let status = try await Self.get("\(listener.redirectURI)?state=combinado&code=a")
        #expect(status == 200)
        let callback = try #require(await waiting.value)
        #expect(callback.contains { $0.name == "code" && $0.value == "a" })
    }

    // MARK: The flow

    @Test func theFlowShowsTheBrowserWhereToComeBackTo() async throws {
        let session = ChatGPTSession(secretStore: InMemorySecretStore(), transport: NoTransport())
        let opened = Box<URL>()
        let flow = ChatGPTLoginFlow(session: session, transport: NoTransport(), openBrowser: { url in
            opened.set(url)
            return false
        })
        await #expect(throws: ChatGPTSignInError.browserUnavailable) {
            try await flow.signIn()
        }
        let url = try #require(opened.value)
        let items = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
        let values = Dictionary(items.map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { first, _ in first })
        #expect(values["response_type"] == "code")
        #expect(values["code_challenge_method"] == "S256")
        #expect(values["code_challenge"]?.count == 43)
        #expect(values["state"]?.isEmpty == false && values["nonce"]?.isEmpty == false)
        #expect(values["redirect_uri"]?.hasPrefix("http://127.0.0.1:") == true)
        #expect(values["redirect_uri"]?.hasSuffix("/auth/callback") == true)
    }

    @Test func theFlowTimesOutWithoutWaiting() async throws {
        let session = ChatGPTSession(secretStore: InMemorySecretStore(), transport: NoTransport())
        let flow = ChatGPTLoginFlow(
            session: session, transport: NoTransport(), timeout: .seconds(300), sleep: { _ in }, openBrowser: { _ in true }
        )
        await #expect(throws: ChatGPTSignInError.timedOut) {
            try await flow.signIn()
        }
    }

    private static func get(_ address: String) async throws -> Int {
        let (_, response) = try await URLSession.shared.data(from: URL(string: address)!)
        return (response as? HTTPURLResponse)?.statusCode ?? 0
    }
}

// MARK: - Settings

@Suite struct ChatGPTSettingsTests {
    @Test func theAccountIsShownAndSignsInAndOut() async throws {
        let account = FakeAccount()
        let bench = try Bench { outside in
            outside.chatGPTAccount = { account.current }
            outside.chatGPTSignIn = { newAccount in
                account.note(newAccount: newAccount)
                account.set(.connected(email: "ana@example.com"))
                return .connected(email: "ana@example.com")
            }
            outside.chatGPTSignOut = {
                account.set(.signedOut(lastEmail: "ana@example.com"))
                return true
            }
        }
        defer { bench.end() }
        await bench.settings.show(welcome: false)
        await bench.settings.take("provider.type\tChatGPT (assinatura)")
        var lines = await bench.settings.lines
        #expect(lines.contains(.row("Conta do ChatGPT", "Desconectado")))
        #expect(lines.contains(.button("provider.chatgpt.signIn", "Entrar com ChatGPT", .link)))
        #expect(!lines.contains { if case .secret = $0 { true } else { false } }, "there is no API key to type")

        await bench.settings.take("provider.chatgpt.signIn")
        await bench.settings.chatGPTWork?.value
        lines = await bench.settings.lines
        #expect(lines.contains(.row("Conta do ChatGPT", "ana@example.com")))
        #expect(lines.contains(.button("provider.chatgpt.signOut", "Sair", .link)))
        #expect(account.newAccountRequests == [false])

        await bench.settings.take("provider.chatgpt.signOut")
        await bench.settings.chatGPTWork?.value
        lines = await bench.settings.lines
        #expect(lines.contains(.row("Conta do ChatGPT", "Desconectado")))
        #expect(lines.contains(.button("provider.chatgpt.signIn", "Entrar com ChatGPT", .link)))
        #expect(lines.contains(.button("provider.chatgpt.otherAccount", "Usar outra conta", .link)))

        await bench.settings.take("provider.chatgpt.otherAccount")
        await bench.settings.chatGPTWork?.value
        #expect(account.newAccountRequests == [false, true])
    }

    @Test func aFailedSignInIsToldAndKeepsTheAccount() async throws {
        let bench = try Bench { outside in
            outside.chatGPTSignIn = { _ in throw ChatGPTSignInError.declined }
        }
        defer { bench.end() }
        await bench.settings.show(welcome: false)
        await bench.take("provider.type\tChatGPT (assinatura)", "provider.chatgpt.signIn")
        await bench.settings.chatGPTWork?.value
        let lines = await bench.settings.lines
        #expect(lines.contains(.status(.bad, "O acesso não foi autorizado no ChatGPT.")))
        #expect(lines.contains(.row("Conta do ChatGPT", "Desconectado")))
        #expect(lines.contains(.button("provider.chatgpt.signIn", "Tente de novo", .link)))
    }

    @Test func aFailedSignOutNamesThisComputersKeychain() async throws {
        let bench = try Bench { outside in
            outside.chatGPTSignOut = { throw ChatGPTSubscriptionError.storageFailed }
        }
        defer { bench.end() }
        await bench.settings.show(welcome: false)
        await bench.take("provider.type\tChatGPT (assinatura)", "provider.chatgpt.signOut")
        await bench.settings.chatGPTWork?.value
        let lines = await bench.settings.lines
        #expect(lines.contains(.status(.bad, "Não foi possível acessar o login salvo no chaveiro do sistema. Tente de novo.")))
        #expect(!SettingsLine.encode(lines).contains("Mac"))
    }

    @Test func theChatGPTKindComesBackToTheSameFields() async throws {
        let bench = try Bench()
        defer { bench.end() }
        await bench.settings.show(welcome: false)
        await bench.take("provider.type\tChatGPT (assinatura)")
        let lines = await bench.settings.lines
        await bench.take("provider.type\tgemini", "provider.type\tChatGPT (assinatura)")
        #expect(await bench.settings.lines == lines)
    }

    @Test func signingInWaitsInTheBrowser() async throws {
        let account = FakeAccount()
        let (gate, gateWriter) = AsyncStream<Void>.makeStream()
        let bench = try Bench { outside in
            outside.chatGPTAccount = { account.current }
            outside.chatGPTSignIn = { _ in
                for await _ in gate { break }
                return .connected(email: "bia@example.com")
            }
        }
        defer { bench.end() }
        await bench.settings.show(welcome: false)
        await bench.take("provider.type\tChatGPT (assinatura)", "provider.chatgpt.signIn")
        var lines = await bench.settings.lines
        #expect(lines.contains(.row("Conta do ChatGPT", "Continue no navegador…")))
        #expect(lines.contains(.button("provider.chatgpt.cancel", "Cancelar login", .link)))
        gateWriter.yield(())
        gateWriter.finish()
        await bench.settings.chatGPTWork?.value
        lines = await bench.settings.lines
        #expect(lines.contains(.row("Conta do ChatGPT", "bia@example.com")))
    }

    @Test func savingTheChatGPTProviderNeverTouchesTheSavedSession() async throws {
        let bench = try Bench(saved: [.quebraGalho()])
        defer { bench.end() }
        let sessionRef = SecretRef(name: "provider.chatgpt.session")
        try await bench.secrets.setSecret(Secret("sessao-salva"), for: sessionRef)
        await bench.settings.show(welcome: false)
        await bench.take("provider.new\t", "provider.type\tChatGPT (assinatura)", "provider.model\tgpt-6.2-sol",
                         "provider.key\tchave-inventada", "provider.save\t")
        let all = try bench.store.load().providers
        #expect(all.count == 2)
        let added = try #require(all.first { $0.type == .chatGPTSubscription })
        #expect(added.secretRef == sessionRef)
        #expect(added.model == "gpt-6.2-sol")
        #expect(try await bench.key("provider.chatgpt.session") == "sessao-salva", "the session slot is not a key slot")
    }

    @Test func aSecondChatGPTAccountIsRefused() async throws {
        let bench = try Bench(saved: [.chatGPTSubscription()])
        defer { bench.end() }
        await bench.take("provider.new\t", "provider.type\tChatGPT (assinatura)", "provider.model\tgpt-6.2-sol", "provider.save\t")
        #expect(try bench.store.load().providers.count == 1)
        #expect(await bench.settings.lines.contains(.status(.bad, "Esse provedor já está na lista.")))
    }

    @Test func editingTheSavedChatGPTProviderShowsItsAccount() async throws {
        let account = FakeAccount()
        account.set(.connected(email: "ca@example.com"))
        let bench = try Bench(saved: [.chatGPTSubscription()]) { outside in
            outside.chatGPTAccount = { account.current }
        }
        defer { bench.end() }
        await bench.settings.show(welcome: false)
        await bench.settings.take("provider.edit\t\(ConfiguredProvider.chatGPTSubscription().id.rawValue)")
        let lines = await bench.settings.lines
        #expect(lines.contains(.row("Conta do ChatGPT", "ca@example.com")))
        #expect(lines.contains(.button("provider.chatgpt.signOut", "Sair", .link)))
    }
}
