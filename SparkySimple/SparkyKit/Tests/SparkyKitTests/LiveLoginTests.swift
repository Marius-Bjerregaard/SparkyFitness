import Foundation
import Testing

@testable import SparkyKit

private let testServer = ProcessInfo.processInfo.environment["SPARKY_TEST_URL"]

/// The other ways to log in, with the stand-ins `testserver/mock-login.mjs`
/// has for a sign-in provider, a code app and a mailbox.
@Suite(.serialized, .enabled(if: testServer != nil))
struct LiveLoginTests {
    private let client = LoginClient()

    private func ask(_ helper: String, _ value: String = "") async throws -> String {
        let port = ProcessInfo.processInfo.environment["MOCK_LOGIN_PORT"] ?? "4020"
        let request = try SparkyAPI.request(
            "GET", "/" + helper, server: #require(URL(string: "http://127.0.0.1:" + port)),
            query: ["q": value])
        return String(decoding: try await HTTPClient().data(for: request).0, as: UTF8.self)
    }

    private func challenge(on server: ServerInfo) async throws -> TwoFactorChallenge {
        let result = try await client.logIn(
            email: "two@example.com", password: "Testpass123!", on: server)
        guard case .needsCode(let challenge) = result else {
            Issue.record("No code asked for")
            throw SparkyError.wrongLogin
        }
        return challenge
    }

    @Test func logsInWithAProvider() async throws {
        let server = try await client.connect(to: #require(testServer))
        let provider = try #require(server.providers.first)
        #expect(provider.name == "Prøve-ID")
        let page = try await client.singleSignOnURL(provider: provider, on: server)
        let end = try await ask("browse", page.absoluteString)
        #expect(end.hasPrefix(LoginClient.callbackScheme + "://"), "\(end)")
        let account = try await client.finishSingleSignOn(
            callback: #require(URL(string: end)), on: server)
        #expect(account.name == "sso@example.com")
        _ = try await SparkyAPI(account: account).today()

        let refused = LoginClient.callbackScheme + "://oauth-callback?error=account+not+linked"
        await #expect(throws: SparkyError.ssoNotLinked) {
            try await client.finishSingleSignOn(
                callback: #require(URL(string: refused)), on: server)
        }
    }

    @Test func logsInWithACodeApp() async throws {
        let server = try await client.connect(to: #require(testServer))
        let challenge = try await challenge(on: server)
        #expect(challenge.methods == [.app, .email])
        await #expect(throws: SparkyError.wrongCode) {
            try await client.verify(code: "000000", method: .app, for: challenge, on: server)
        }
        let account = try await client.verify(
            code: try await ask("totp"), method: .app, for: challenge, on: server)
        _ = try await SparkyAPI(account: account).today()
    }

    @Test func logsInWithAMailedCode() async throws {
        let server = try await client.connect(to: #require(testServer))
        let challenge = try await challenge(on: server)
        try await client.sendEmailCode(for: challenge, on: server)
        let code = try await ask("mailed-code")
        #expect(code.count == 6)
        let account = try await client.verify(
            code: code, method: .email, for: challenge, on: server)
        _ = try await SparkyAPI(account: account).today()

        let old = TwoFactorChallenge(methods: [.email], cookies: "")
        await #expect(throws: SparkyError.codeExpired) {
            try await client.verify(code: code, method: .email, for: old, on: server)
        }
    }

    // MARK: Cloudflare Access

    private static let guarded =
        "http://127.0.0.1:" + (ProcessInfo.processInfo.environment["MOCK_ACCESS_PORT"] ?? "4024")

    @Test func asksForAKeyBehindAccess() async throws {
        await #expect(throws: SparkyError.behindAccess) {
            try await client.connect(to: Self.guarded)
        }
        let wrong = AccessKey(host: "127.0.0.1", id: "app.access", secret: "nope")
        await #expect(throws: SparkyError.accessRefused) {
            try await LoginClient(access: wrong).connect(to: Self.guarded)
        }
    }

    @Test @MainActor func worksBehindAccess() async throws {
        let key = try #require(
            AccessKey(
                host: "127.0.0.1", id: "CF-Access-Client-Id: app.access",
                secret: " CF-Access-Client-Secret: cfast_secret\n"))
        let client = LoginClient(access: key)
        let server = try await client.connect(to: Self.guarded)
        let result = try await client.logIn(
            email: "test@example.com", password: "Testpass123!", on: server)
        guard case .loggedIn(let account) = result else { throw SparkyError.wrongLogin }
        #expect(account.access == key)
        // As the phone keeps it between visits.
        let kept = try JSONDecoder().decode(Account.self, from: JSONEncoder().encode(account))
        _ = try await SparkyAPI(account: kept).today()

        // A key that stops working is not a login that ended, and the message
        // stays on the phone.
        var old = kept
        old.access = AccessKey(host: "127.0.0.1", id: "app.access", secret: "old")
        let store = ChatStore(
            api: SparkyAPI(account: old), conversationID: UUID().uuidString,
            retryDelays: [.milliseconds(100)])
        store.send("Jeg har drukket vand")
        await store.settle()
        #expect(!store.isLoggedOut)
        #expect(store.canTakeBack)
        #expect(store.problem == SparkyError.accessRefused.localizedDescription)
        old.access = nil
        await #expect(throws: SparkyError.behindAccess) {
            try await SparkyAPI(account: old).today()
        }

        let provider = try #require(server.providers.first)
        let page = try await client.singleSignOnURL(provider: provider, on: server)
        let end = try await ask("browse", page.absoluteString)
        let sso = try await client.finishSingleSignOn(
            callback: #require(URL(string: end)), on: server)
        _ = try await SparkyAPI(account: sso).today()
        await SparkyAPI(account: sso).logOut()
        await #expect(throws: SparkyError.unauthorized) {
            try await SparkyAPI(account: sso).today()
        }
    }
}
