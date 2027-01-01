import Foundation

#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

/// A SparkyFitness server and the ways it lets people log in.
public struct ServerInfo: Sendable, Equatable {
    public struct Provider: Sendable, Equatable, Identifiable {
        public var id: String
        public var name: String
    }

    public var url: URL
    public var allowsEmail: Bool
    public var providers: [Provider]
    /// The web address the server trusts, sent as `Origin` when logging in.
    var origin: String
}

public struct TwoFactorChallenge: Sendable {
    public enum Method: Sendable { case app, email }

    public var methods: [Method]
    var cookies: String
}

public enum LoginResult: Sendable {
    case loggedIn(Account)
    case needsCode(TwoFactorChallenge)
}

public struct LoginClient: Sendable {
    /// The scheme every SparkyFitness server already trusts for a native app.
    public static let callbackScheme = "sparkyfitnessmobile"

    private let http: HTTPClient
    private let access: AccessKey?

    /// With a key when the server is behind Cloudflare Access.
    public init(access: AccessKey? = nil) {
        self.access = access
        http = HTTPClient(access: access)
    }

    /// Reads what a person typed as a server address. A home network address
    /// without a scheme gets http, since such servers rarely have a certificate.
    public static func serverURL(from typed: String) -> URL? {
        var text = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        while text.hasSuffix("/"), !text.hasSuffix("://") { text.removeLast() }
        guard !text.isEmpty else { return nil }
        if !text.contains("://") {
            let host = text.prefix { $0 != ":" && $0 != "/" }
            let isAddress = host.allSatisfy { $0.isNumber || $0 == "." }
            let isLocal = isAddress || host.hasSuffix(".local") || !host.contains(".")
            text = (isLocal ? "http://" : "https://") + text
        }
        guard let url = URL(string: text), let scheme = url.scheme?.lowercased(),
            ["http", "https"].contains(scheme), url.host()?.isEmpty == false
        else { return nil }
        return url
    }

    public func connect(to typed: String) async throws -> ServerInfo {
        guard var url = Self.serverURL(from: typed) else { throw SparkyError.invalidAddress }
        let path = "/api/auth/settings"
        let (data, response) = try await SparkyAPI.reaching {
            try await http.data(for: SparkyAPI.request("GET", path, server: url))
        }
        guard response.statusCode == 200, let body = try? JSONValue(parsing: data),
            let email = body["email"]?["enabled"]?.bool
        else { throw SparkyError.notASparkyServer }
        // Follow the server from http to https once, so later posts are not
        // redirected, which would drop what they carry.
        if let final = response.url?.absoluteString, final.hasSuffix(path),
            let moved = URL(string: String(final.dropLast(path.count)))
        {
            url = moved
        }
        let oidc = body["oidc"]
        let providers = oidc?["enabled"]?.bool == true ? oidc?["providers"]?.array ?? [] : []
        return ServerInfo(
            url: url, allowsEmail: email,
            providers: providers.compactMap { provider in
                guard let id = provider["id"]?.string else { return nil }
                return .init(id: id, name: provider["display_name"]?.string ?? id)
            },
            origin: body["trusted_origin"]?.string ?? Self.origin(of: url))
    }

    private static func origin(of url: URL) -> String {
        var components = URLComponents()
        components.scheme = url.scheme
        components.host = url.host()
        components.port = url.port
        return components.string ?? url.absoluteString
    }

    private func auth(
        _ method: String, _ path: String, on server: ServerInfo, body: JSONValue? = nil,
        query: [String: String] = [:], cookies: String? = nil
    ) async throws -> (body: JSONValue, cookies: String) {
        var headers = ["Origin": server.origin]
        headers["Cookie"] = cookies
        let (data, response) = try await SparkyAPI.reaching {
            try await http.data(
                for: SparkyAPI.request(
                    method, "/api/auth" + path, server: server.url, query: query, body: body,
                    headers: headers))
        }
        try SparkyAPI.check(response, data)
        return (
            (try? JSONValue(parsing: data)) ?? .null,
            CookieHeader.cookies(fromSetCookie: response.value(forHTTPHeaderField: "Set-Cookie") ?? "")
        )
    }

    private func account(in body: JSONValue, on server: ServerInfo) -> Account? {
        guard let token = (body["token"] ?? body["session"]?["token"])?.string else { return nil }
        let user = body["user"]
        return Account(
            server: server.url, token: token, name: (user?["email"] ?? user?["name"])?.string,
            access: access)
    }

    // MARK: E-mail and password

    public func logIn(
        email: String, password: String, on server: ServerInfo
    ) async throws -> LoginResult {
        let result: (body: JSONValue, cookies: String)
        do {
            result = try await auth(
                "POST", "/sign-in/email", on: server,
                body: ["email": .string(email), "password": .string(password)])
        } catch SparkyError.unauthorized {
            throw SparkyError.wrongLogin
        }
        if let account = account(in: result.body, on: server) { return .loggedIn(account) }
        guard result.body["twoFactorRedirect"]?.bool == true else {
            throw SparkyError.notASparkyServer
        }
        let factors = try? await auth("GET", "/mfa-factors", on: server, query: ["email": email])
        var methods: [TwoFactorChallenge.Method] = []
        if factors?.body["mfa_totp_enabled"]?.bool != false { methods.append(.app) }
        if factors?.body["mfa_email_enabled"]?.bool == true { methods.append(.email) }
        return .needsCode(TwoFactorChallenge(methods: methods, cookies: result.cookies))
    }

