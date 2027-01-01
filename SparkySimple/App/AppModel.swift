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
                try? FileManager.default.removeItem(at: Session.chatFile)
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
        restore()
    }

    /// Before the first unlock after a restart, iOS cannot read the login yet,
    /// so the app looks again when it is opened.
    func restore() {
        guard session == nil else { return }
        session = AccountStorage.load().map(Session.init)
    }

    func logIn(_ account: Account) {
        // What one person was writing is not for the next.
        let owner = "\(account.server) \(account.name ?? "")"
        if UserDefaults.standard.string(forKey: Session.draftOwnerKey) != owner {
            UserDefaults.standard.removeObject(forKey: Session.draftKey)
            UserDefaults.standard.set(owner, forKey: Session.draftOwnerKey)
        }
        AccountStorage.save(account)
        session = Session(account)
    }

    /// A login the server ended keeps a message it never got, for the next one.
    func logOut(keepingUnsent: Bool = false) {
        guard let session else { return }
        if !keepingUnsent {
            session.chat.forget()
            UserDefaults.standard.removeObject(forKey: Session.draftKey)
        }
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
    static let draftKey = "draft"
    static let draftOwnerKey = "draftOwner"
    static let chatFile = URL.applicationSupportDirectory.appending(path: "chat.json")

    let api: SparkyAPI
    let chat: ChatStore
    /// Nil until today's numbers are here. Yesterday's are never shown as today.
    private(set) var today: Today?
    private var day: Date?
    private var knowsTimezone = false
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
        try? FileManager.default.createDirectory(
            at: .applicationSupportDirectory, withIntermediateDirectories: true)
        chat = ChatStore(api: api, conversationID: conversation, file: Self.chatFile)
    }

    func refresh() async {
        async let numbers: Void = refreshToday()
        if chat.phase == .interrupted {
            chat.retry()
        } else if await chat.load() {
            CoachNotifier.removeDelivered()
        }
        await numbers
        await refreshCoach()
        // A coach can have been turned on at the website. iOS only asks once.
        if let coach, coach.featureIsOn, coach.coaches.contains(where: \.isOn) {
            await CoachNotifier.askPermission()
        }
    }

    /// Keeps the last numbers of the day when the server cannot be reached.
    func refreshToday() async {
        let now = Calendar.current.startOfDay(for: .now)
        if day != now {
            today = nil
            day = now
        }
        if !knowsTimezone {
            knowsTimezone = true
            await api.setTimezoneIfMissing()
        }
        if let today = try? await api.today(), day == now { self.today = today }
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
