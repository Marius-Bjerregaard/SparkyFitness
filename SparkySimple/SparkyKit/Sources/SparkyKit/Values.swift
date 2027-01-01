import Foundation

/// One of the things SparkyFitness keeps track of, day by day.
public struct Value: Sendable, Equatable, Identifiable, Hashable {
    public enum Group: String, Sendable, CaseIterable {
        case food = "Mad og drikke"
        case body = "Krop"
        case activity = "Aktivitet"
        case training = "Træning"
        case sleep = "Søvn"
        case heart = "Hjerte og blodtryk"
        case mind = "Humør og ro"
        case care = "Helbred"
        case own = "Dine egne målinger"
    }

    enum Form: Sendable, Equatable, Hashable {
        case number(decimals: Int)
        /// Hours as a decimal number, or minutes, shown as "7 t 24 min".
        case hours, minutes
        /// Meters, shown as kilometers.
        case kilometers
        /// Minutes after 18.00.
        case clock
        case yesNo
        /// Kept 10 to 100 and shown 1 to 10.
        case mood
    }

    /// The server's name for it, or the id of one of the person's own.
    public var id: String
    public var name: String
    public var group: Group
    var unit: String
    var form: Form
    /// Kept as a measurement with a name, and asked for by its id.
    var isMeasurement: Bool

    init(
        _ id: String, _ name: String, _ group: Group, _ unit: String = "", _ form: Form? = nil,
        isMeasurement: Bool = false
    ) {
        self.isMeasurement = isMeasurement
        self.id = id
        self.name = name
        self.group = group
        self.unit = unit
        self.form = form ?? .number(decimals: 0)
    }

    /// What is drawn, in the unit `unitOnAxis` names.
    public func drawn(_ stored: Double) -> Double {
        switch form {
        case .mood: stored / 10
        case .minutes: stored / 60
        case .kilometers: stored / 1000
        default: stored
        }
    }

    public var unitOnAxis: String {
        switch form {
        case .hours, .minutes: "timer"
        case .kilometers: "km"
        case .mood: "1-10"
        case .clock: "minutter efter kl. 18"
        default: unit
        }
    }

    public func text(_ stored: Double) -> String {
        func number(_ value: Double, _ decimals: Int) -> String {
            value.formatted(
                .number.precision(.fractionLength(0...decimals)).locale(Locale(identifier: "da_DK")))
        }
        func time(_ minutes: Double) -> String {
            let minutes = Int(minutes.rounded())
            return minutes < 60 ? "\(minutes) min" : "\(minutes / 60) t \(minutes % 60) min"
        }
        switch form {
        case .number(let decimals):
            return unit.isEmpty ? number(stored, decimals) : "\(number(stored, decimals)) \(unit)"
        case .hours: return time(stored * 60)
        case .minutes: return time(stored)
        case .kilometers: return "\(number(stored / 1000, 1)) km"
        case .mood: return "\(number(stored / 10, 1)) af 10"
        case .yesNo: return stored > 0 ? "Ja" : "Nej"
        case .clock:
            let minutes = ((Int(stored.rounded()) + 18 * 60) % 1440 + 1440) % 1440
            let rest = minutes % 60
            return "kl. \(minutes / 60).\(rest < 10 ? "0" : "")\(rest)"
        }
    }

