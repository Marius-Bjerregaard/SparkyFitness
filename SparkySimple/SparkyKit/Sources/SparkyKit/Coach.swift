import Foundation

public struct Coach: Sendable, Equatable, Identifiable {
    /// The built-in coaches this app offers, in the order it shows them.
    public static let offered = ["daily_outlook", "nutrition", "weekly_review"]

    static let builtinNames = [
        "daily_outlook": "Dagens overblik",
        "recovery": "Restitution",
        "consistency": "Gode vaner",
        "nutrition": "Mad",
        "sleep_recovery": "Søvn",
        "weekly_review": "Ugens tilbageblik",
        "training": "Træning",
        "habits": "Rutiner",
        "patterns": "Mønstre",
    ]

    public var id: String { builtinKey ?? threadID ?? "" }
    public var builtinKey: String?
    /// The coach's thread. A built-in one has none until it is turned on.
    var threadID: String?
    public var name: String
    public var isOn: Bool
    var unread: Int

    init(_ json: JSONValue) {
        builtinKey = json["builtin_key"]?.string
        threadID = json["id"]?.string
        name = json["name"]?.string ?? builtinKey.flatMap { Self.builtinNames[$0] } ?? "Coach"
        isOn = json["enabled"]?.bool ?? false
        unread = Int(json["unread"]?.double ?? 0)
    }
}

/// What the server tells the AI about how to talk to this person.
public struct CoachSettings: Sendable, Equatable {
    /// Saved in the person's coach profile, which the server adds to every
    /// chat, in this app and the others.
    static let kindNote =
        "Jeg har det bedst med en varm og rolig tone. Skæld aldrig ud, gør mig aldrig skamfuld, "
        + "og kald aldrig mad eller dage dårlige. Går jeg over et mål eller glemmer at skrive ind, "
        + "så sig det neutralt og foreslå ét lille næste skridt. Svar kort og på dansk."
    static let notesLimit = 1000

    var notes: String
    public var featureIsOn: Bool
    public var coaches: [Coach]

    public var isKind: Bool { featureIsOn && notes.contains(Self.kindNote) }

    func notes(kind: Bool) -> String {
        let own = notes.replacingOccurrences(of: Self.kindNote, with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard kind else { return own }
        return own.isEmpty ? Self.kindNote : own + "\n" + Self.kindNote
    }
}

extension SparkyAPI {
    public func coachSettings() async throws -> CoachSettings {
        async let settings = call("GET", "/api/v2/coaches")
        async let features = call("GET", "/api/user-preferences/features")
        let (coaches, choices) = try await (settings, features["feature_choices"])
        return CoachSettings(
            notes: coaches["profile"]?["notes"]?.string ?? "",
            featureIsOn: ["web", "mobile"].contains {
                choices?[$0]?["aiCoaches"]?.bool == true
            },
            coaches: (coaches["coaches"]?.array ?? []).map(Coach.init))
    }

    /// The server uses the coach profile only while the Coaches feature is on.
    private func turnOnCoaches(_ settings: CoachSettings) async throws {
        guard !settings.featureIsOn else { return }
        try await call(
            "PATCH", "/api/user-preferences/features", body: ["mobile": ["aiCoaches": true]])
    }

    /// Adds or removes the note about a kind tone. What the person wrote in
    /// the profile themselves stays.
    public func setKindTone(_ on: Bool, in settings: CoachSettings) async throws {
        let notes = settings.notes(kind: on)
        guard notes.count <= CoachSettings.notesLimit else {
            throw SparkyError.server(
                status: 400, message: "Der er ikke plads til mere i din coachprofil.")
        }
        if on { try await turnOnCoaches(settings) }
        try await call(
            "PUT", "/api/v2/coaches/profile", body: ["notes": notes.isEmpty ? .null : .string(notes)])
    }

    public func setCoach(_ key: String, on: Bool, in settings: CoachSettings) async throws {
        if on { try await turnOnCoaches(settings) }
        try await call("PUT", "/api/v2/coaches/builtin/\(key)", body: ["enabled": .bool(on)])
    }

    func markRead(_ coachID: String, upTo messageID: String) async throws {
        try await call(
            "POST", "/api/v2/coaches/read",
            body: ["coach_id": .string(coachID), "up_to_message_id": .string(messageID)])
    }

    public struct UnreadMessage: Sendable {
        public var id: String
        public var coach: String
        public var text: String
    }

    /// Messages the coaches wrote since `date`, for notifications.
    public func unreadCoachMessages(since date: Date) async throws -> [UnreadMessage] {
        let rows = try await call(
            "GET", "/api/v2/coaches/messages/unread", query: ["since": date.ISO8601Format()])
        return (rows.array ?? []).compactMap { row in
            guard let id = row["nudge_id"]?.string, let text = row["text"]?.string else {
                return nil
            }
            let key = row["builtin_key"]?.string
            return UnreadMessage(
                id: id,
                coach: row["coach_name"]?.string ?? key.flatMap { Coach.builtinNames[$0] }
                    ?? "Sparky",
                text: text)
        }
    }
}
