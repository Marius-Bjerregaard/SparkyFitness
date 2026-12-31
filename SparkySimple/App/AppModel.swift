import Foundation
import Observation
import SparkyKit

@MainActor
@Observable
final class AppModel {
    private(set) var session: Session?

    init() {
        #if DEBUG
            let environment = ProcessInfo.processInfo.environment
            if environment["SPARKY_UI_TEST"] != nil {
                AccountStorage.delete()
                UserDefaults.standard.removePersistentDomain(
                    forName: Bundle.main.bundleIdentifier ?? "")
                if let url = environment["SPARKY_TEST_URL"].flatMap(URL.init),
                    let token = environment["SPARKY_TEST_TOKEN"]
                {
                    logIn(Account(server: url, token: token, name: "test@example.com"))
                }
                return
            }
        #endif
        session = AccountStorage.load().map(Session.init)
    }

    func logIn(_ account: Account) {
        AccountStorage.save(account)
        session = Session(account)
    }

    func logOut() {
        guard let session else { return }
        self.session = nil
        AccountStorage.delete()
        CoachNotifier.removeAll()
        UserDefaults.standard.removeObject(forKey: Session.toneAskedKey)
        Task { await session.api.logOut() }
    }
}

/// Everything that belongs to one login.
@MainActor
@Observable
final class Session {
    static let toneAskedKey = "toneAsked"

    let api: SparkyAPI
    let chat: ChatStore
    private(set) var today: Today?
    private(set) var coach: CoachSettings?
    var toneAsked = UserDefaults.standard.bool(forKey: toneAskedKey) {
        didSet { UserDefaults.standard.set(toneAsked, forKey: Self.toneAskedKey) }
    }

    init(_ account: Account) {
        api = SparkyAPI(account: account)
        let key = "conversationID"
        let conversation =
            UserDefaults.standard.string(forKey: key) ?? UUID().uuidString.lowercased()
        UserDefaults.standard.set(conversation, forKey: key)
        chat = ChatStore(api: api, conversationID: conversation)
    }

    func refresh() async {
        if chat.phase == .interrupted {
            chat.retry()
        } else {
            await chat.load()
        }
        await refreshToday()
        await refreshCoach()
        CoachNotifier.removeDelivered()
    }

    /// Keeps the last numbers when the server cannot be reached.
    func refreshToday() async {
        if let today = try? await api.today() { self.today = today }
    }

    func refreshCoach() async {
        if let coach = try? await api.coachSettings() { self.coach = coach }
    }

    func setKindTone(_ on: Bool) async throws {
        guard let coach else { return }
        try await api.setKindTone(on, in: coach)
        toneAsked = true
        await refreshCoach()
    }

    func setCoach(_ key: String, on: Bool) async throws {
        guard let coach else { return }
        try await api.setCoach(key, on: on, in: coach)
        await refreshCoach()
        if on { await CoachNotifier.askPermission() }
    }
}
