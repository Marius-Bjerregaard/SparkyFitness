import Foundation
import Testing

@testable import SparkyKit

#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

@Suite struct EventStreamParserTests {
    @Test func readsEventsCutAnywhere() {
        let text = ": keep-alive\r\n\r\ndata: {\"a\":\"æø\"}\r\n\r\ndata: [DONE]\n\n"
        let bytes = Data(text.utf8)
        for size in 1...bytes.count {
            var parser = EventStreamParser()
            var events: [String] = []
            for start in stride(from: 0, to: bytes.count, by: size) {
                events += parser.push(bytes[start..<min(start + size, bytes.count)])
            }
            #expect(events == ["{\"a\":\"æø\"}", "[DONE]"])
        }
    }
}

@Suite struct StreamReducerTests {
    private func reduce(_ events: [JSONValue], onto message: ChatMessage? = nil) -> StreamReducer {
        var reducer = StreamReducer(continuing: message)
        events.forEach { reducer.apply($0) }
        return reducer
    }

    @Test func buildsTextAndToolCall() throws {
        let reducer = reduce([
            ["type": "start", "messageId": "m1"],
            ["type": "start-step"],
            ["type": "tool-input-start", "toolCallId": "c1", "toolName": "sparky_manage_food"],
            [
                "type": "tool-input-available", "toolCallId": "c1",
                "toolName": "sparky_manage_food", "input": ["action": "log_water"],
            ],
            ["type": "tool-output-available", "toolCallId": "c1", "output": "✅ Logged"],
            ["type": "text-start", "id": "0"],
            ["type": "text-delta", "id": "0", "delta": "Så er "],
            ["type": "text-delta", "id": "0", "delta": "det gemt."],
            ["type": "text-end", "id": "0"],
            ["type": "finish", "messageMetadata": ["custom": ["usage": ["totalTokens": 3]]]],
        ])
        #expect(reducer.outcome == .finished)
        #expect(reducer.message.id == "m1")
        #expect(reducer.message.text == "Så er det gemt.")
        #expect(reducer.message.metadata["custom"]?["usage"]?["totalTokens"]?.double == 3)
        let call = try #require(reducer.message.parts.compactMap(ToolCall.init).first)
        #expect(call.kind == .change(title: "Vand er gemt"))
        #expect(call.status == .done)
    }

    @Test func continuesTheSameMessageAfterAnApproval() throws {
        let asked = reduce([
            ["type": "start", "messageId": "m1"],
            ["type": "tool-input-start", "toolCallId": "c1", "toolName": "sparky_manage_goals"],
            [
                "type": "tool-input-available", "toolCallId": "c1",
                "input": ["action": "set_goals", "protein": 120],
            ],
            ["type": "tool-approval-request", "toolCallId": "c1", "approvalId": "a1"],
            [
                "type": "finish",
                "messageMetadata": [
                    "custom": [
                        "outsideSource": [
                            "approvalSummaries": [
                                "c1": ["text": "Protein 150 g → 120 g", "kind": "change"]
                            ]
                        ]
                    ]
                ],
            ],
        ]).message
        let part = try #require(asked.pendingApprovals.first)
        #expect(part.approvalID == "a1")
        #expect(asked.approvalSummary(for: part)?.text == "Protein 150 g → 120 g")
        #expect(ToolCall(part)?.status == .waiting)

        let after = reduce(
            [
                ["type": "start", "messageId": "m1"],
                ["type": "tool-output-denied", "toolCallId": "c1"],
                ["type": "text-start", "id": "0"],
                ["type": "text-delta", "id": "0", "delta": "Helt i orden."],
                ["type": "finish"],
            ], onto: asked
        ).message
        #expect(after.parts.count == 2)
        #expect(after.text == "Helt i orden.")
        #expect(ToolCall(after.parts[0])?.status == .denied)
    }

    @Test func tellsAFailureFromAnEnd() {
        #expect(
            reduce([["type": "error", "errorText": "Invalid API key"]]).outcome
                == .failed("Invalid API key"))
        #expect(reduce([["type": "abort"]]).outcome == .aborted)
        #expect(reduce([["type": "start"]]).outcome == .running)
    }
}

@Suite struct MessageTests {
    @Test func readsAHistoryRow() throws {
        let row: JSONValue = [
            "id": "x", "message_type": "user", "content": "[Image message]",
            "created_at": "2026-12-31T10:55:06.801Z",
            "parts": [["type": "file", "mediaType": "image/png", "data": "data:image/png;base64,AQID"]],
        ]
        let message = try #require(ChatMessage(historyRow: row))
        #expect(message.parts[0].imageData == Data([1, 2, 3]))
        #expect(message.parts[0].json["url"] != nil)
        #expect(message.createdAt != nil)
    }

