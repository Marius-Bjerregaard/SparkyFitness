import Foundation

/// A tool call in the words the app shows.
public struct ToolCall: Sendable, Equatable, Identifiable {
    public enum Status: Sendable, Equatable {
        case waiting, running, done, failed(String), denied
    }

    public enum Kind: Sendable, Equatable {
        case lookup
        case change(title: String)
        case question(options: [String])
    }

    public var id: String
    public var kind: Kind
    public var status: Status
    public var subject: String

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
        let action = input?["action"]?.string ?? ""
        let match = Self.subjects.first { name.contains($0.0) }
        subject = name.hasPrefix("mcp_") ? "en anden tjeneste" : match?.place ?? "dine data"

        if name == "sparky_ask_user" {
            kind = .question(options: (input?["options"]?.array ?? []).compactMap(\.string))
        } else if let title = Self.title(tool: name, action: action, thing: match?.name) {
            kind = .change(title: title)
        } else {
            kind = .lookup
        }

        switch part.state {
        case "approval-requested": status = .waiting
        case "output-denied": status = .denied
        case "output-error": status = .failed(part.json["errorText"]?.string ?? "")
        case "output-available":
            let output = part.json["output"]?.string ?? ""
            status = Self.savedNothing(output) ? .failed(output) : .done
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
    private static func title(tool: String, action: String, thing: String?) -> String? {
        let thing = thing ?? "Det"
        let verb = action.isEmpty ? tool.replacingOccurrences(of: "sparky_", with: "") : action
        func starts(_ words: String...) -> Bool { words.contains(where: verb.hasPrefix) }
        if action == "log_water" { return "Vand er gemt" }
        if starts("delete", "remove", "clear", "cancel") { return "\(thing) er slettet" }
        if starts("update", "set_", "edit", "change", "move", "rename") {
            return "\(thing) er ændret"
        }
        if starts("log", "create", "add", "copy", "save", "start", "end", "import") {
            return "\(thing) er gemt"
        }
        return nil
    }
}
