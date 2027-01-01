import Foundation

/// What is read from Apple Health, in the form `/api/health-data` takes. The
/// official app sends the same with the same source, so the server sees one
/// and the same reading, whichever app it came from.
public enum HealthRecord {
    static let source = "HealthKit"

    /// A sum or another number for a whole day.
    public static func day(
        _ type: String, _ unit: String, _ value: Double, on day: String,
        timeZone: TimeZone = .current
    ) -> JSONValue {
        [
            "type": .string(type), "unit": .string(unit), "value": .number(value),
            "date": .string(day), "source": .string(source),
            "record_timezone": .string(timeZone.identifier),
        ]
    }

    /// Single readings such as weight. The first of each day counts, as in the
    /// official app.
    public static func readings(
        _ type: String, _ unit: String, _ samples: [(date: Date, value: Double)],
        calendar: Calendar = .current
    ) -> [JSONValue] {
        var days: Set<String> = []
        return samples.sorted { $0.date < $1.date }.compactMap { sample in
            let day = Day.text(sample.date, calendar: calendar)
            guard days.insert(day).inserted else { return nil }
            return [
                "type": .string(type), "unit": .string(unit), "value": .number(sample.value),
                "date": .string(day), "source": .string(source),
            ]
        }
    }

    static func instant(_ date: Date) -> String {
        date.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))
    }
}

/// A stretch of sleep as one watch or app saw it.
public struct SleepSample: Sendable {
    /// From the least to the most exact: where two overlap, the later wins.
    public enum Stage: Int, Sendable {
        case inBed, asleep, awake, light, rem, deep

        var name: String {
            switch self {
            case .inBed: "in_bed"
            case .asleep: "asleep"
            case .awake: "awake"
            case .light: "light"
            case .rem: "rem"
            case .deep: "deep"
            }
        }
    }

    public var start: Date
    public var end: Date
    public var stage: Stage
    /// Where the person was, when the watch says so.
    public var timeZone: String?

    public init(start: Date, end: Date, stage: Stage, timeZone: String? = nil) {
        self.start = start
        self.end = end
        self.stage = stage
        self.timeZone = timeZone
    }

    /// More than this awake makes it two sleeps.
    private static let pause: TimeInterval = 4 * 3600

    /// Puts samples together to nights, and leaves out a night that ended before
    /// `start`, of which only a part may have been read.
    public static func nights(
        _ samples: [SleepSample], endingAfter start: Date, calendar: Calendar = .current
    ) -> [JSONValue] {
        var nights: [(end: Date, samples: [SleepSample], timeZone: String?)] = []
        for sample in samples.sorted(by: { $0.start < $1.start }) where sample.end > sample.start {
            if let last = nights.last, sample.start.timeIntervalSince(last.end) <= pause {
                nights[nights.count - 1].samples.append(sample)
                if sample.end > last.end {
                    nights[nights.count - 1].end = sample.end
                    nights[nights.count - 1].timeZone = sample.timeZone ?? last.timeZone
                }
            } else {
                nights.append((sample.end, [sample], sample.timeZone))
            }
        }
        return nights.filter { $0.end >= start }.map {
            record($0.samples, end: $0.end, timeZone: $0.timeZone, calendar: calendar)
        }
    }

    private static func record(
        _ samples: [SleepSample], end: Date, timeZone: String?, calendar: Calendar
    ) -> JSONValue {
        let parts = flat(samples)
        func seconds(_ stages: Stage...) -> JSONValue {
            .number(
                parts.filter { stages.contains($0.stage) }
                    .reduce(0) { $0 + $1.end.timeIntervalSince($1.start) })
        }
        let start = samples[0].start
        var result: [String: JSONValue] = [
            "type": "SleepSession", "source": .string(HealthRecord.source),
            "timestamp": .string(HealthRecord.instant(start)),
            "entry_date": .string(Day.text(end, calendar: calendar)),
            "bedtime": .string(HealthRecord.instant(start)),
            "wake_time": .string(HealthRecord.instant(end)),
            "duration_in_seconds": .number(end.timeIntervalSince(start)),
            "time_asleep_in_seconds": seconds(.deep, .light, .rem, .asleep),
            "deep_sleep_seconds": seconds(.deep), "light_sleep_seconds": seconds(.light),
            "rem_sleep_seconds": seconds(.rem), "awake_sleep_seconds": seconds(.awake),
            "stage_events": .array(
                parts.map {
                    [
                        "stage_type": .string($0.stage.name),
                        "start_time": .string(HealthRecord.instant($0.start)),
                        "end_time": .string(HealthRecord.instant($0.end)),
                        "duration_in_seconds": .number($0.end.timeIntervalSince($0.start)),
                    ]
                }),
        ]
        if let timeZone { result["record_timezone"] = .string(timeZone) }
        return .object(result)
    }