    @Test @MainActor func sendsPicturesOnlyWhileTheyAreNew() {
        var messages = [ChatMessage(role: .assistant, parts: [.text("Hej")])]
        messages.append(ChatMessage(role: .user, parts: [.jpeg(Data([1]))]))
        messages += (0..<4).map { ChatMessage(role: .assistant, parts: [.text("\($0)")]) }
        messages.append(ChatMessage(role: .user, parts: [.jpeg(Data([2]))]))
        let sent = ChatStore.outgoing(messages)
        #expect(sent.first?["role"]?.string == "user")
        #expect(sent.first?["parts"]?.array?[0]["text"]?.string == "[Billede]")
        #expect(sent.last?["parts"]?.array?[0]["type"]?.string == "file")
    }

    @Test @MainActor func hidesAMessageThatWasSentAgain() {
        let failed = ChatMessage(
            role: .user, parts: [.text("Hej")], metadata: ["turnState": "failed"])
        let again = ChatMessage(role: .user, parts: [.text("Hej")])
        #expect(ChatStore.withoutRetried([failed, again]) == [again])
        #expect(ChatStore.withoutRetried([failed]) == [failed])
    }

    @Test func namesToolCalls() {
        func call(_ name: String, _ action: String, output: String = "✅") -> ToolCall? {
            ToolCall(
                MessagePart([
                    "type": .string("tool-" + name), "toolCallId": "c", "state": "output-available",
                    "input": ["action": .string(action)], "output": .string(output),
                ]))
        }
        #expect(call("sparky_manage_food", "log_food")?.kind == .change(title: "Mad er gemt"))
        #expect(call("sparky_manage_food", "delete_entry")?.kind == .change(title: "Mad er slettet"))
        #expect(call("sparky_manage_goals", "set_goals")?.kind == .change(title: "Mål er ændret"))
        #expect(call("sparky_get_day_status", "")?.kind == .lookup)
        #expect(call("sparky_search_foods", "")?.kind == .lookup)
        #expect(
            call("sparky_manage_food", "log_food", output: "Error [X] no")?.status
                == .failed("Error [X] no"))
    }
}

@Suite struct DanishSummaryTests {
    @Test(arguments: [
        ("Protein 150 g → 120 g, from Dec 31", "Protein 150 g → 120 g, fra 31. dec."),
        ("Æg, May 2 → May 3", "Æg, 2. maj → 3. maj"),
        ("Mars bar, 2 stk.", "Mars bar, 2 stk."),
        (
            "Calories not set → 2000 kcal, Saturated fat 20 g → 15 g, from Jan 1, replacing later scheduled goals",
            "Kalorier ikke sat → 2000 kcal, Mættet fedt 20 g → 15 g, fra 1. jan., i stedet for senere planlagte mål"
        ),
        ("Weight 82 kg → 81 kg, Waist 90 cm → 89 cm", "Vægt 82 kg → 81 kg, Talje 90 cm → 89 cm"),
        ("Target weight → 80 kg", "Målvægt → 80 kg"),
        ("Sleep saved session of 7.5 h → this log", "Søvn gemt nat på 7.5 t → den nye"),
        (
            "Change Havregryn, 2 dl, breakfast, Dec 31: quantity 2 → 3, meal type breakfast → lunch",
            "Ret Havregryn, 2 dl, morgenmad, 31. dec.: mængde 2 → 3, måltid morgenmad → frokost"
        ),
        ("Delete Skyr 1, merged into Skyr", "Slet Skyr 1, og saml det i Skyr"),
        ("Clear notes on Panodil", "Ryd noterne på Panodil"),
        ("Low Fat Milk, 2 dl", "Low Fat Milk, 2 dl"),
        ("Humør 3 → 4", "Humør 3 → 4"),
    ])
    func translates(english: String, danish: String) {
        #expect(DanishSummary.translate(english) == danish)
    }
}