    public func sendEmailCode(for challenge: TwoFactorChallenge, on server: ServerInfo) async throws {
        _ = try await auth(
            "POST", "/two-factor/send-otp", on: server, body: [:], cookies: challenge.cookies)
    }

    public func verify(
        code: String, method: TwoFactorChallenge.Method, for challenge: TwoFactorChallenge,
        on server: ServerInfo
    ) async throws -> Account {
        do {
            let (body, _) = try await auth(
                "POST", method == .app ? "/two-factor/verify-totp" : "/two-factor/verify-otp",
                on: server, body: ["code": .string(code.filter { !$0.isWhitespace })],
                cookies: challenge.cookies)
            guard let account = account(in: body, on: server) else {
                throw SparkyError.wrongCode
            }
            return account
        } catch SparkyError.unauthorized, SparkyError.server(status: 400, _) {
            throw SparkyError.wrongCode
        }
    }

    // MARK: Single sign-on, such as Pocket ID

    /// The page to open in the browser. It ends at `callbackScheme`.
    public func singleSignOnURL(
        provider: ServerInfo.Provider, on server: ServerInfo
    ) async throws -> URL {
        let (body, cookies) = try await auth(
            "POST", "/sign-in/sso", on: server,
            body: [
                "providerId": .string(provider.id),
                "callbackURL": .string(Self.callbackScheme + "://oauth-callback"),
            ])
        guard let authorization = body["url"]?.string else { throw SparkyError.ssoFailed }
        // The browser does not have the cookie this request got, so the server
        // hands it over on a page of its own before going to the provider.
        var query = ["authorizationURL": authorization]
        query["oauthState"] = CookieHeader.value(ofCookieEndingWith: "oauth_state", in: cookies)
        // The provider sends the browser back to the server's public address, so
        // the cookie has to be set there, also when a home address was typed.
        let publicURL = URL(string: server.origin) ?? server.url
        guard
            let url = try SparkyAPI.request(
                "GET", "/api/auth/expo-authorization-proxy", server: publicURL, query: query
            ).url
        else { throw SparkyError.ssoFailed }
        return url
    }

    public func finishSingleSignOn(
        callback: URL, on server: ServerInfo
    ) async throws -> Account {
        var components = URLComponents(url: callback, resolvingAgainstBaseURL: false)
        // The server writes a space as "+", which URLComponents leaves alone.
        let query = components?.percentEncodedQuery
        components?.percentEncodedQuery = query?.replacingOccurrences(of: "+", with: "%20")
        func value(_ name: String) -> String? {
            components?.queryItems?.first { $0.name == name }?.value
        }
        if let error = value("error") { throw SparkyError(ssoError: error) }
        guard let setCookie = value("cookie") else { throw SparkyError.ssoFailed }
        let (body, _) = try await auth(
            "GET", "/get-session", on: server,
            cookies: CookieHeader.cookies(fromSetCookie: setCookie))
        guard let account = account(in: body, on: server) else { throw SparkyError.ssoFailed }
        return account
    }

    // MARK: API key

    public func logIn(apiKey: String, on server: ServerInfo) async throws -> Account {
        let account = Account(
            server: server.url, token: apiKey.trimmingCharacters(in: .whitespacesAndNewlines),
            access: access)
        do {
            _ = try await SparkyAPI(account: account, http: http).today()
        } catch SparkyError.unauthorized {
            throw SparkyError.server(status: 401, message: "API-nøglen passer ikke.")
        }
        return account
    }
}

/// Turns the `Set-Cookie` lines of an answer into a `Cookie` header.
enum CookieHeader {
    static func cookies(fromSetCookie header: String) -> String {
        split(header).compactMap { line in
            let pair = line.prefix { $0 != ";" }.trimmingCharacters(in: .whitespaces)
            guard let equals = pair.firstIndex(of: "="),
                !pair[pair.index(after: equals)...].isEmpty
            else { return nil }
            return pair
        }
        .joined(separator: "; ")
    }

    static func value(ofCookieEndingWith suffix: String, in cookies: String) -> String? {
        for pair in cookies.components(separatedBy: "; ") {
            guard let equals = pair.firstIndex(of: "="), pair[..<equals].hasSuffix(suffix) else {
                continue
            }
            return String(pair[pair.index(after: equals)...])
        }
        return nil
    }

    /// Several cookies come joined by commas, and a date holds a comma too. A
    /// comma starts a new cookie only when a name and "=" follow it.
    private static func split(_ header: String) -> [String] {
        var result: [String] = []
        for piece in header.components(separatedBy: ",") {
            let name = piece.trimmingCharacters(in: .whitespaces).prefix {
                !" ;=".contains($0)
            }
            let rest = piece.trimmingCharacters(in: .whitespaces).dropFirst(name.count)
            if result.isEmpty || (!name.isEmpty && rest.hasPrefix("=")) {
                result.append(piece)
            } else {
                result[result.count - 1] += "," + piece
            }
        }
        return result
    }
}
