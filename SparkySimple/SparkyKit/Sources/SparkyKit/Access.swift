import Foundation

#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

/// A service token that lets the app past Cloudflare Access, for one server.
public struct AccessKey: Codable, Sendable, Equatable {
    public var host: String
    var id: String
    var secret: String

    /// Cloudflare shows each half with the name of its header in front, which
    /// is easily copied along.
    public init?(host: String, id: String, secret: String) {
        func value(_ typed: String) -> String {
            (typed.split(separator: ":").last.map(String.init) ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        self.host = host.lowercased()
        self.id = value(id)
        self.secret = value(secret)
        if self.host.isEmpty || self.id.isEmpty || self.secret.isEmpty { return nil }
    }

    static let idHeader = "CF-Access-Client-Id"
    static let secretHeader = "CF-Access-Client-Secret"

    /// The key goes to its own server alone, and never where others can read it.
    private func fits(_ url: URL?) -> Bool {
        guard let url, url.host()?.lowercased() == host else { return false }
        return url.scheme?.lowercased() == "https" || ["127.0.0.1", "localhost"].contains(host)
    }

    /// The request with the key where it belongs, and without it elsewhere.
    static func sign(_ request: URLRequest, with key: AccessKey?) -> URLRequest {
        let key = key.flatMap { $0.fits(request.url) ? $0 : nil }
        var request = request
        request.setValue(key?.id, forHTTPHeaderField: idHeader)
        request.setValue(key?.secret, forHTTPHeaderField: secretHeader)
        return request
    }

    /// Whether Access sends the person off to log in.
    static func isLogin(_ url: URL?) -> Bool {
        guard let url else { return false }
        return url.host()?.lowercased().hasSuffix(".cloudflareaccess.com") == true
            || url.path().hasPrefix("/cdn-cgi/access/")
    }

    /// Access answers for the server when it turns a request away. Left alone,
    /// its login page would pass for an answer, and its 401 for a login that ended.
    static func check(_ response: HTTPURLResponse, to request: URLRequest) throws {
        let hasKey = request.value(forHTTPHeaderField: idHeader) != nil
        let location = response.value(forHTTPHeaderField: "Location")
            .flatMap { URL(string: $0, relativeTo: response.url) }
        let isJSON =
            response.value(forHTTPHeaderField: "Content-Type")?.contains("json") == true
        let isLogin = (300..<400).contains(response.statusCode) && isLogin(location)
        let isRefusal =
            [401, 403].contains(response.statusCode) && !isJSON
            && (hasKey || response.value(forHTTPHeaderField: "CF-Access-Domain") != nil)
        let isChallenge =
            response.statusCode == 401
            && response.value(forHTTPHeaderField: "WWW-Authenticate")?.lowercased()
                .contains("cloudflare") == true
        if isLogin || isRefusal || isChallenge {
            throw hasKey ? SparkyError.accessRefused : SparkyError.behindAccess
        }
    }
}