@Suite struct DanishProblemTests {
    @Test(arguments: [
        ("Your credit balance is too low to access the API.", "ikke flere penge"),
        ("invalid x-api-key", "godtager ikke nøglen"),
        ("Rate limit reached for model. Visit /settings/billing to upgrade.", "for travlt"),
        ("You exceeded your current quota, please check your plan and billing details.", "grænsen er nået"),
        ("The AI service could not complete the request.", "svarede ikke rigtigt"),
        ("Model requires a privacy setting.", "Model requires a privacy setting."),
    ])
    func explains(english: String, danish: String) {
        #expect(DanishProblem.answer(english).contains(danish))
    }
}

@Suite struct DictationTextTests {
    @Test func keepsWhatWasSaidBeforeAPause() {
        var text = DictationText()
        for heard in [
            "Jeg", "Jeg spiste", "Jeg spiste to æg", "Jeg spiste 2 æg", "og", "og et glas mælk",
        ] { text.hear(heard) }
        #expect(text.text == "Jeg spiste 2 æg og et glas mælk")
    }
}

@Suite struct SendingTests {
    private func call(_ output: String) -> ToolCall.Status? {
        ToolCall(
            MessagePart([
                "type": "tool-sparky_manage_food", "toolCallId": "1", "state": "output-available",
                "input": ["action": "copy_from_yesterday"], "output": .string(output),
            ]))?.status
    }

    @Test func seesWhenNothingWasSaved() {
        #expect(call("✅ Copied 3 entries.") == .done)
        #expect(call("Account: \"Far\"\n✅ Copied 3 entries.") == .done)
        for output in [
            "✅ No entries found to copy from 2026-12-31.", "Account: \"Far\"\nError [X] no",
            "⚠️ Confirm with the user first.",
        ] {
            #expect(call(output) == .failed(output))
        }
    }

    @Test func seesWhenNobodyKnowsWhatWasSaved() {
        #expect(call("⚠️ Partial success: goals set successfully, but …") == .unknown)
        let stopped = ToolCall(
            MessagePart([
                "type": "tool-sparky_manage_food", "toolCallId": "1", "state": "output-error",
                "input": ["action": "log_food"],
                "errorText":
                    "Stopped before a result came back. It may have run; check before trying again.",
            ]))
        #expect(stopped?.status == .unknown)
    }

    private func kind(_ name: String, _ input: JSONValue, _ output: String = "ok") -> ToolCall.Kind? {
        ToolCall(
            MessagePart([
                "type": .string("tool-" + name), "toolCallId": "1", "state": "output-available",
                "input": input, "output": .string(output),
            ]))?.kind
    }

    /// Only a call that clearly reads may be taken for one that saved nothing.
    @Test func knowsWhatMayHaveBeenSaved() {
        let food = "sparky_manage_food"
        #expect(kind(food, ["action": "log_food"]) == .change(title: "Mad er gemt"))
        #expect(kind(food, ["log_food": ["food_name": "Æg"]]) == .change(title: "Mad er gemt"))
        #expect(
            kind(food, ["food_name": "Æg", "meal_type": "lunch"], "✅ Logged")
                == .change(title: "Mad er gemt"))
        #expect(kind(food, ["food_name": "Æg", "meal_type": "lunch"]) == .other)
        #expect(kind("mcp_hue_turn_on", [:]) == .other)
        #expect(kind(food, ["action": "search_food"]) == .lookup)
        #expect(kind("sparky_get_daily_summary", [:]) == .lookup)
        #expect(kind("sparky_enable_tools", ["categories": ["food"]]) == .lookup)
        #expect(kind("sparky_get_exercise_stats", ["action": "stats_summary"]) == .lookup)
    }

    @Test @MainActor func tellsTheAIWhenAnAnswerWasLost() {
        let lost = ChatMessage(
            role: .user, parts: [.text("vand")], metadata: ["turnId": "a"])
        let new = ChatMessage(role: .user, parts: [.text("Hvad mangler jeg?")])
        func parts(_ harmless: Set<String>) -> Int? {
            ChatStore.outgoing([lost, new], harmless: harmless).first?["parts"]?.array?.count
        }
        #expect(parts([]) == 2)
        #expect(parts(["a"]) == 1)
    }

    @Test func saysWhenAMessageWasWritten() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Europe/Copenhagen"))
        let written = try #require(ChatMessage.date(from: "2026-12-31T20:04:00.000Z"))
        let message = ChatMessage(role: .user, parts: [.text("Jeg spiste lasagne")], createdAt: written)
        let sameDay = message.dated(now: written.addingTimeInterval(3600), calendar: calendar)
        #expect(sameDay == message.parts)
        let nextDay = message.dated(now: written.addingTimeInterval(36000), calendar: calendar)
        #expect(nextDay.count == 2)
        let note = try #require(nextDay.first?.text)
        #expect(note.hasPrefix("(Skrevet 31. december 2026"), "\(note)")
        #expect(note.contains("21.04"), "\(note)")
    }

    @Test @MainActor func leavesOutWhatWasStopped() {
        let stopped = ChatMessage(
            role: .user, parts: [.text("2 burgere")],
            metadata: ["turnState": "cancelled", "turnId": "a"])
        let half = ChatMessage(role: .assistant, parts: [.text("Jeg skr")])
        let new = ChatMessage(role: .user, parts: [.text("1 burger")])
        #expect(ChatStore.outgoing([stopped, half, new], harmless: ["a"]).count == 1)
        // Nobody knows what this one did, so the AI is told.
        let sent = ChatStore.outgoing([stopped, new])
        #expect(sent.count == 2)
        #expect(sent.first?["parts"]?.array?.count == 2)
    }
}

