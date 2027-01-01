extension SparkyAPI {
    /// Ends the session on the server. An API key stays valid until it is
    /// deleted on the website.
    public func logOut() async {
        // The server refuses to end a session for an address it does not trust.
        guard
            let server = try? await LoginClient(access: account.access)
                .connect(to: account.server.absoluteString),
            let request = try? Self.request(
                "POST", "/api/auth/sign-out", server: account.server, body: [:],
                headers: [
                    "Authorization": "Bearer \(account.token)", "Origin": server.origin,
                ])
        else { return }
        _ = try? await http.data(for: request)
    }
}