    /// Everything the server can tell about a day.
    public static let all: [Value] = [
        .init("calories", "Kalorier", .food, "kcal"),
        .init("protein", "Protein", .food, "g", .number(decimals: 1)),
        .init("carbs", "Kulhydrat", .food, "g", .number(decimals: 1)),
        .init("fat", "Fedt", .food, "g", .number(decimals: 1)),
        .init("fiber", "Fibre", .food, "g", .number(decimals: 1)),
        .init("sugars", "Sukker", .food, "g", .number(decimals: 1)),
        .init("saturatedFat", "Mættet fedt", .food, "g", .number(decimals: 1)),
        .init("polyunsaturatedFat", "Flerumættet fedt", .food, "g", .number(decimals: 1)),
        .init("monounsaturatedFat", "Enkeltumættet fedt", .food, "g", .number(decimals: 1)),
        .init("transFat", "Transfedt", .food, "g", .number(decimals: 1)),
        .init("cholesterol", "Kolesterol", .food, "mg"),
        .init("sodium", "Natrium", .food, "mg"),
        .init("potassium", "Kalium", .food, "mg"),
        .init("calcium", "Calcium", .food, "mg"),
        .init("iron", "Jern", .food, "mg", .number(decimals: 1)),
        .init("vitaminA", "A-vitamin", .food, "µg"),
        .init("vitaminC", "C-vitamin", .food, "mg"),
        .init("water", "Vand", .food, "ml"),
        .init("caffeine", "Koffein", .food, "mg"),
        .init("alcohol", "Alkohol", .food, "g", .number(decimals: 1)),
        .init("fastingHours", "Faste", .food, "", .hours),

        .init("weight", "Vægt", .body, "kg", .number(decimals: 1)),
        .init("weightTrend", "Vægt, udjævnet", .body, "kg", .number(decimals: 1)),
        .init("bodyFat", "Fedtprocent", .body, "%", .number(decimals: 1)),
        .init("muscleMass", "Muskelmasse", .body, "kg", .number(decimals: 1)),
        .init("boneMass", "Knoglemasse", .body, "kg", .number(decimals: 1)),
        .init("bodyWater", "Kropsvand", .body, "%", .number(decimals: 1)),
        .init("waist", "Talje", .body, "cm", .number(decimals: 1)),
        .init("hips", "Hofter", .body, "cm", .number(decimals: 1)),
        .init("neck", "Hals", .body, "cm", .number(decimals: 1)),
        .init("bmr", "Hvileforbrænding", .body, "kcal"),
        .init("expenditure", "Forbrænding, anslået", .body, "kcal"),

        .init("steps", "Skridt", .activity),
        .init("floorsAscended", "Etager", .activity),
        .init("bodyBatteryMax", "Energi, højest", .activity),
        .init("bodyBatteryMin", "Energi, lavest", .activity),
        .init("bodyBatteryCharged", "Energi, opladet", .activity),
        .init("bodyBatteryDrained", "Energi, brugt", .activity),

        .init("workoutCount", "Antal træninger", .training),
        .init("workoutMinutes", "Træningstid", .training, "", .minutes),
        .init("cardioMinutes", "Kondition", .training, "", .minutes),
        .init("exerciseCalories", "Forbrændt ved træning", .training, "kcal"),
        .init("exerciseDistance", "Distance", .training, "km", .number(decimals: 1)),
        .init("elevationGain", "Højdemeter", .training, "m"),
        .init("strengthVolume", "Løftet i alt", .training, "kg"),
        .init("trainingLoad", "Træningsbelastning", .training, "", .number(decimals: 1)),
        .init("acuteTrainingLoad", "Belastning, kort sigt", .training, "", .number(decimals: 1)),
        .init("chronicTrainingLoad", "Belastning, lang sigt", .training, "", .number(decimals: 1)),
        .init("acwrRatio", "Belastning, forhold", .training, "", .number(decimals: 2)),
        .init("readinessScore", "Parathed", .training),

        .init("timeAsleep", "Søvn", .sleep, "", .hours),
        .init("sleepScore", "Søvnscore", .sleep),
        .init("bedtime", "Sengetid", .sleep, "", .clock),
        .init("bedtimeConsistency", "Udsving i sengetid", .sleep, "", .minutes),
        .init("deepSleepMinutes", "Dyb søvn", .sleep, "", .minutes),
        .init("remSleepMinutes", "REM-søvn", .sleep, "", .minutes),
        .init("lightSleepMinutes", "Let søvn", .sleep, "", .minutes),
        .init("awakeSleepMinutes", "Vågen om natten", .sleep, "", .minutes),
        .init("sleepEfficiency", "Søvneffektivitet", .sleep, "%"),
        .init("awakeCount", "Opvågninger", .sleep),
        .init("restlessMoments", "Urolige øjeblikke", .sleep),
        .init("sleepStress", "Stress under søvn", .sleep),
        .init("respirationRate", "Vejrtrækninger i minuttet", .sleep, "", .number(decimals: 1)),
        .init("spo2", "Ilt i blodet", .sleep, "%", .number(decimals: 1)),
        .init("lowestSpo2", "Ilt i blodet, lavest", .sleep, "%", .number(decimals: 1)),

        .init("restingHeartRate", "Hvilepuls", .heart, "slag/min"),
        .init("overnightHrv", "Pulsvariation om natten", .heart, "ms"),
        .init("vo2Max", "Kondital", .heart, "", .number(decimals: 1)),
        .init("systolic", "Blodtryk, øverste tal", .heart, "mmHg"),
        .init("diastolic", "Blodtryk, nederste tal", .heart, "mmHg"),
        .init("cuffPulse", "Puls ved blodtryk", .heart, "slag/min"),

        .init("mood", "Humør", .mind, "", .mood),
        .init("energy", "Energi", .mind, "af 5", .number(decimals: 1)),
        .init("focus", "Fokus", .mind, "af 5", .number(decimals: 1)),
        .init("stressLevel", "Stress", .mind),
        .init("maxStressLevel", "Stress, højest", .mind),
        .init("meditated", "Mediteret", .mind, "", .yesNo),
        .init("meditationMinutes", "Meditation", .mind, "", .minutes),
        .init("meditationSessions7d", "Meditationer på 7 dage", .mind),

        .init("bloodGlucose", "Blodsukker", .care, "mg/dl"),
        .init("bodyTemperature", "Temperatur", .care, "°C", .number(decimals: 1)),
        .init("medicationDoses", "Medicin, doser", .care),
        .init("medicationAdherence", "Medicin taget som planlagt", .care, "%"),
        .init("glp1DoseMg", "GLP-1", .care, "mg", .number(decimals: 2)),
        .init("symptomCount", "Symptomer", .care),
        .init("symptomSeverity", "Symptomer, styrke", .care, "", .number(decimals: 1)),
        .init("peakSymptomSeverity", "Symptomer, værst", .care, "", .number(decimals: 1)),
        .init("oralCareSessions", "Tandbørstninger", .care),
        .init("brushingMinutes", "Tid med tandbørsten", .care, "", .minutes),
    ]
}