@Suite struct MarkdownTests {
    @Test func splitsBlocks() {
        let blocks = MarkdownBlock.blocks(
            in: "# Dagen\nLinje et\nlinje to\n\n- **Vand**\n2. Gå\n\n| Mad | kcal |\n|---|---|\n| Æg | 90 |")
        #expect(
            blocks == [
                .heading("Dagen"), .paragraph("Linje et\nlinje to"),
                .item(marker: "•", text: "**Vand**"), .item(marker: "2.", text: "Gå"),
                .paragraph("Mad · kcal"), .paragraph("Æg · 90"),
            ])
    }
}

@Suite struct LoginTests {
    @Test(arguments: [
        ("sparky.example.com/", "https://sparky.example.com"),
        (" 192.168.1.20:3004 ", "http://192.168.1.20:3004"),
        ("server.local", "http://server.local"),
        ("localhost:3010", "http://localhost:3010"),
        ("http://sparky.example.com", "http://sparky.example.com"),
    ])
    func readsAddresses(typed: String, expected: String) {
        #expect(LoginClient.serverURL(from: typed)?.absoluteString == expected)
    }

    @Test(arguments: ["", "  ", "ftp://x.dk", "https://"])
    func refusesOtherAddresses(typed: String) {
        #expect(LoginClient.serverURL(from: typed) == nil)
    }

    @Test func turnsSetCookieIntoCookie() {
        let header =
            "__Secure-sparky.session_token=abc%2B.def%3D; Max-Age=60; Expires=Wed, 21 Oct 2026 07:28:00 GMT; Path=/; HttpOnly, sparky.oauth_state=xyz; Path=/, sparky.old=; Max-Age=0"
        let cookies = CookieHeader.cookies(fromSetCookie: header)
        #expect(cookies == "__Secure-sparky.session_token=abc%2B.def%3D; sparky.oauth_state=xyz")
        #expect(CookieHeader.value(ofCookieEndingWith: "oauth_state", in: cookies) == "xyz")
    }
}

@Suite struct TodayTests {
    @Test func addsUpTheDay() {
        let today = Today([
            "goals": ["calories": 2000, "protein": "150", "water_goal_ml": 1920],
            "adjustedGoals": ["protein": 160],
            "calorieBalance": ["eaten": 520, "goal": 2100],
            "foodEntries": [
                ["protein": 20, "quantity": 150, "serving_size": 100],
                ["protein": 5, "quantity": 1, "serving_size": 0],
            ],
            "supplementTotals": ["protein": 10],
            "waterIntake": 500,
        ])
        #expect(today.calories == .init(value: 520, goal: 2100))
        #expect(today.protein == .init(value: 40, goal: 160))
        #expect(today.waterML.progress > 0.26)
        #expect(Today.Amount(value: 3000, goal: 2000).progress == 1)
        #expect(Today.Amount(value: 3, goal: 0).progress == 0)
    }
}

@Suite struct CoachTests {
    @Test func keepsWhatThePersonWrote() {
        var settings = CoachSettings(notes: "Jeg er vegetar.", featureIsOn: true, coaches: [])
        #expect(!settings.isKind)
        settings.notes = settings.notes(kind: true)
        #expect(settings.isKind)
        #expect(settings.notes.hasPrefix("Jeg er vegetar."))
        #expect(settings.notes(kind: false) == "Jeg er vegetar.")
        #expect(settings.notes.count < CoachSettings.notesLimit)
    }
}

