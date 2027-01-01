import Foundation
import Observation
import SparkyKit
import SwiftUI

@MainActor
@Observable
final class AppModel {
    private(set) var session: Session?

    init() {
        #if DEBUG
            let environment = ProcessInfo.processInfo.environment
            if environment["SPARKY_UI_TEST"] != nil {
                AccountStorage.delete()
                AccountStorage.accessKey = nil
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
            AccountStorage.accessKey = nil
            UserDefaults.standard.removeObject(forKey: Session.draftKey)
        }
        self.session = nil
        AccountStorage.delete()
        CoachNotifier.removeAll()
        HealthSync.turnOff()
        UserDefaults.standard.removeObject(forKey: Session.toneAskedKey)
        UserDefaults.standard.removeObject(forKey: Session.awaitsAnswerKey)
        Task { await session.api.logOut() }
    }
}

/// Everything that belongs to one login.
@MainActor
@Observable
final class Session {
    static let toneAskedKey = "toneAsked"
    static let awaitsAnswerKey = "awaitsAnswer"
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
    private(set) var fast: Fast?
    private(set) var fastSettings: FastSettings?
    private var isAway = false
    /// The time iOS gives to finish an answer after the app is left.
    @ObservationIgnored private var extraTime = UIBackgroundTaskIdentifier.invalid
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

    // MARK: Leaving and coming back

    func open() async {
        isAway = false
        endExtraTime()
        // The next time, the answer can be told about.
        let wasWaiting = Self.awaitsAnswer
        Self.awaitsAnswer = false
        await refresh()
        if wasWaiting { await CoachNotifier.askPermission() }
    }

    /// An answer under way goes on. The server finishes it in any case, and
    /// this phone follows along for as long as iOS allows.
    func leave() {
        isAway = true
        guard chat.isBusy else { return }
        Self.awaitsAnswer = true
        endExtraTime()
        extraTime = UIApplication.shared.beginBackgroundTask { [weak self] in
            self?.endExtraTime()
        }
        Task {
            await lookForAnswer()
            endExtraTime()
        }
    }

    /// Tells about an answer that came while the app was closed.
    func lookForAnswer() async {
        guard Self.awaitsAnswer else { return }
        await chat.waitForAnswer()
        guard isAway || UIApplication.shared.applicationState == .background,
            Self.awaitsAnswer, let news = chat.news
        else { return }
        Self.awaitsAnswer = false
        await CoachNotifier.notify(news, from: "Sparky", id: "answer")
        CoachNotifier.scheduleNextCheck()
    }

    private func endExtraTime() {
        guard extraTime != .invalid else { return }
        UIApplication.shared.endBackgroundTask(extraTime)
        extraTime = .invalid
    }

    /// Kept outside the app's memory, as iOS can close it meanwhile.
    private static var awaitsAnswer: Bool {
        get { UserDefaults.standard.bool(forKey: awaitsAnswerKey) }
        set { UserDefaults.standard.set(newValue, forKey: awaitsAnswerKey) }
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
        await sendHealth()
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
        async let fast = api.currentFast()
        if let today = try? await api.today(), day == now { self.today = today }
        // Without a connection, the fast goes on as last seen.
        do { self.fast = try await fast } catch {}
    }

    // MARK: Apple Health

    var healthIsOn = HealthSync.isOn

    func setHealth(_ on: Bool) async throws {
        if on { try await HealthSync.turnOn(api) } else { HealthSync.turnOff() }
        healthIsOn = HealthSync.isOn
        if on { await refreshToday() }
    }

    /// Now and then while the app is used. It is tried again the next time, so
    /// a failure is nothing the person has to know.
    func sendHealth() async {
        if (try? await HealthSync.send(to: api, ifOlderThan: 5 * 60)) == true {
            await refreshToday()
        }
    }

    func refreshFastSettings() async {
        if let settings = try? await api.fastSettings() { fastSettings = settings }
    }

    func setAutomaticFast(_ on: Bool) async throws {
        try await api.setAutomaticFast(on)
        await refreshFastSettings()
        await refreshToday()
    }

    func setFastLength(_ hours: Int) async throws {
        try await api.setFastLength(hours)
        await refreshFastSettings()
        await refreshToday()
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