extension Value {
    /// Some of what comes from Apple Health is kept under the name it was sent
    /// with.
    static func fromHealth(_ name: String, id: String) -> Value? {
        func value(
            _ name: String, _ group: Group, _ unit: String = "", _ form: Form? = nil
        ) -> Value {
            Value(id, name, group, unit, form, isMeasurement: true)
        }
        switch name {
        case "distance": return value("Gået og løbet", .activity, "", .kilometers)
        case "floors_climbed": return value("Etager gået op", .activity)
        case "resting_heart_rate": return value("Hvilepuls fra Apple Health", .heart, "slag/min")
        case "body_temperature":
            return value("Temperatur fra Apple Health", .care, "°C", .number(decimals: 1))
        default: break
        }
        let ends = ["_min": "lavest", "_max": "højest", "_avg": "gennemsnit"]
        guard let end = ends[String(name.suffix(4))] else { return nil }
        switch name.dropLast(4) {
        case "heart_rate": return value("Puls, \(end)", .heart, "slag/min")
        case "HRV_SDNN": return value("Pulsvariation, \(end)", .heart, "ms")
        case "respiratory_rate":
            return value("Vejrtrækninger i minuttet, \(end)", .care, "", .number(decimals: 1))
        case "blood_oxygen_saturation":
            return value("Ilt i blodet, \(end)", .care, "%", .number(decimals: 1))
        default: return nil
        }
    }
}

/// What a value was on the days it was kept.
public struct Series: Sendable, Equatable, Identifiable, Hashable {
    public struct Point: Sendable, Equatable, Hashable, Identifiable {
        /// Such as "2026-10-04", which also sorts by time.
        public var day: String
        public var value: Double
        public var id: String { day }

