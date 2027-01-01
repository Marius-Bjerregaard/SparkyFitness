import Foundation

#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

public struct Account: Codable, Sendable, Equatable {
    public var server: URL
    public var token: String
    public var name: String?

    public init(server: URL, token: String, name: String? = nil) {
        self.server = server
        self.token = token
        self.name = name
    }
}

/// The parts of the SparkyFitness API this app uses.
public struct SparkyAPI: Sendable {
    public let account: Account
    let http: HTTPClient

    public init(account: Account, http: HTTPClient = HTTPClient()) {
        self.account = account
        self.http = http
    }

    static func request(
        _ method: String, _ path: String, server: URL, query: [String: String] = [:],
        body: JSONValue? = nil, headers: [String: String] = [:]
    ) throws -> URLRequest {
        guard var components = URLComponents(url: server, resolvingAgainstBaseURL: false) else {
            throw SparkyError.invalidAddress
        }
        components.path += path
        if !query.isEmpty {
            components.queryItems = query.sorted { $0.key < $1.key }
                .map { URLQueryItem(name: $0.key, value: $0.value) }
            // URLComponents leaves "+" alone, which servers read as a space.
            components.percentEncodedQuery = components.percentEncodedQuery?
                .replacingOccurrences(of: "+", with: "%2B")
        }
        guard let url = components.url else { throw SparkyError.invalidAddress }
        var request = URLRequest(url: url)
        request.httpMethod = method
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try body.data()
        }
        return request
    }

    private func request(
        _ method: String, _ path: String, query: [String: String] = [:], body: JSONValue? = nil
    ) throws -> URLRequest {
        try Self.request(
            method, path, server: account.server, query: query, body: body,
            headers: ["Authorization": "Bearer \(account.token)"])
    }

    @discardableResult
    func call(
        _ method: String, _ path: String, query: [String: String] = [:], body: JSONValue? = nil
    ) async throws -> JSONValue {
        let (data, response) = try await Self.reaching {
            var request = try request(method, path, query: query, body: body)
            // Long enough for a phone on the move, short enough to wait for.
            request.timeoutInterval = 20
            return try await http.data(for: request)
        }
        try Self.check(response, data)
        return data.isEmpty ? .null : (try? JSONValue(parsing: data)) ?? .null
    }

    /// Turns "no connection" into an error with a sentence of its own, and
    /// leaves a cancelled request a cancellation.
    static func reaching<T>(_ work: () async throws -> T) async throws -> T {
        do {
            return try await work()
        } catch let error as URLError {
            if error.code == .cancelled || Task.isCancelled { throw CancellationError() }
            let isInsecure = [
                .appTransportSecurityRequiresSecureConnection, .secureConnectionFailed,
                .serverCertificateUntrusted, .serverCertificateHasBadDate,
                .serverCertificateHasUnknownRoot, .serverCertificateNotYetValid,
            ].contains(error.code)
            throw isInsecure ? SparkyError.insecure : SparkyError.unreachable
        }
    }

    static func check(_ response: HTTPURLResponse, _ data: Data) throws {
        guard !(200..<300).contains(response.statusCode) else { return }
        let body = try? JSONValue(parsing: data)
        switch body?["code"]?.string {
        case "INVALID_TWO_FACTOR_COOKIE": throw SparkyError.codeExpired
        case "EMAIL_NOT_VERIFIED": throw SparkyError.emailNotVerified
        default: break
        }
        if response.statusCode == 401 { throw SparkyError.unauthorized }
        if response.statusCode == 413 { throw SparkyError.tooLarge }
        if response.statusCode == 429 { throw SparkyError.tooManyAttempts }
        if body?["code"]?.string == "MFA_ENROLLMENT_REQUIRED" {
            throw SparkyError.mfaEnrollmentRequired
        }
        throw SparkyError.server(
            status: response.statusCode, message: (body?["message"] ?? body?["error"])?.string)
    }

    // MARK: Chat

    /// The id of the AI service the chat uses, or nil when none is set up.
    func activeServiceID() async throws -> String? {
        do {
            return try await call("GET", "/api/chat/ai-service-settings/active")["id"]?.string
        } catch SparkyError.server(status: 404, _) {
            return nil
        }
    }

    func history(coachID: String? = nil) async throws -> [ChatMessage] {
        let rows = try await call(
            "GET", "/api/chat/sparky-chat-history",
            query: coachID.map { ["coachId": $0] } ?? [:])
        return (rows.array ?? []).compactMap(ChatMessage.init(historyRow:))
    }

    func clearHistory() async throws {
        try await call("POST", "/api/chat/clear-all-history", body: [:])
    }

    func startTurn(
        _ turnID: String, body: JSONValue
    ) async throws -> (HTTPURLResponse, AsyncThrowingStream<Data, any Error>) {
        var request = try request(
            "POST", "/api/chat/stream", body: body.merging(["turnId": .string(turnID)]))
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        return try await http.stream(for: request)
    }

    func resumeTurn(
        _ turnID: String
    ) async throws -> (HTTPURLResponse, AsyncThrowingStream<Data, any Error>) {
        try await http.stream(for: request("GET", "/api/chat/turns/\(turnID)/stream"))
    }

    enum TurnState {
        case unknown, stopped, received
    }

    /// What the server knows of this turn.
    func state(ofTurn turnID: String) async throws -> TurnState {
        try await Self.reaching {
            let (response, chunks) = try await resumeTurn(turnID)
            // An answer under way would otherwise be read to its end.
            if response.statusCode == 200 { return .received }
            var data = Data()
            for try await chunk in chunks { data.append(chunk) }
            switch response.statusCode {
            case 404: return .unknown
            case 410:
                let isStopped = (try? JSONValue(parsing: data))?["cancelled"]?.bool == true
                return isStopped ? .stopped : .received
            case 422: return .received
            default:
                try Self.check(response, data)
                return .received
            }
        }
    }

    /// Tells a new account where it is, so its days begin at midnight here. The
    /// server keeps a timezone it already has.
    public func setTimezoneIfMissing() async {
        _ = try? await call(
            "POST", "/api/user-preferences/bootstrap-timezone",
            body: ["timezone": .string(TimeZone.current.identifier)])
    }

    func stopTurn(_ turnID: String) async throws {
        try await call("POST", "/api/chat/turns/\(turnID)/stop", body: [:])
    }

    // MARK: Today

    public func today(on date: Date = .now, calendar: Calendar = .current) async throws -> Today {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        let day = [parts.year ?? 0, parts.month ?? 0, parts.day ?? 0]
            .map { $0 < 10 ? "0\($0)" : "\($0)" }
            .joined(separator: "-")
        return Today(try await call("GET", "/api/daily-summary", query: ["date": day]))
    }
}
