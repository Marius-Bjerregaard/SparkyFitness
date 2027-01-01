import Foundation
import Testing

@testable import SparkyKit

/// Runs against the server `testserver/start.sh` starts, when its address is
/// given in SPARKY_TEST_URL.
private let testServer = ProcessInfo.processInfo.environment["SPARKY_TEST_URL"]

@Suite(.serialized, .enabled(if: testServer != nil))
@MainActor
struct LiveServerTests {
    /// One login for all tests.
    private static var loggedIn: Account?

    private func account() async throws -> Account {
        if let account = Self.loggedIn { return account }
        let client = LoginClient()
        let server = try await client.connect(to: testServer ?? "")
        #expect(server.allowsEmail)
        let result = try await client.logIn(
            email: "test@example.com", password: "Testpass123!", on: server)
        guard case .loggedIn(let account) = result else {
            throw SparkyError.wrongLogin
        }
        Self.loggedIn = account
        return account
    }

    private func store(_ account: Account) async -> ChatStore {
        let store = ChatStore(
            api: SparkyAPI(account: account), conversationID: UUID().uuidString,
            retryDelays: [.milliseconds(100), .milliseconds(200)])
        await store.load()
        await store.clear()
        return store
    }

    @Test func refusesAWrongPassword() async throws {
        let client = LoginClient()
        let server = try await client.connect(to: testServer ?? "")
        await #expect(throws: SparkyError.wrongLogin) {
            try await client.logIn(email: "test@example.com", password: "nope", on: server)
        }
        await #expect(throws: SparkyError.self) {
            try await client.logIn(apiKey: "nope", on: server)
        }
    }

    @Test func logsWaterAndFoodAndCountsThem() async throws {
        let account = try await account()
        let api = SparkyAPI(account: account)
        let store = await store(account)
        #expect(!store.needsAIService)
        let before = try await api.today()

        store.send("Jeg har drukket vand")
        #expect(store.isBusy)
        await store.settle()
        #expect(store.problem == nil)
        #expect(store.messages.count == 2)
        #expect(store.messages.last?.text.contains("500 ml") == true)
        #expect(store.messages.last?.parts.compactMap(ToolCall.init).first?.status == .done)

        store.send("Jeg spiste kylling med ris")
        await store.settle()
        let after = try await api.today()
        #expect(after.waterML.value == before.waterML.value + 500)
        #expect(after.calories.value == before.calories.value + 520)
        #expect(after.protein.value == before.protein.value + 42)

        await store.load()
        #expect(store.messages.count == 4)
        #expect(store.finishedTurns == 2)
    }

    /// Sending the same days again changes nothing, as both apps may do it.
    @Test func sendsAppleHealth() async throws {
        let api = SparkyAPI(account: try await account())
        let midnight = Calendar.current.startOfDay(for: .now)
        let today = Day.text(.now)
        let nights = SleepSample.nights(
            [
                SleepSample(
                    start: midnight.addingTimeInterval(-3600),
                    end: midnight.addingTimeInterval(3600), stage: .light),
                SleepSample(
                    start: midnight.addingTimeInterval(3600),
                    end: midnight.addingTimeInterval(2 * 3600), stage: .deep),
            ], endingAfter: midnight)
        let run = HealthWorkout(
            id: UUID(), activity: 37, start: midnight.addingTimeInterval(60),
            end: midnight.addingTimeInterval(1860), seconds: 1800, calories: 310, meters: 5000,
            steps: 4800, timeZone: nil, isIndoorOnSparkyWatch: nil)
        #expect(try await api.usesMoveRing() == false)
        for _ in 1...2 {
            try await api.send(
                numbers: [
                    HealthRecord.day("step", "count", 8423, on: today),
                    HealthRecord.day("active_calories", "kcal", 540, on: today),
                    HealthRecord.day("heart_rate_min", "bpm", 52, on: today),
                ]
                    + HealthRecord.readings("weight", "kg", [(.now, 81.4)])
                    + HealthRecord.readings("resting_heart_rate", "bpm", [(.now, 54)]),
                nights: nights, workouts: HealthWorkout.records([run], from: midnight))
        }
        let all = try await api.series(from: today, to: today)
        func value(_ id: String) -> Double? { all.first { $0.id == id }?.points.last?.value }
        #expect(value("steps") == 8423)
        #expect(value("weight") == 81.4)
        #expect(value("timeAsleep") == 3)
        let pulse = try #require(all.first { $0.value.name == "Hvilepuls fra Apple Health" })
        #expect(pulse.value.group == .heart)
        #expect(pulse.points.last?.value == 54)
        #expect(all.contains { $0.value.name == "Puls, lavest" })
        #expect(
            try await api.series(of: pulse.value, from: today, to: today).points == pulse.points)
        #expect(value("workoutCount") == 1)
        #expect(value("exerciseDistance") == 5)
        let log = try await api.dayLog(today)
        #expect(log.workouts.map(\.name) == ["Running"] && log.workouts[0].calories == 310)
        #expect(log.burned >= 540 && log.burned < 850)
        await #expect(throws: SparkyError.self) {
            try await api.send(
                numbers: [["type": "step", "value": "x", "date": .string(today)]], nights: [],
                workouts: [])
        }
    }

    /// Every value is one the server knows, as it refuses a list with an unknown.
    @Test func readsEveryValue() async throws {
        let api = SparkyAPI(account: try await account())
        let today = Day.text(.now)
        for value in Value.all {
            _ = try await api.series(of: value, from: today, to: today)
        }
        let store = await store(try await account())
        store.send("Jeg spiste kylling med ris")
        await store.settle()
        let all = try await api.series(from: today, to: today)
        #expect(all.first { $0.id == "calories" }?.points.first?.value ?? 0 >= 520)
        #expect(!all.contains { $0.id == "boneMass" })
        let log = try await api.dayLog(today)
        #expect(log.meals.contains { $0.name == "Frokost" })
    }

    @Test func turnsOnAutomaticFasting() async throws {
        let api = SparkyAPI(account: try await account())
        try await api.setFastLength(14)
        try await api.setAutomaticFast(true)
        var settings = try await api.fastSettings()
        #expect(settings.isAutomatic)
        #expect(settings.hours == 14)
        _ = try await api.currentFast()
        try await api.setAutomaticFast(false)
        settings = try await api.fastSettings()
        #expect(!settings.isAutomatic)
        #expect(settings.hours == 14)
    }

    @Test func findsAnAnswerAfterTheAppWasClosed() async throws {
        let account = try await account()
        let first = await store(account)
        #expect(first.news == nil)
        first.send("Jeg har drukket vand")
        #expect(first.news == nil)
        await first.waitForAnswer()
        #expect(first.news?.contains("500 ml") == true)

        // Closed in the middle of an answer, and woken later by iOS.
        first.send("Svar langsomt")
        while first.phase != .answering { try await Task.sleep(for: .milliseconds(50)) }
        first.forget()
        let second = ChatStore(
            api: SparkyAPI(account: account), conversationID: UUID().uuidString)
        #expect(second.news == nil)
        await second.waitForAnswer()
        #expect(second.news?.hasSuffix("ord80") == true)
    }

    @Test(arguments: [true, false])
    func asksBeforeChangingAGoal(allow: Bool) async throws {
        let account = try await account()
        let api = SparkyAPI(account: account)
        let store = await store(account)
        // A goal to change from, so the test can run twice on one server.
        let before = try await api.today().protein.goal
        store.send("Sæt mit proteinmål til 120 g")
        await store.settle()
        #expect(try await api.today().protein.goal == before)

        // As after the app was closed in between.
        await store.load()
        let message = try #require(store.messages.last)
        let part = try #require(message.pendingApprovals.first)
        #expect(store.canAnswer(message))
        store.answer(try #require(part.toolCallID), in: message.id, allow: allow)
        await store.settle()
        #expect(store.problem == nil)
        #expect(store.messages.count == 2)
        let call = try #require(store.messages.last?.parts.compactMap(ToolCall.init).first)
        #expect(call.status == (allow ? .done : .denied))
        #expect(store.messages.last?.text.isEmpty == false)
        #expect(try await api.today().protein.goal == (allow ? 120 : before))
    }

    @Test func sendsAPictureAndShowsQuestions() async throws {
        let store = await store(try await account())
        store.send("", pictures: [Data([0xFF, 0xD8, 0xFF, 0xE0])])
        await store.settle()
        #expect(store.problem == nil)
        #expect(store.messages.last?.text.contains("havregrød") == true)

        store.send("Vi fik pandekager")
        await store.settle()
        let calls = store.messages.last?.parts.compactMap(ToolCall.init) ?? []
        #expect(calls.first?.kind == .question(options: ["50 g stykket", "80 g stykket", "120 g stykket"]))
    }

    @Test func saysWhenTheAIFails() async throws {
        let store = await store(try await account())
        store.send("lav en fejl")
        await store.settle()
        #expect(store.problem?.contains("godtager ikke nøglen") == true)
        #expect(store.phase == .idle)
        await store.load()
        #expect(store.problem != nil)
    }

    @Test func neverLogsTwiceWhenTheAnswerBreaksOff() async throws {
        let account = try await account()
        let api = SparkyAPI(account: account)
        let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let store = ChatStore(api: api, conversationID: UUID().uuidString, file: file)
        await store.load()
        await store.clear()
        let before = try await api.today().waterML.value
        store.send("Jeg har drukket vand, knæk")
        await store.settle()
        #expect(store.problem?.contains("gemt") == true)
        #expect(!store.canRetry)

        // Also after the app was closed.
        let later = ChatStore(api: api, conversationID: UUID().uuidString, file: file)
        await later.load()
        #expect(!later.canRetry)
        #expect(later.messages.count == 2)
        #expect(later.messages.last?.parts.compactMap(ToolCall.init).first?.status == .done)
        later.retry()
        later.send("Hvad så nu?")
        await later.settle()
        #expect(later.problem == nil)
        #expect(try await api.today().waterML.value == before + 500)
        later.forget()
        #expect(!FileManager.default.fileExists(atPath: file.path()))
    }

    @Test func keepsAMessageTheServerNeverGot() async throws {
        let account = try await account()
        await store(account).clear()
        let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        // As left behind when the app was closed without a connection.
        var memory = ChatMemory(file: file, account: account)
        memory.unsent = .init(
            turnID: UUID().uuidString.lowercased(),
            message: ChatMessage(
                role: .user, parts: [.text("Jeg spiste en gulerod")], createdAt: .now))
        // Another login on the same phone does not see it.
        let other = Account(server: account.server, token: "x", name: "other@example.com")
        #expect(ChatMemory(file: file, account: other).unsent == nil)

        let api = SparkyAPI(account: account)
        let later = ChatStore(api: api, conversationID: "x", file: file)
        await later.load()
        #expect(later.messages.last?.text == "Jeg spiste en gulerod")
        #expect(later.canTakeBack)
        later.retry()
        await later.settle()
        #expect(later.problem == nil)
        #expect(!later.canTakeBack)
        await later.load()
        #expect(later.messages.map(\.role) == [.user, .assistant])
    }

    private func file() -> URL {
        FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    }

    @Test func asksThePersonToLookWhenNobodySawTheAnswer() async throws {
        let account = try await account()
        let first = await store(account)
        first.send("Jeg har drukket vand, knæk")
        await first.settle()

        // Another phone, or this one without what it saw.
        let second = ChatStore(api: SparkyAPI(account: account), conversationID: "x")
        await second.load()
        #expect(!second.canRetry)
        #expect(second.canWriteAgain)
        #expect(second.problem?.contains("Se dagens tal") == true)
        #expect(second.takeBack()?.text == "Jeg har drukket vand, knæk")
        #expect(!second.canWriteAgain)
        #expect(second.problem == nil)
    }

    @Test func sendsBeforeTheConversationIsLoaded() async throws {
        let account = try await account()
        let first = await store(account)
        first.send("Hej")
        await first.settle()

        let file = file()
        var memory = ChatMemory(file: file, account: account)
        memory.unsent = .init(
            turnID: UUID().uuidString.lowercased(),
            message: ChatMessage(role: .user, parts: [.text("Jeg spiste en gulerod")], createdAt: .now))
        let second = ChatStore(
            api: SparkyAPI(account: account), conversationID: "x", file: file)
        second.send("og et æble")
        await second.settle()
        #expect(second.problem == nil)
        #expect(second.isLoaded)
        #expect(second.messages.map(\.role) == [.user, .assistant, .user, .assistant])
        #expect(second.messages[2].text == "Jeg spiste en gulerod\n\nog et æble")
        #expect(ChatMemory(file: file, account: account).unsent == nil)
    }

    @Test func noticesThatAMessageArrivedAfterAll() async throws {
        let account = try await account()
        let api = SparkyAPI(account: account)
        let first = await store(account)
        first.send("Jeg har drukket vand")
        await first.settle()
        let before = try await api.today().waterML.value
        let arrived = try #require(try await api.history().first?.turnID)

        // As when the app closed before the server answered.
        let file = file()
        var memory = ChatMemory(file: file, account: account)
        memory.unsent = .init(
            turnID: arrived,
            message: ChatMessage(role: .user, parts: [.text("Jeg har drukket vand")]), posted: true)
        let second = ChatStore(api: api, conversationID: "x", file: file)
        #expect(second.takeBack()?.text == "Jeg har drukket vand")
        second.send("Jeg har drukket vand igen")
        await second.settle()
        try await Task.sleep(for: .seconds(1))
        #expect(second.problem?.contains("nåede frem") == true)
        #expect(second.canRetry && second.canTakeBack)
        #expect(second.messages.last?.text == "Jeg har drukket vand igen")
        #expect(try await api.today().waterML.value == before)

        second.retry()
        await second.settle()
        #expect(second.problem == nil)
        #expect(try await api.today().waterML.value == before + 500)
    }

    // MARK: A bad connection, made by testserver/flaky.mjs

    private func connection(_ mode: String) async throws {
        let request = try SparkyAPI.request("GET", "/_mode/" + mode, server: Self.flaky)
        _ = try await HTTPClient().data(for: request)
    }

    private static let flaky = URL(
        string: "http://127.0.0.1:" + (ProcessInfo.processInfo.environment["FLAKY_PORT"] ?? "4023"))!

    /// A conversation over the bad connection, and the water logged before it.
    private func flakyStore(
        delays: [Duration]
    ) async throws -> (store: ChatStore, water: () async throws -> Double) {
        let account = try await account()
        try await connection("ok")
        let store = ChatStore(
            api: SparkyAPI(
                account: Account(server: Self.flaky, token: account.token, name: account.name)),
            conversationID: UUID().uuidString, retryDelays: delays)
        await store.load()
        await store.clear()
        let direct = SparkyAPI(account: account)
        let before = try await direct.today().waterML.value
        return (store, { try await direct.today().waterML.value - before })
    }

    @Test func stoppingAfterTheAnswerWasLostNeverLogsTwice() async throws {
        let (store, water) = try await flakyStore(delays: [.seconds(20)])
        try await connection("lost")
        store.send("Jeg har drukket vand")
        try await Task.sleep(for: .seconds(2))
        #expect(try await water() == 500)
        let draft = try #require(store.stop())
        try await Task.sleep(for: .seconds(1))
        // By now the answer is here, and the person is told.
        #expect(store.problem?.contains("nåede frem") == true)
        #expect(store.messages.map(\.role) == [.user, .assistant])
        #expect(draft.text == "Jeg har drukket vand")
        #expect(try await water() == 500)
    }

    /// Waits for what the store learns from the server, however slow the machine.
    private func until(_ done: () -> Bool) async throws {
        for _ in 0..<200 where !done() { try await Task.sleep(for: .milliseconds(50)) }
    }

    @Test func stoppingInTheMiddleTellsWhatMayBeSaved() async throws {
        let (store, water) = try await flakyStore(delays: [.seconds(20)])
        try await connection("lost")
        store.send("Jeg har drukket vand, langsomt")
        try await Task.sleep(for: .seconds(2))
        #expect(try await water() == 500)
        #expect(store.stop() != nil)
        try await until { store.problem != nil && !store.messages.isEmpty }
        #expect(store.problem?.contains("nåede frem") == true)
        #expect(store.messages.first?.isStopped == true)
    }

    @Test func warnsWhenTheAppClosedRightAfterStop() async throws {
        let account = try await account()
        let api = SparkyAPI(account: account)
        await store(account).clear()
        let file = file()
        let first = ChatStore(api: api, conversationID: "x", file: file)
        await first.load()
        first.send("svar langsomt")
        while first.phase != .answering { try await Task.sleep(for: .milliseconds(50)) }
        let turn = try #require(try await api.history().last?.turnID)
        try await api.stopTurn(turn)
        // As left behind by an app that closed before it heard from the server.
        var memory = ChatMemory(file: file, account: account)
        memory.doubtful = [turn]
        let second = ChatStore(api: api, conversationID: "x", file: file)
        await second.load()
        #expect(second.problem?.contains("Se dagens tal") == true)
        #expect(ChatMemory(file: file, account: account).doubtful.isEmpty)
        first.forget()
    }

    @Test func sendingAgainAtOnceIsHeldBack() async throws {
        let (store, water) = try await flakyStore(delays: [.seconds(20)])
        try await connection("lost")
        store.send("Jeg har drukket vand")
        try await Task.sleep(for: .seconds(2))
        let draft = try #require(store.stop())
        try await connection("ok")
        store.send(draft.text)
        await store.settle()
        try await until { store.problem != nil && store.canTakeBack }
        #expect(store.problem?.contains("nåede frem") == true)
        #expect(store.canTakeBack)
        #expect(try await water() == 500)
    }

    @Test func stoppingWithoutAConnectionNeverLogsTwice() async throws {
        let (store, water) = try await flakyStore(delays: [.seconds(20)])
        store.send("Jeg har drukket vand")
        while store.phase == .waiting, store.messages.count < 2 {
            try await Task.sleep(for: .milliseconds(5))
        }
        try await connection("down")
        store.stop()
        try await Task.sleep(for: .seconds(1))
        try await connection("ok")
        let isLogged = try await water() == 500
        store.send("Jeg har drukket vand")
        await store.settle()
        try await Task.sleep(for: .seconds(1))
        #expect(try await water() == 500)
        if isLogged { #expect(store.problem?.contains("nåede frem") == true) }
    }

    @Test func aProxyThatSaysNoNeverLogsTwice() async throws {
        let (store, water) = try await flakyStore(delays: [.milliseconds(300)])
        try await connection("refused")
        store.send("Jeg har drukket vand")
        await store.settle()
        #expect(store.canTakeBack)
        try await Task.sleep(for: .seconds(1))
        try await connection("ok")
        let draft = try #require(store.takeBack())
        store.send(draft.text)
        await store.settle()
        try await Task.sleep(for: .seconds(1))
        #expect(store.problem?.contains("nåede frem") == true)
        #expect(try await water() == 500)
    }

    @Test func neverLocksWhenAnAnswerIsInterrupted() async throws {
        let (store, _) = try await flakyStore(delays: [.milliseconds(50)])
        store.send("svar langsomt")
        while store.phase != .answering { try await Task.sleep(for: .milliseconds(50)) }
        try await connection("busy")
        await store.settle()
        #expect(store.phase == .interrupted)
        #expect(!store.canTakeBack)
        #expect(store.canGiveUpWaiting)
        try await connection("ok")
        #expect(store.stop() == nil)
        try await Task.sleep(for: .seconds(1))
        // Nobody saw what the rest of the answer did.
        #expect(store.problem?.contains("Se dagens tal") == true)
        #expect(store.send("Hej"))
        await store.settle()
        #expect(store.problem == nil)
        #expect(store.messages.last?.role == .assistant)
    }

    @Test func givesAMessageBackWithItsPictures() async throws {
        let account = Account(server: URL(string: "http://127.0.0.1:1")!, token: "x")
        let picture = Data([0xFF, 0xD8, 0xFF, 0xE0])
        let file = file()
        let store = ChatStore(
            api: SparkyAPI(account: account), conversationID: "x", file: file,
            retryDelays: [.seconds(5)])
        store.send("Min frokost", pictures: [picture])
        try await Task.sleep(for: .milliseconds(300))
        #expect(store.stop() == Draft(text: "Min frokost", pictures: [picture]))
        #expect(store.messages.isEmpty)
        #expect(!store.canTakeBack)
        // The pictures are there when the app is opened again.
        let later = ChatStore(api: SparkyAPI(account: account), conversationID: "x", file: file)
        #expect(later.returnedPictures == [picture])
        later.forget()
        #expect(!FileManager.default.fileExists(atPath: file.path()))
    }

    @Test func neverSendsAStoppedMessageAgain() async throws {
        let store = await store(try await account())
        store.send("svar langsomt")
        try await Task.sleep(for: .seconds(1))
        #expect(store.stop() == nil)
        #expect(store.messages.first?.isStopped == true)
        try await Task.sleep(for: .seconds(1))
        await store.load()
        #expect(store.messages.first?.isStopped == true)
        #expect(store.phase == .idle)
        #expect(!store.canRetry)
        #expect(store.problem == nil)
    }

    @Test func stopsAndPicksUpAnAnswer() async throws {
        let account = try await account()
        let first = await store(account)
        first.send("svar langsomt")
        try await Task.sleep(for: .seconds(2))
        #expect(first.phase == .answering)

        // A second launch of the app finds the answer under way.
        let second = ChatStore(api: SparkyAPI(account: account), conversationID: "other")
        await second.load()
        #expect(second.isBusy)
        try await Task.sleep(for: .seconds(1))
        #expect(second.messages.last?.text.hasPrefix("ord1 ord2") == true)
        second.stop()
        #expect(second.phase == .idle)
        await first.settle()
        #expect(first.phase == .idle)
    }

    @Test func turnsOnTheKindTone() async throws {
        let account = try await account()
        let api = SparkyAPI(account: account)
        try await api.setKindTone(true, in: try await api.coachSettings())
        try await api.setCoach("daily_outlook", on: true, in: try await api.coachSettings())
        var settings = try await api.coachSettings()
        #expect(settings.isKind)
        #expect(settings.coaches.first { $0.builtinKey == "daily_outlook" }?.isOn == true)
        _ = try await api.unreadCoachMessages(since: .now)
        try await api.setKindTone(false, in: settings)
        try await api.setCoach("daily_outlook", on: false, in: settings)
        settings = try await api.coachSettings()
        #expect(!settings.isKind)
    }

    @Test func showsWhatACoachWrote() async throws {
        let account = try await account()
        let api = SparkyAPI(account: account)
        try await api.call(
            "PATCH", "/api/user-preferences/features", body: ["mobile": ["aiCoaches": true]])
        let coach = try await api.call(
            "POST", "/api/v2/coaches/custom",
            body: [
                "name": "Prøvecoach", "tool_categories": ["food"], "mode": "rules",
                "enabled": true,
                "rules": [
                    "version": 1,
                    "rules": [
                        [
                            "id": "p", "enabled": true, "when": "any",
                            "conditions": [
                                ["signal": "protein_pct_of_goal", "op": "lt", "value": 1000]
                            ],
                        ]
                    ],
                ],
            ])
        try await api.call("POST", "/api/v2/coaches/reset-today", body: [:])
        let start = Date.now.addingTimeInterval(-5)
        let sent = try await api.call("POST", "/api/v2/coaches/check-in-now", body: [:])
        #expect(sent["sent"]?.double == 1)
        #expect(try await api.unreadCoachMessages(since: start).first?.coach == "Prøvecoach")

        let store = ChatStore(api: api, conversationID: UUID().uuidString)
        await store.load()
        #expect(store.messages.last?.coachName == "Prøvecoach")
        #expect(try await api.unreadCoachMessages(since: start).isEmpty)

        // The answer to a coach goes into the ordinary conversation.
        store.send("Tak")
        await store.settle()
        #expect(store.problem == nil)
        #expect(store.messages.last?.isCoachMessage == false)
        let id = try #require(coach["id"]?.string)
        try await api.call("DELETE", "/api/v2/coaches/custom/\(id)")
    }

    @Test func waitsWhileTheServerIsGone() async throws {
        let account = Account(server: URL(string: "http://127.0.0.1:1")!, token: "x")
        let store = ChatStore(
            api: SparkyAPI(account: account), conversationID: "x",
            retryDelays: [.milliseconds(10)])
        store.send("Hej")
        await store.settle()
        #expect(store.phase == .interrupted)
        #expect(store.problem != nil)
        #expect(store.messages.count == 1)
        #expect(!store.send("Hej igen"))
        #expect(store.takeBack()?.text == "Hej")
        #expect(store.messages.isEmpty)
    }

    /// A conversation over the bad connection that remembers in a file.
    private func reopened(_ file: URL) async throws -> ChatStore {
        let account = try await account()
        let api = SparkyAPI(
            account: Account(server: Self.flaky, token: account.token, name: account.name))
        return ChatStore(
            api: api, conversationID: "x", file: file, retryDelays: [.seconds(20)])
    }

    private func statuses(_ store: ChatStore) -> [ToolCall.Status] {
        store.messages.last?.parts.compactMap(ToolCall.init).map(\.status) ?? []
    }

    /// Stops when water is saved and nobody knows what became of the food.
    @Test(arguments: ["half", "endless"])
    func warnsWhenOnlySomeOfItIsKnownToBeSaved(mode: String) async throws {
        _ = try await flakyStore(delays: [])
        let file = file()
        let store = try await reopened(file)
        await store.load()
        try await connection(mode)
        store.send("Jeg har drukket vand, langsomt")
        while !statuses(store).contains(.done) { try await Task.sleep(for: .milliseconds(10)) }
        store.stop()
        #expect(Set(statuses(store).map { "\($0)" }) == ["done", "unknown"])
        let copy = self.file()
        try FileManager.default.copyItem(at: file, to: copy)
        try await Task.sleep(for: .seconds(mode == "half" ? 1 : 4))
        #expect(store.problem?.contains("Se dagens tal") == true)
        #expect(Set(statuses(store).map { "\($0)" }) == ["done", "unknown"])
        // The same when the app closed right after Stop.
        let later = try await reopened(copy)
        await later.load()
        #expect(later.problem?.contains("Se dagens tal") == true)
        try await connection("ok")
    }

    @Test func keepsTheWarningUntilSomethingIsSent() async throws {
        _ = try await flakyStore(delays: [])
        let file = file()
        let store = try await reopened(file)
        await store.load()
        try await connection("lost")
        store.send("Jeg har drukket vand")
        try await Task.sleep(for: .seconds(2))
        store.stop()
        try await Task.sleep(for: .seconds(1))
        try await connection("down")
        await store.load()
        #expect(store.problem?.contains("nåede frem") == true)
        #expect(store.problem?.contains("forbindelse") == true)
        try await connection("ok")
        await store.load()
        #expect(store.problem?.contains("nåede frem") == true)

        let later = try await reopened(file)
        #expect(later.problem?.contains("nåede frem") == true)
        await later.load()
        #expect(later.problem?.contains("nåede frem") == true)
        later.send("Hej")
        await later.settle()
        #expect(later.problem == nil)
        await later.load()
        #expect(later.problem == nil)
    }

    @Test func saysNothingWhenTheWholeAnswerCameAfterAll() async throws {
        let (store, _) = try await flakyStore(delays: [.milliseconds(50)])
        store.send("Hej")
        while store.phase != .answering { try await Task.sleep(for: .milliseconds(10)) }
        try await connection("busy")
        await store.settle()
        try await Task.sleep(for: .seconds(3))
        try await connection("ok")
        store.stop()
        try await Task.sleep(for: .seconds(1))
        #expect(store.messages.first?.turnState == "complete")
        #expect(store.problem == nil)
    }

    @Test func aStopThatNeverArrivedHoldsNothingBack() async throws {
        let (store, _) = try await flakyStore(delays: [.milliseconds(50)])
        store.send("svar langsomt")
        while store.phase != .answering { try await Task.sleep(for: .milliseconds(10)) }
        try await connection("down")
        store.stop()
        try await Task.sleep(for: .milliseconds(500))
        try await connection("ok")
        await store.load()
        await store.settle()
        store.send("Hvad mangler jeg i dag?")
        await store.settle()
        #expect(store.problem == nil)
        #expect(!store.canTakeBack)
    }

    @Test func aSavedAndStoppedAnswerHoldsNothingBack() async throws {
        let (store, water) = try await flakyStore(delays: [.milliseconds(50)])
        store.send("Jeg har drukket vand, langsomt")
        while store.phase != .answering { try await Task.sleep(for: .milliseconds(10)) }
        store.stop()
        store.send("Hvad mangler jeg i dag?")
        await store.settle()
        try await Task.sleep(for: .seconds(1))
        #expect(store.problem == nil)
        #expect(!store.canTakeBack)
        #expect(try await water() == 500)
    }

    @Test func whatNobodySawSavedHoldsTheNextOneBack() async throws {
        let (store, water) = try await flakyStore(delays: [.milliseconds(50)])
        try await connection("late")
        store.send("Jeg har drukket vand, langsomt")
        while try await water() == 0 { try await Task.sleep(for: .milliseconds(20)) }
        #expect(!statuses(store).contains(.done))
        store.stop()
        store.send("Jeg har drukket vand")
        await store.settle()
        try await Task.sleep(for: .seconds(1))
        #expect(store.problem?.contains("nåede frem") == true)
        #expect(try await water() == 500)
        try await connection("ok")
    }

    @Test func aLostStopAfterACardDoesNotLockTheChat() async throws {
        let (store, _) = try await flakyStore(delays: [.seconds(20)])
        store.send("Sæt mit proteinmål til 120 g")
        await store.settle()
        let message = try #require(store.messages.last)
        let call = try #require(message.pendingApprovals.first?.toolCallID)
        try await connection("lost")
        store.answer(call, in: message.id, allow: true)
        try await Task.sleep(for: .seconds(2))
        try await connection("down")
        store.stop()
        #expect(store.problem?.contains("Se dagens tal") == true)
        try await Task.sleep(for: .milliseconds(500))
        try await connection("ok")
        store.send("Hej")
        await store.settle()
        // At most held back once.
        if store.canRetry {
            store.retry()
            await store.settle()
        }
        #expect(store.problem == nil)
        #expect(!store.canTakeBack)
        #expect(store.messages.last?.text.isEmpty == false)
    }

    @Test(.timeLimit(.minutes(1))) func aRequestCancelledBeforeItBeganEnds() async throws {
        let request = try SparkyAPI.request("GET", "/api/health", server: Self.flaky)
        let task = Task {
            while !Task.isCancelled { await Task.yield() }
            let (_, chunks) = try await HTTPClient().stream(for: request)
            for try await _ in chunks {}
        }
        task.cancel()
        await #expect(throws: (any Error).self) { try await task.value }
    }

    @Test func zLogOutEndsTheSession() async throws {
        let api = SparkyAPI(account: try await account())
        await api.logOut()
        Self.loggedIn = nil
        await #expect(throws: SparkyError.unauthorized) { try await api.today() }
    }
}
