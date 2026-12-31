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

    /// Whether something may have been logged or changed on the way here.
    var hasChanges: Bool {
        parts.contains { part in
            guard let call = ToolCall(part), case .change = call.kind else { return false }
            return call.status == .done || call.status == .running
        }
    }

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
        return (DanishDates.translate(text), summary["kind"]?.string == "delete")
    }

    /// Calls nobody answered do not run once the conversation moves on.
    mutating func settleOpenCalls(_ reason: String = "Did not run.") {
        let open = ["approval-requested", "input-streaming", "input-available"]
        for index in parts.indices where parts[index].isTool {
            guard let state = parts[index].state, open.contains(state) else { continue }
            parts[index].set("state", "output-error")
            parts[index].set("errorText", .string(reason))
            parts[index].set("approval", nil)
            if parts[index].json["input"] == nil { parts[index].set("input", [:]) }
        }
    }

    var outgoing: JSONValue {
        [
            "id": .string(id),
            "role": .string(role.rawValue),
            "parts": .array(parts.map(\.json)),
        ]
    }
}