        public var date: Date { Day.date(day) ?? .distantPast }
    }

    public var value: Value
    /// Oldest first.
    public var points: [Point]

    public init(value: Value, points: [Point]) {
        self.value = value
        self.points = points
    }

    public var id: String { value.id }

    /// What is shown for a day: that day's own, or the latest before it.
    public func latest(upTo day: String) -> Point? { points.last { $0.day <= day } }

    public var average: Double? {
        points.isEmpty ? nil : points.reduce(0) { $0 + $1.value } / Double(points.count)
    }
}

/// A day on the calendar, as the server writes it.
public enum Day {
    public static func text(_ date: Date, calendar: Calendar = .current) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return [parts.year ?? 0, parts.month ?? 0, parts.day ?? 0]
            .map { $0 < 10 ? "0\($0)" : "\($0)" }
            .joined(separator: "-")
    }

    /// Noon, so no clock change moves it to another day.
    public static func date(_ text: String, calendar: Calendar = .current) -> Date? {
        let parts = text.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        return calendar.date(
            from: DateComponents(year: parts[0], month: parts[1], day: parts[2], hour: 12))
    }
}

/// What was logged on one day.
public struct DayLog: Sendable, Equatable {
    public struct Meal: Sendable, Equatable, Identifiable {
        public var name: String
        public var foods: [Entry]
        public var id: String { name }
        public var calories: Double { foods.reduce(0) { $0 + $1.calories } }
    }

    public struct Entry: Sendable, Equatable, Identifiable {
        public var id: String
        public var name: String
        /// Such as "1 portion" or "45 min".
        public var amount: String
        public var calories: Double
    }

    public var eaten: Double
    public var burned: Double
    public var goal: Double
    public var meals: [Meal]
    public var workouts: [Entry]

    /// Reads `GET /api/daily-summary`.
    init(_ summary: JSONValue) {
        let balance = summary["calorieBalance"]
        eaten = balance?["eaten"]?.double ?? 0
        burned = balance?["burned"]?.double ?? 0
        goal = balance?["goal"]?.double ?? 0
        var meals: [Meal] = []
        for (index, row) in (summary["foodEntries"]?.array ?? []).enumerated() {
            let serving = row["serving_size"]?.double ?? 0
            let quantity = row["quantity"]?.double ?? 0
            let amount = quantity.formatted(
                .number.precision(.fractionLength(0...1)).locale(Locale(identifier: "da_DK")))
            let entry = Entry(
                id: row["id"]?.string ?? "\(index)", name: row["food_name"]?.string ?? "Mad",
                amount: "\(amount) \(row["unit"]?.string ?? "")",
                calories: serving > 0 ? (row["calories"]?.double ?? 0) * quantity / serving : 0)
            let name = Self.mealName(row["meal_type"]?.string ?? "")
            if let index = meals.firstIndex(where: { $0.name == name }) {
                meals[index].foods.append(entry)
            } else {
                meals.append(Meal(name: name, foods: [entry]))
            }
        }
        let order = ["Morgenmad", "Frokost", "Aftensmad", "Snacks"]
        self.meals = meals.enumerated().sorted {
            let first = order.firstIndex(of: $0.element.name) ?? order.count
            let second = order.firstIndex(of: $1.element.name) ?? order.count
            return (first, $0.offset) < (second, $1.offset)
        }.map(\.element)
        // What the watch counted outside workouts is a row of its own, and is
        // in `burned`.
        let sessions = (summary["exerciseSessions"]?.array ?? [])
            .filter { $0["name"]?.string != "Active Calories" }
        workouts = sessions.enumerated().map { index, row in
            let parts = row["exercises"]?.array ?? []
            func sum(_ total: String, _ part: String) -> Double {
                row[total]?.double ?? row[part]?.double
                    ?? parts.reduce(0) { $0 + ($1[part]?.double ?? 0) }
            }
            let minutes = Int(sum("total_duration_minutes", "duration_minutes").rounded())
            return Entry(
                id: row["id"]?.string ?? "\(index)", name: row["name"]?.string ?? "Træning",
                amount: minutes > 0 ? "\(minutes) min" : "",
                calories: sum("total_calories_burned", "calories_burned"))
        }
    }