    /// One line of time from several that overlap.
    private static func flat(
        _ samples: [SleepSample]
    ) -> [(start: Date, end: Date, stage: Stage)] {
        let edges = Set(samples.flatMap { [$0.start, $0.end] }).sorted()
        var result: [(start: Date, end: Date, stage: Stage)] = []
        for (start, end) in zip(edges, edges.dropFirst()) {
            let stage = samples.filter { $0.start <= start && $0.end >= end }
                .map(\.stage).max { $0.rawValue < $1.rawValue }
            guard let stage else { continue }
            if let last = result.last, last.stage == stage, last.end == start {
                result[result.count - 1].end = end
            } else {
                result.append((start, end, stage))
            }
        }
        return result
    }
}

/// A workout from a watch or another app.
public struct HealthWorkout: Sendable {
    public var id: UUID
    /// The number Apple gives the kind of workout.
    public var activity: Int
    public var start: Date
    public var end: Date
    public var seconds: Double
    public var calories: Double
    public var meters: Double
    public var steps: Double
    public var timeZone: String?
    /// Set when the official app's watch recorded it, which gives it a name of
    /// its own.
    public var isIndoorOnSparkyWatch: Bool?

    public init(
        id: UUID, activity: Int, start: Date, end: Date, seconds: Double, calories: Double,
        meters: Double, steps: Double, timeZone: String?, isIndoorOnSparkyWatch: Bool?
    ) {
        self.id = id
        self.activity = activity
        self.start = start
        self.end = end
        self.seconds = seconds
        self.calories = calories
        self.meters = meters
        self.steps = steps
        self.timeZone = timeZone
        self.isIndoorOnSparkyWatch = isIndoorOnSparkyWatch
    }

    /// The server removes the workouts from Apple Health it is not told about
    /// between the first and the last day here. So these have to be all there
    /// are, and the day before `start`, which was not read in full, is left out.
    public static func records(
        _ workouts: [HealthWorkout], from start: Date, calendar: Calendar = .current
    ) -> [JSONValue] {
        workouts.filter { $0.start >= start }.map { $0.record(calendar) }
    }

    private func record(_ calendar: Calendar) -> JSONValue {
        let kind = Self.names[activity] ?? "Workout type \(activity)"
        var title = kind
        if let isIndoorOnSparkyWatch {
            let short = ["Walking": "walk", "Running": "run"][kind] ?? kind.lowercased()
            title = (isIndoorOnSparkyWatch ? "Indoor " : "Outdoor ") + short
        }
        let day = JSONValue.string(Day.text(start, calendar: calendar))
        var result: [String: JSONValue] = [
            "type": "ExerciseSession", "source": .string(HealthRecord.source),
            "date": day, "entry_date": day,
            "timestamp": .string(HealthRecord.instant(start)),
            "startTime": .string(HealthRecord.instant(start)),
            "endTime": .string(HealthRecord.instant(end)),
            "duration": .number(seconds), "activityType": .string(title), "title": .string(title),
            "caloriesBurned": .number(calories),
            "distance": .number((meters / 10).rounded() / 100),
            "notes": .string(
                isIndoorOnSparkyWatch == nil
                    ? "Source: HealthKit" : "Recorded on Apple Watch with SparkyFitness"),
            "sets": [
                [
                    "set_number": .number(1), "set_type": "Working Set",
                    "duration_seconds": .number(seconds.rounded()),
                ]
            ],
            "source_id": .string(id.uuidString), "exercise_source_id": .string(String(activity)),
            "record_timezone": .string(timeZone ?? calendar.timeZone.identifier),
        ]
        if steps > 0 { result["steps"] = .number(steps.rounded()) }
        return .object(result)
    }

