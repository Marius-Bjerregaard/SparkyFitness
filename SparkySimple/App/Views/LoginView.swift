import AuthenticationServices
import SparkyKit
import SwiftUI

struct LoginView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.webAuthenticationSession) private var webAuthentication

    private enum Step {
        case server
        /// Cloudflare Access stands in front of the server.
        case access
        case login(ServerInfo)
        case code(ServerInfo, TwoFactorChallenge)
    }

    @State private var step = Step.server
    @AppStorage("server") private var address = ""
    @State private var email = ""
    @State private var password = ""
    @State private var apiKey = ""
    @State private var usesAPIKey = false
    @State private var code = ""
    @State private var codeMethod = TwoFactorChallenge.Method.app
    @State private var problem: String?
    @State private var isWorking = false

    @State private var client = LoginClient()
    @State private var accessID = ""
    @State private var accessSecret = ""

    var body: some View {
        NavigationStack {
            Form {
                Section {
                } header: {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Hej, jeg er Sparky")
                            .font(.largeTitle.bold())
                            .fontDesign(.rounded)
                            .foregroundStyle(Color.primary)
                        Text(intro)
                            .font(.body)
                            .foregroundStyle(Color.secondary)
                    }
                    .textCase(nil)
                }
                switch step {
                case .server: serverStep
                case .access: accessStep
                case .login(let server): loginStep(server)
                case .code(let server, let challenge): codeStep(server, challenge)
                }
                if let problem {
                    Section { Text(problem).accessibilityIdentifier("problem") }
                }
            }
            .disabled(isWorking)
            .overlay { if isWorking { ProgressView() } }
            .toolbar {
                if canGoBack {
                    ToolbarItem(placement: .topBarLeading) {
                        Button("Tilbage", systemImage: "chevron.left") {
                            problem = nil
                            step = .server
                        }
                    }
                }
            }
        }
    }

    private var canGoBack: Bool {
        if case .server = step { false } else { true }
    }

    private var intro: String {
        switch step {
        case .server: "Hvor bor din SparkyFitness-server?"
        case .access: "Din server er beskyttet af Cloudflare Access. Giv appen en nøgle, så den kan komme ind."
        case .login: "Log ind, som du plejer."
        case .code:
            codeMethod == .email
                ? "Skriv koden, du får på e-mail." : "Skriv koden fra din kode-app."
        }
    }

    // MARK: Steps

    private var serverStep: some View {
        Section {
            TextField("sparky.mitdomæne.dk", text: $address)
                .keyboardType(.URL)
                .textContentType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .onSubmit(connect)
                .accessibilityLabel("Serverens adresse")
        } footer: {
            VStack(alignment: .leading, spacing: 12) {
                Text(
                    "Skriv den adresse, du åbner SparkyFitness på i browseren. Står serveren derhjemme, kan det for eksempel være 192.168.1.20:3004."
                )
                submit("Fortsæt", isReady: !address.isEmpty, action: connect)
            }
        }
    }

    private var accessStep: some View {
        Section {
            TextField("Client ID", text: $accessID)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            SecureField("Client Secret", text: $accessSecret)
        } footer: {
            VStack(alignment: .leading, spacing: 12) {
                Text(
                    "Lav nøglen i Cloudflare under Zero Trust → Access controls → Service credentials → Service Tokens. Giv den derefter adgang: Åbn din SparkyFitness-app under Access, og tilføj en politik med handlingen Service Auth, hvor du vælger nøglen."
                )
                Text("Nøglen gemmes kun på din iPhone.")
                submit(
                    "Fortsæt", isReady: !accessID.isEmpty && !accessSecret.isEmpty,
                    action: connectWithKey)
            }
        }
    }

    @ViewBuilder private func loginStep(_ server: ServerInfo) -> some View {
        if !server.providers.isEmpty {
            Section {
            } footer: {
                VStack(spacing: 12) {
                    ForEach(server.providers) { provider in
                        submit("Log ind med \(provider.name)", isReady: true) {
                            logIn(with: provider, on: server)
                        }
                    }
                }
            }
        }
        if usesAPIKey {
            Section {
                SecureField("API-nøgle", text: $apiKey)
            } footer: {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Du laver en API-nøgle på hjemmesiden under Indstillinger. Den skal have fuld adgang.")
                    submit("Log ind", isReady: !apiKey.isEmpty) {
                        work { model.logIn(try await client.logIn(apiKey: apiKey, on: server)) }
                    }
                }
            }
        } else if server.allowsEmail {
            Section {
                TextField("E-mail", text: $email)
                    .keyboardType(.emailAddress)
                    .textContentType(.username)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                SecureField("Adgangskode", text: $password)
                    .textContentType(.password)
                    .onSubmit { logInWithEmail(server) }
            } footer: {
                submit("Log ind", isReady: !email.isEmpty && !password.isEmpty) {
                    logInWithEmail(server)
                }
            }
        }
        Section {
            Button(usesAPIKey ? "Brug e-mail i stedet" : "Brug en API-nøgle i stedet") {
                usesAPIKey.toggle()
                problem = nil
            }
            .font(.subheadline)
        }
    }

    private func codeStep(_ server: ServerInfo, _ challenge: TwoFactorChallenge) -> some View {
        Section {
            TextField("Kode", text: $code)
                .keyboardType(.numberPad)
                .textContentType(.oneTimeCode)
            if codeMethod == .email, challenge.methods.contains(.app) {
                Button("Brug min kode-app i stedet") {
                    code = ""
                    codeMethod = .app
                }
            }
            if challenge.methods.contains(.email) {
                Button(codeMethod == .email ? "Send en ny kode" : "Send en kode på e-mail") {
                    work {
                        try await client.sendEmailCode(for: challenge, on: server)
                        code = ""
                        codeMethod = .email
                    }
                }
            }
        } footer: {
            submit("Log ind", isReady: code.count >= 6) {
                work {
                    model.logIn(
                        try await client.verify(
                            code: code, method: codeMethod, for: challenge, on: server))
                }
            }
        }
    }

    private func submit(
        _ title: String, isReady: Bool, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Text(title).font(.body.weight(.semibold)).frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.large)
        .disabled(!isReady)
        .padding(.top, 8)
    }

    // MARK: Actions

    private func connect() {
        work {
            let host = LoginClient.serverURL(from: address)?.host()?.lowercased()
            let key = AccountStorage.accessKey.flatMap { $0.host == host ? $0 : nil }
            client = LoginClient(access: key)
            do { step = .login(try await client.connect(to: address)) } catch SparkyError.behindAccess {
                step = .access
            } catch SparkyError.accessRefused {
                step = .access
                throw SparkyError.accessRefused
            }
        }
    }

    private func connectWithKey() {
        work {
            guard let host = LoginClient.serverURL(from: address)?.host(),
                let key = AccessKey(host: host, id: accessID, secret: accessSecret)
            else { throw SparkyError.accessRefused }
            let client = LoginClient(access: key)
            let server = try await client.connect(to: address)
            AccountStorage.accessKey = key
            (accessID, accessSecret) = ("", "")
            self.client = client
            step = .login(server)
        }
    }

    private func logInWithEmail(_ server: ServerInfo) {
        work {
            switch try await client.logIn(email: email, password: password, on: server) {
            case .loggedIn(let account):
                model.logIn(account)
            case .needsCode(let challenge):
                code = ""
                codeMethod = challenge.methods.first ?? .app
                if codeMethod == .email {
                    try await client.sendEmailCode(for: challenge, on: server)
                }
                step = .code(server, challenge)
            }
        }
    }

    private func logIn(with provider: ServerInfo.Provider, on server: ServerInfo) {
        work {
            let url = try await client.singleSignOnURL(provider: provider, on: server)
            do {
                let callback = try await webAuthentication.authenticate(
                    using: url, callback: .customScheme(LoginClient.callbackScheme),
                    additionalHeaderFields: [:])
                model.logIn(try await client.finishSingleSignOn(callback: callback, on: server))
            } catch let error as ASWebAuthenticationSessionError where error.code == .canceledLogin {
                return
            }
        }
    }

    private func work(_ action: @escaping () async throws -> Void) {
        guard !isWorking else { return }
        isWorking = true
        problem = nil
        Task {
            do { try await action() } catch {
                problem = error.localizedDescription
                if error as? SparkyError == .codeExpired, case .code(let server, _) = step {
                    step = .login(server)
                }
            }
            isWorking = false
        }
    }
}