    private static func mealName(_ type: String) -> String {
        switch type.lowercased() {
        case "breakfast": "Morgenmad"
        case "lunch": "Frokost"
        case "dinner": "Aftensmad"
        case "snacks", "snack": "Snacks"
        default: type.isEmpty ? "Andet" : type
        }
    }
}

extension SparkyAPI {
    public func dayLog(_ day: String) async throws -> DayLog {
        DayLog(try await call("GET", "/api/daily-summary", query: ["date": day]))
    }

    /// The server takes this many at a time.
    private static let valuesAtATime = 12
    private static let ownAtATime = 6

    /// Everything kept in the period, in the order it is shown. What was never
    /// written down is left out. Fails only when nothing could be read.
    public func series(from start: String, to end: String) async throws -> [Series] {
        let own = (try? await ownValues()) ?? []
        let requests =
            Self.chunks(of: Value.all, by: Self.valuesAtATime).map { ("metrics", $0) }
            + Self.chunks(of: own, by: Self.ownAtATime).map { ("categories", $0) }
        let results = await withTaskGroup(of: (Int, Result<[Series], any Error>).self) { group in
            for (index, (kind, values)) in requests.enumerated() {
                group.addTask {
                    do {
                        return (
                            index,
                            .success(
                                try await series(of: values, kind: kind, from: start, to: end))
                        )
                    } catch { return (index, .failure(error)) }
                }
            }
            var results: [(Int, Result<[Series], any Error>)] = []
            for await result in group { results.append(result) }
            return results.sorted { $0.0 < $1.0 }.map(\.1)
        }
        let read = results.compactMap { try? $0.get() }
        if read.isEmpty, let first = results.first { _ = try first.get() }
        return read.flatMap(\.self)
    }

    /// One value over a longer period.
    public func series(
        of value: Value, from start: String, to end: String
    ) async throws -> Series {
        let kind = value.isMeasurement ? "categories" : "metrics"
        return try await series(of: [value], kind: kind, from: start, to: end).first
            ?? Series(value: value, points: [])
    }

    private func series(
        of values: [Value], kind: String, from start: String, to end: String
    ) async throws -> [Series] {
        let answer = try await call(
            "GET", "/api/v2/custom-reports/data",
            query: [
                kind: values.map(\.id).joined(separator: ","), "startDate": start, "endDate": end,
            ])
        return values.compactMap { value in
            let found = answer[kind]?[value.id]
            let days = (kind == "categories" ? found?["days"] : found)?.object ?? [:]
            let points = days.compactMap { day, number in
                number.double.map { Series.Point(day: day, value: $0) }
            }
            // A line of zeros says only that it is not in use.
            guard points.contains(where: { $0.value != 0 }) else { return nil }
            return Series(value: value, points: points.sorted { $0.day < $1.day })
        }
    }

    private func ownValues() async throws -> [Value] {
        let rows = try await call("GET", "/api/measurements/custom-categories")
        return (rows.array ?? []).compactMap { row in
            // The server already has the last one among its own values.
            guard let id = row["id"]?.string, let name = row["name"]?.string,
                (row["data_type"]?.string ?? "numeric") == "numeric", name != "vo2_max"
            else { return nil }
            return Value.fromHealth(name, id: id)
                ?? Value(
                    id, row["display_name"]?.string ?? name, .own,
                    row["measurement_type"]?.string ?? "", .number(decimals: 2),
                    isMeasurement: true)
        }
    }

    private static func chunks(of values: [Value], by size: Int) -> [[Value]] {
        stride(from: 0, to: values.count, by: size).map {
            Array(values[$0..<min($0 + size, values.count)])
        }
    }
}
