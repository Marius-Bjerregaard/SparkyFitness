import Foundation
import Testing

@testable import SparkyKit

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

@Suite struct DanishDatesTests {
    @Test(arguments: [
        ("Protein 150 g → 120 g, from Dec 31", "Protein 150 g → 120 g, fra 31. dec."),
        ("Æg, May 2 → May 3", "Æg, 2. maj → 3. maj"),
        ("Mars bar, 2 stk.", "Mars bar, 2 stk."),
    ])
    func translates(english: String, danish: String) {
        #expect(DanishDates.translate(english) == danish)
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
