import Foundation

/// A tool call in the words the app shows.
public struct ToolCall: Sendable, Equatable, Identifiable {
    public enum Status: Sendable, Equatable {
        case waiting, running, done, failed(String), denied
        /// Nobody saw how it ended.
        case unknown
    }

    public enum Kind: Sendable, Equatable {
        case lookup
        case change(title: String)
        /// Nothing says whether it changed something.
        case other
        case question(options: [String])
        /// A meal the server has worked out but not logged.
        case estimate(calories: Double)
    }

    public var id: String
    public var kind: Kind
    public var status: Status
    public var subject: String

    /// The server said that it saved a change.
    var isSaved: Bool {
        if case .change = kind { status == .done } else { false }
    }

    static let unknownResult = "Unknown if this was saved. Look before logging it again."

    /// The second is the server's `INTERRUPTED_TOOL_WARNING`.
    private static func isUnknown(_ error: String) -> Bool {
        error == unknownResult || error.hasPrefix("Stopped before a result came back")
    }

    private static let subjects: [(String, name: String, place: String)] = [
        ("food", "Mad", "din maddagbog"),
        ("meal", "Måltid", "dine måltider"),
        ("exercise", "Træning", "din træning"),
        ("workout", "Træning", "din træning"),
        ("run_program", "Træning", "din træning"),
        ("checkin", "Måling", "dine målinger"),
        ("goals", "Mål", "dine mål"),
        ("medication", "Medicin", "din medicin"),
        ("symptom", "Symptom", "dine symptomer"),
        ("habit", "Rutine", "dine rutiner"),
        ("profile", "Indstilling", "dine indstillinger"),
        ("preference", "Indstilling", "dine indstillinger"),
    ]

    public init?(_ part: MessagePart) {
        guard part.isTool, let id = part.toolCallID else { return nil }
        self.id = id
        let name = part.toolName
        let input = part.json["input"]
        // The server also takes {"log_food": {…}} for {"action": "log_food", …}.
        let wrapped = input?.object?.first { $0.value.object != nil && Self.isVerb($0.key) }
        let action = input?["action"]?.string ?? wrapped?.key ?? ""
        let verb = action.isEmpty ? name.replacingOccurrences(of: "sparky_", with: "") : action
        let match = Self.subjects.first { name.contains($0.0) }
        subject = name.hasPrefix("mcp_") ? "en anden tjeneste" : match?.place ?? "dine data"

        // A tool that only reads, whatever it is asked for.
        let isReader =
            Self.reads(name.replacingOccurrences(of: "sparky_", with: ""))
            && !verb.hasPrefix("recalculate")

        if name == "sparky_ask_user" {
            kind = .question(options: (input?["options"]?.array ?? []).compactMap(\.string))
        } else if let calories = part.json["output"]?["estimate"]?["totals"]?["calories_kcal"]?
            .double
        {
            kind = .estimate(calories: calories)
        } else if let title = Self.title(verb: verb, thing: match?.name) {
            kind = .change(title: title)
        } else if Self.reads(verb) || isReader {
            kind = .lookup
        } else if part.json["output"]?.string?.hasPrefix("✅") == true {
            kind = .change(title: "\(match?.name ?? "Det") er gemt")
        } else {
            kind = .other
        }

        switch part.state {
        case "approval-requested": status = .waiting
        case "output-denied": status = .denied
        case "output-error" where Self.isUnknown(part.json["errorText"]?.string ?? ""):
            status = .unknown
        case "output-error": status = .failed(part.json["errorText"]?.string ?? "")
        case "output-available":
            let output = part.json["output"]?.string ?? ""
            if output.hasPrefix("⚠️ Partial success") {
                status = .unknown
            } else {
                status = Self.savedNothing(output) ? .failed(output) : .done
            }
        case "approval-responded" where part.json["approval"]?["approved"]?.bool == false:
            status = .denied
        default: status = .running
        }
    }

    /// The ways a tool says that it saved nothing, as the server reads them in
    /// `ai/chatToolApproval.ts`.
    private static func savedNothing(_ output: String) -> Bool {
        // A reply about a family member starts with a line naming the account.
        let reply = output.replacing(/^Account: "(?:[^"\\]|\\.)*"\s*/, with: "")
        return ["Error", "❌", "⚠️", "No ", "Not possible", "Not enough"]
            .contains(where: reply.hasPrefix)
            || reply.contains(
                /Nothing was (?:changed|deleted|saved)|Confirm with the user first|No entries found to copy|The original copy found no entries/
            )
    }

    /// What a finished call did, or nil for one that only read something.
    private static func title(verb: String, thing: String?) -> String? {
        let thing = thing ?? "Det"
        func starts(_ words: String...) -> Bool { words.contains(where: verb.hasPrefix) }
        if verb == "log_water" { return "Vand er gemt" }
        if starts("delete", "remove", "clear", "cancel") { return "\(thing) er slettet" }
        if starts("update", "set_", "edit", "change", "move", "rename") {
            return "\(thing) er ændret"
        }
        if starts(
            "log", "create", "add", "copy", "save", "start", "end", "import", "duplicate", "mark",
            "rate"
        ) {
            return "\(thing) er gemt"
        }
        return nil
    }

    private static func reads(_ verb: String) -> Bool {
        [
            "get", "list", "search", "lookup", "look_up", "find", "check", "detect", "analyze",
            "compare", "view", "show", "read", "fetch", "summarize", "suggest", "review",
            "estimate", "scan", "generate", "daily_checkin_wizard", "recommend", "propose",
            "preview", "inspect", "query", "execute_read_only", "enable_tools",
        ].contains(where: verb.hasPrefix)
    }

    private static func isVerb(_ key: String) -> Bool {
        title(verb: key, thing: nil) != nil || reads(key)
    }
}
