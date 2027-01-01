import Foundation

public struct MessagePart: Sendable, Hashable, Codable {
    public var json: JSONValue

    public init(_ json: JSONValue) {
        self.json = json
    }

    public static func text(_ text: String) -> MessagePart {
        MessagePart(["type": "text", "text": .string(text)])
    }

    public static func jpeg(_ data: Data) -> MessagePart {
        MessagePart([
            "type": "file",
            "mediaType": "image/jpeg",
            "url": .string("data:image/jpeg;base64," + data.base64EncodedString()),
        ])
    }

    public var type: String { json["type"]?.string ?? "" }
    public var state: String? { json["state"]?.string }
    public var text: String? { type == "text" ? json["text"]?.string : nil }

    /// The picture of a file part. It is sent as `url` and comes back from the
    /// history as `data`.
    public var imageData: Data? {
        guard type == "file",
            let url = (json["url"] ?? json["data"])?.string,
            url.hasPrefix("data:image/"),
            let comma = url.firstIndex(of: ",")
        else { return nil }
        return Data(base64Encoded: String(url[url.index(after: comma)...]))
    }

    public var isTool: Bool { type.hasPrefix("tool-") }
    public var toolName: String { isTool ? String(type.dropFirst(5)) : "" }
    public var toolCallID: String? { json["toolCallId"]?.string }
    public var approvalID: String? { json["approval"]?["id"]?.string }

    mutating func set(_ key: String, _ value: JSONValue?) {
        guard case .object(var object) = json else { return }
        object[key] = value
        json = .object(object)
    }
}

public struct ChatMessage: Sendable, Hashable, Identifiable, Codable {
    public enum Role: String, Sendable, Codable {
        case user, assistant
    }

    public var id: String
    public var role: Role
    public var parts: [MessagePart]
    public var metadata: JSONValue
    public var createdAt: Date?

    public init(
        id: String = UUID().uuidString.lowercased(), role: Role, parts: [MessagePart],
        metadata: JSONValue = [:], createdAt: Date? = nil
    ) {
        self.id = id
        self.role = role
        self.parts = parts
        self.metadata = metadata
        self.createdAt = createdAt
    }

    /// A row of `GET /api/chat/sparky-chat-history`.
    public init?(historyRow row: JSONValue) {
        guard let id = row["id"]?.string,
            let role = row["message_type"]?.string.flatMap(Role.init(rawValue:))
        else { return nil }
        var parts = (row["parts"]?.array ?? []).map(MessagePart.init)
        for index in parts.indices where parts[index].type == "file" {
            guard parts[index].json["url"] == nil, let data = parts[index].json["data"] else {
                continue
            }
            parts[index].set("url", data)
            parts[index].set("data", nil)
        }
        if parts.isEmpty, let content = row["content"]?.string, !content.isEmpty {
            parts = [.text(content)]
        }
        self.init(
            id: id, role: role, parts: parts, metadata: row["metadata"] ?? [:],
            createdAt: row["created_at"]?.string.flatMap(Self.date(from:)))
    }

    static func date(from text: String) -> Date? {
        try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(text)
    }

    public var text: String {
        parts.compactMap(\.text).joined(separator: "\n\n")
    }

    public var pendingApprovals: [MessagePart] {
        parts.filter { $0.state == "approval-requested" }
    }

    /// The calls that logged or changed something, or may have.
    var changes: [ToolCall] {
        parts.compactMap(ToolCall.init).filter { call in
            switch call.kind {
            case .change, .other: call.status == .done || call.status == .running
            case .lookup, .question, .estimate: false
            }
        }
    }

    /// The server's word for how the turn of this message ended.
    var turnState: String? { metadata["turnState"]?.string }

    /// The person stopped the answer.
    public var isStopped: Bool { role == .user && turnState == "cancelled" }

    public var isCoachMessage: Bool { metadata["custom"]?["coach"]?.object != nil }

    public var coachName: String? {
        guard let coach = metadata["custom"]?["coach"] else { return nil }
        return coach["name"]?.string
            ?? coach["builtinKey"]?.string.flatMap { Coach.builtinNames[$0] }
    }

    var turnID: String? { metadata["turnId"]?.string }
    var conversationID: String? { metadata["chat_conversation_id"]?.string }

    /// What the server says an approval would do, e.g. "Protein 150 g → 120 g".
    public func approvalSummary(for part: MessagePart) -> (text: String, isDelete: Bool)? {
        guard let callID = part.toolCallID,
            let summary = metadata["custom"]?["outsideSource"]?["approvalSummaries"]?[callID],
            let text = summary["text"]?.string
        else { return nil }
        return (DanishSummary.translate(text), summary["kind"]?.string == "delete")
    }

    /// Calls nobody answered do not run once the conversation moves on. What
    /// came of one under way is not known.
    mutating func settleOpenCalls() {
        let open = ["approval-requested", "input-streaming", "input-available"]
        for index in parts.indices where parts[index].isTool {
            guard let state = parts[index].state, open.contains(state) else { continue }
            parts[index].set("state", "output-error")
            parts[index].set(
                "errorText",
                .string(state == "approval-requested" ? "Did not run." : ToolCall.unknownResult))
            parts[index].set("approval", nil)
            if parts[index].json["input"] == nil { parts[index].set("input", [:]) }
        }
    }

    /// The parts to send. The server only knows today's date, so a message from
    /// an earlier day says when it was written.
    func dated(now: Date = .now, calendar: Calendar = .current) -> [MessagePart] {
        guard let createdAt, !calendar.isDate(createdAt, inSameDayAs: now),
            !parts.contains(where: { $0.text?.hasPrefix("(Skrevet ") == true })
        else { return parts }
        let written = createdAt.formatted(
            Date.FormatStyle(
                date: .long, time: .shortened, locale: Locale(identifier: "da_DK"),
                calendar: calendar, timeZone: calendar.timeZone))
        return [.text("(Skrevet \(written))")] + parts
    }

    var outgoing: JSONValue {
        [
            "id": .string(id),
            "role": .string(role.rawValue),
            "parts": .array(parts.map(\.json)),
        ]
    }
}