struct FastTests {
    private let start = Date(timeIntervalSince1970: 1_790_000_000)
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }

    private func current(_ text: String) throws -> Fast? {
        Fast(try JSONValue(parsing: Data(text.utf8)))
    }

    @Test func showsAFastButNotATimeToEat() throws {
        let times = #""start_time":"2026-10-04T18:00:00.000Z","target_end_time":"2026-10-05T10:00:00.000Z""#
        let fast = try current("{\(times),\"status\":\"ACTIVE\"}")
        #expect(fast?.line(now: fast?.start ?? .now, calendar: calendar) == "Du har fastet i 0 min. Målet er i morgen kl. 10.00.")
        #expect(try current("{\(times),\"is_eating_window\":true}") == nil)
        #expect(try current("null") == nil)
    }

    @Test func tellsHowFarTheFastIs() {
        // 1_790_000_000 is 14.13.20 UTC.
        let fast = Fast(start: start, goal: start.addingTimeInterval(16 * 3600))
        func line(_ minutes: Double) -> String {
            fast.line(now: start.addingTimeInterval(minutes * 60), calendar: calendar)
        }
        #expect(line(5) == "Du har fastet i 5 min. Målet er i morgen kl. 6.13.")
        #expect(line(200) == "Du har fastet i 3 t 20 min. Målet er i morgen kl. 6.13.")
        #expect(line(800) == "Du har fastet i 13 t 20 min. Målet er kl. 6.13.")
        #expect(line(965) == "Du har fastet i 16 t 5 min og nået dit mål.")
        #expect(Fast(start: start, goal: nil).line(now: start) == "Du har fastet i 0 min.")
    }

    @Test func showsAnEstimateThatIsNotLogged() throws {
        let part = MessagePart(
            try JSONValue(
                parsing: Data(
                    #"{"type":"tool-sparky_estimate_meal_description","toolCallId":"a","state":"output-available","input":{},"output":{"estimate":{"totals":{"calories_kcal":520}}}}"#
                        .utf8)))
        let call = try #require(ToolCall(part))
        #expect(call.kind == .estimate(calories: 520))
        #expect(call.status == .done)
    }
}

struct AccessKeyTests {
    private let key = AccessKey(host: "Sparky.example.com", id: "a.access", secret: "s")

    private func header(_ url: String) -> String? {
        var request = URLRequest(url: URL(string: url)!)
        // As on a redirect, which brings along what was sent before.
        request.setValue("old", forHTTPHeaderField: AccessKey.secretHeader)
        return AccessKey.sign(request, with: key).value(forHTTPHeaderField: AccessKey.secretHeader)
    }

    @Test func goesToItsOwnServerAlone() {
        #expect(header("https://sparky.example.com/api") == "s")
        #expect(header("http://sparky.example.com/api") == nil)
        #expect(header("https://example.com/api") == nil)
        #expect(header("https://sparky.example.com.evil.dk/") == nil)
    }

    @Test func knowsTheLoginPage() {
        #expect(AccessKey.isLogin(URL(string: "https://team.cloudflareaccess.com/cdn-cgi/access/login/x")))
        #expect(!AccessKey.isLogin(URL(string: "https://cloudflareaccess.com.evil.dk/")))
        #expect(!AccessKey.isLogin(URL(string: "https://sparky.example.com/login")))
    }

    @Test func readsALoginFromBeforeTheKey() throws {
        let old = #"{"server":"https://sparky.example.com","token":"t"}"#
        #expect(try JSONDecoder().decode(Account.self, from: Data(old.utf8)).access == nil)
    }
}

struct ValueTests {
    private func text(_ id: String, _ stored: Double) -> String? {
        Value.all.first { $0.id == id }?.text(stored)
    }

    @Test func writesEachValueAsItIsRead() {
        #expect(text("calories", 1240.4) == "1.240 kcal")
        #expect(text("weight", 81.4) == "81,4 kg")
        #expect(text("timeAsleep", 7.4) == "7 t 24 min")
        #expect(text("deepSleepMinutes", 45) == "45 min")
        #expect(text("bedtime", 330) == "kl. 23.30")
        #expect(text("bedtime", 390) == "kl. 0.30")
        #expect(text("mood", 75) == "7,5 af 10")
        #expect(text("meditated", 1) == "Ja")
    }

    @Test func hasEachValueOnce() {
        #expect(Set(Value.all.map(\.id)).count == Value.all.count)
        #expect(Set(Value.all.map(\.name)).count == Value.all.count)
    }

