import Foundation

/// A fast under way.
public struct Fast: Sendable, Equatable {
    public var start: Date
    public var goal: Date?

    public init(start: Date, goal: Date?) {
        self.start = start
        self.goal = goal
    }

    /// Reads `GET /api/fasting/current`. Nil between meals, when the server
    /// tells about the time to eat instead.
    init?(_ json: JSONValue) {
        guard json["is_eating_window"]?.bool != true,
            let start = json["start_time"]?.string.flatMap(ChatMessage.date(from:))
        else { return nil }
        self.init(
            start: start, goal: json["target_end_time"]?.string.flatMap(ChatMessage.date(from:)))
    }

    /// "Du har fastet i 3 t 20 min. Målet er kl. 10.15."
    public func line(
        now: Date = .now, calendar: Calendar = .current
    ) -> String {
        let minutes = max(0, Int(now.timeIntervalSince(start) / 60))
        let time =
            minutes < 60 ? "\(minutes) min" : "\(minutes / 60) t \(minutes % 60) min"
        guard let goal else { return "Du har fastet i \(time)." }
        if now >= goal { return "Du har fastet i \(time) og nået dit mål." }
        let parts = calendar.dateComponents([.hour, .minute], from: goal)
        let (hour, minute) = (parts.hour ?? 0, parts.minute ?? 0)
        let day = calendar.isDate(goal, inSameDayAs: now) ? "" : " i morgen"
        return "Du har fastet i \(time). Målet er\(day) kl. \(hour).\(minute < 10 ? "0" : "")\(minute)."
    }
}

/// Whether the server starts a fast by itself after dinner, and how long it is.
public struct FastSettings: Sendable, Equatable {
    public static let lengths = [12, 14, 16, 18, 20]

    public var isAutomatic: Bool
    public var hours: Int

    init(_ json: JSONValue) {
        isAutomatic = json["auto_calculate"]?.bool ?? false
        let hours =
            json["target_fasting_hours"]?.double
            ?? json["target_fasting_hours"]?.string.flatMap(Double.init)
        self.hours = Int(hours ?? 16)
    }

    /// The server's names for the lengths it knows.
    static func protocolName(_ hours: Int) -> String {
        switch hours {
        case 16: "16-8"
        case 18: "18-6"
        case 20: "20-4"
        default: "custom"
        }
    }
}

extension SparkyAPI {
    public func currentFast() async throws -> Fast? {
        Fast(try await call("GET", "/api/fasting/current"))
    }

    public func fastSettings() async throws -> FastSettings {
        FastSettings(try await call("GET", "/api/fasting/preferences"))
    }

    public func setAutomaticFast(_ on: Bool) async throws {
        try await call("PUT", "/api/fasting/preferences", body: ["auto_calculate": .bool(on)])
    }

    public func setFastLength(_ hours: Int) async throws {
        try await call(
            "PUT", "/api/fasting/preferences",
            body: [
                "default_protocol": .string(FastSettings.protocolName(hours)),
                "target_fasting_hours": .number(Double(hours)),
                "target_eating_hours": .number(Double(24 - hours)),
            ])
    }
}