    /// The names the official app gives them, which the server finds the
    /// exercise by.
    private static let names: [Int: String] = [
        1: "American Football",
        2: "Archery",
        3: "Australian Football",
        4: "Badminton",
        5: "Baseball",
        6: "Basketball",
        7: "Bowling",
        8: "Boxing",
        9: "Climbing",
        10: "Cricket",
        11: "Cross Training",
        12: "Curling",
        13: "Cycling",
        14: "Dance",
        15: "Dance Inspired Training",
        16: "Elliptical",
        17: "Equestrian Sports",
        18: "Fencing",
        19: "Fishing",
        20: "Functional Strength Training",
        21: "Golf",
        22: "Gymnastics",
        23: "Handball",
        24: "Hiking",
        25: "Hockey",
        26: "Hunting",
        27: "Lacrosse",
        28: "Martial Arts",
        29: "Mind and Body",
        30: "Mixed Cardio",
        31: "Paddle Sports",
        32: "Play",
        33: "Preparation and Recovery",
        34: "Racquetball",
        35: "Rowing",
        36: "Rugby",
        37: "Running",
        38: "Sailing",
        39: "Skating Sports",
        40: "Snow Sports",
        41: "Soccer",
        42: "Softball",
        43: "Squash",
        44: "Stair Climbing",
        45: "Surfing Sports",
        46: "Swimming",
        47: "Table Tennis",
        48: "Tennis",
        49: "Track and Field",
        50: "Traditional Strength Training",
        51: "Volleyball",
        52: "Walking",
        53: "Water Fitness",
        54: "Water Polo",
        55: "Water Sports",
        56: "Wrestling",
        57: "Yoga",
        58: "Barre",
        59: "Core Training",
        60: "Cross Country Skiing",
        61: "Downhill Skiing",
        62: "Flexibility",
        63: "High Intensity Interval Training",
        64: "Jump Rope",
        65: "Kickboxing",
        66: "Pilates",
        67: "Snowboarding",
        68: "Stairs",
        69: "Step Training",
        70: "Wheelchair Walk Pace",
        71: "Wheelchair Run Pace",
        72: "Tai Chi",
        73: "Mixed Cardio",
        74: "Hand Cycling",
        75: "Disc Sports",
        76: "Fitness Gaming",
        77: "Cardio Dance",
        78: "Social Dance",
        79: "Pickleball",
        80: "Cooldown",
        82: "Swim Bike Run",
        83: "Transition",
        84: "Underwater Diving",
        2998: "Rest",
        2999: "Group",
        3000: "Other",
    ]
}

extension SparkyAPI {
    /// Whether the person wants the number in the red ring rather than the sum
    /// of what was burned. Both apps have to go by the same.
    public func usesMoveRing() async throws -> Bool {
        try await call("GET", "/api/user-preferences")["use_move_ring_active_calories"]?.bool
            ?? false
    }

    /// Sends what was read from Apple Health. Workouts go in one piece, as the
    /// server takes them for all there are.
    public func send(
        numbers: [JSONValue], nights: [JSONValue], workouts: [JSONValue]
    ) async throws {
        for start in stride(from: 0, to: numbers.count, by: 1000) {
            try await sendHealth(Array(numbers[start..<min(start + 1000, numbers.count)]))
        }
        for start in stride(from: 0, to: nights.count, by: 50) {
            try await sendHealth(Array(nights[start..<min(start + 50, nights.count)]))
        }
        if !workouts.isEmpty { try await sendHealth(workouts) }
    }

    private func sendHealth(_ records: [JSONValue]) async throws {
        let answer = try await call(
            "POST", "/api/health-data", body: .array(records),
            headers: ["X-Workout-Model-Version": "3"], timeout: 120)
        // It says yes even when it could not use any of it.
        if let error = answer["errors"]?.array?.first, answer["processed"]?.array?.isEmpty != false {
            throw SparkyError.server(status: 200, message: error["error"]?.string)
        }
    }
}