    @Test func showsTheLatestUpToTheDay() {
        let series = Series(
            value: Value.all[0],
            points: [.init(day: "2026-10-01", value: 1), .init(day: "2026-10-04", value: 3)])
        #expect(series.latest(upTo: "2026-10-03")?.value == 1)
        #expect(series.latest(upTo: "2026-09-30") == nil)
        #expect(series.average == 2)
    }

    @Test func readsADay() throws {
        let log = DayLog(
            try JSONValue(
                parsing: Data(
                    #"""
                    {"calorieBalance":{"eaten":700,"burned":300,"goal":2000},
                     "foodEntries":[
                      {"id":"a","food_name":"Lasagne","meal_type":"dinner","quantity":1,"unit":"portion","serving_size":1,"calories":500},
                      {"id":"b","food_name":"Skyr","meal_type":"breakfast","quantity":150,"unit":"g","serving_size":100,"calories":60}],
                     "exerciseSessions":[
                      {"id":"c","type":"preset","name":"Ben","total_duration_minutes":45,"exercises":[{"calories_burned":100},{"calories_burned":200}]},
                      {"id":"d","type":"individual","name":"Løb","duration_minutes":30,"calories_burned":310}]}
                    """#.utf8)))
        #expect(log.meals.map(\.name) == ["Morgenmad", "Aftensmad"])
        #expect(log.meals[0].foods[0].amount == "150 g")
        #expect(log.meals[0].calories == 90)
        #expect(log.workouts.map(\.calories) == [300, 310])
        #expect(log.workouts[0].amount == "45 min")
    }
}

struct HealthTests {
    private let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Copenhagen") ?? .gmt
        return calendar
    }()

    private func time(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        calendar.date(
            from: DateComponents(year: 2026, month: 10, day: day, hour: hour, minute: minute))
            ?? .distantPast
    }

    @Test func putsANightTogetherFromSeveralSources() {
        let nights = SleepSample.nights(
            [
                SleepSample(start: time(3, 23), end: time(4, 7), stage: .inBed),
                SleepSample(start: time(3, 23), end: time(4, 7), stage: .asleep),
                SleepSample(start: time(3, 23, 30), end: time(4, 1), stage: .light),
                SleepSample(start: time(4, 1), end: time(4, 2), stage: .deep),
                SleepSample(start: time(4, 2), end: time(4, 2, 10), stage: .awake),
                // An afternoon nap is a sleep of its own.
                SleepSample(start: time(4, 14), end: time(4, 15), stage: .asleep),
                // Half of a night that is over before the period begins.
                SleepSample(start: time(2, 6), end: time(2, 7), stage: .light),
            ], endingAfter: time(3, 0), calendar: calendar)
        #expect(nights.count == 2)
        #expect(nights[0]["entry_date"]?.string == "2026-10-04")
        #expect(nights[0]["duration_in_seconds"]?.double == 28800)
        #expect(nights[0]["deep_sleep_seconds"]?.double == 3600)
        #expect(nights[0]["light_sleep_seconds"]?.double == 5400)
        #expect(nights[0]["awake_sleep_seconds"]?.double == 600)
        #expect(nights[0]["time_asleep_in_seconds"]?.double == 28200)
        #expect(
            nights[0]["stage_events"]?.array?.compactMap { $0["stage_type"]?.string }
                == ["asleep", "light", "deep", "awake", "asleep"])
    }

    @Test func keepsTheFirstReadingOfEachDay() {
        let readings = HealthRecord.readings(
            "weight", "kg",
            [(time(4, 20), 82), (time(4, 7), 81), (time(3, 7), 81.5)], calendar: calendar)
        #expect(readings.map { $0["value"]?.double } == [81.5, 81])
        #expect(readings.map { $0["date"]?.string } == ["2026-10-03", "2026-10-04"])
    }

    /// The server would clear the rest of that day.
    @Test func leavesOutAWorkoutThatBeganTheDayBefore() {
        func run(_ start: Date) -> HealthWorkout {
            HealthWorkout(
                id: UUID(), activity: 37, start: start, end: start.addingTimeInterval(1800),
                seconds: 1800, calories: 300, meters: 5016, steps: 0, timeZone: nil,
                isIndoorOnSparkyWatch: nil)
        }
        let records = HealthWorkout.records(
            [run(time(3, 23, 50)), run(time(4, 8))], from: time(4, 0), calendar: calendar)
        #expect(records.count == 1)
        #expect(records[0]["title"]?.string == "Running")
        #expect(records[0]["distance"]?.double == 5.02)
    }
}
