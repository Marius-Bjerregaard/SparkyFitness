import Foundation
import HealthKit
import SparkyKit

/// Reads Apple Health and sends it to the server. Nothing is written back.
/// iOS does not say what the person has allowed: what is not allowed looks
/// empty, and empty is never sent.
@MainActor
enum HealthSync {
    static let isAvailable = HKHealthStore.isHealthDataAvailable()
    static let isOnKey = "healthIsOn"
    private static let lastKey = "healthLastSent"
    private static let store = HKHealthStore()
    private static var isRunning = false

    static var isOn: Bool { UserDefaults.standard.bool(forKey: isOnKey) }

    /// Shows what Apple Health asks the first time, and starts.
    static func turnOn(_ api: SparkyAPI) async throws {
        try await store.requestAuthorization(toShare: [], read: readTypes)
        UserDefaults.standard.set(true, forKey: isOnKey)
        do { try await send(to: api) } catch {
            turnOff()
            throw error
        }
    }

    static func turnOff() {
        UserDefaults.standard.removeObject(forKey: isOnKey)
        UserDefaults.standard.removeObject(forKey: lastKey)
    }

    /// Whole days from the last time it went well, and today so far. Returns
    /// whether anything was sent.
    @discardableResult
    static func send(to api: SparkyAPI, ifOlderThan age: TimeInterval = 0) async throws -> Bool {
        guard isOn, !isRunning else { return false }
        let now = Date.now
        let last = UserDefaults.standard.object(forKey: lastKey) as? Date
        if let last, now.timeIntervalSince(last) < age { return false }
        isRunning = true
        defer { isRunning = false }
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: now)
        // A watch can be a day behind with what it hands over.
        let since = last.map { calendar.dateComponents([.day], from: $0, to: now).day ?? 0 } ?? 12
        let start = calendar.date(byAdding: .day, value: -min(since + 2, 30), to: today) ?? today
        await api.setTimezoneIfMissing()
        let reader = HealthReader(store: store, start: start, end: now)
        let numbers = try await reader.numbers(usesMoveRing: try await api.usesMoveRing())
        let nights = try await reader.nights()
        let workouts = try await reader.workouts()
        // Turned off or logged out meanwhile.
        guard isOn else { return false }
        try await api.send(numbers: numbers, nights: nights, workouts: workouts)
        UserDefaults.standard.set(now, forKey: lastKey)
        return true
    }

    private static var readTypes: Set<HKObjectType> {
        var types: Set<HKObjectType> = [
            HKCategoryType(.sleepAnalysis), HKWorkoutType.workoutType(),
            HKObjectType.activitySummaryType(),
            HKQuantityType(.distanceCycling), HKQuantityType(.distanceSwimming),
        ]
        for sum in HealthReader.sums { types.insert(HKQuantityType(sum.id)) }
        for range in HealthReader.ranges { types.insert(HKQuantityType(range.id)) }
        for reading in HealthReader.readings { types.insert(HKQuantityType(reading.id)) }
        return types
    }
}

private struct HealthReader: Sendable {
    struct Kind: Sendable {
        var id: HKQuantityTypeIdentifier
        /// The server's name and unit.
        var type: String
        var unit: String
        var healthUnit: @Sendable () -> HKUnit
        /// Percent are a fraction in Apple Health.
        var factor = 1.0
    }

    static let sums: [Kind] = [
        Kind(id: .stepCount, type: "step", unit: "count", healthUnit: { .count() }),
        Kind(
            id: .activeEnergyBurned, type: "active_calories", unit: "kcal",
            healthUnit: { .kilocalorie() }),
        Kind(id: .distanceWalkingRunning, type: "distance", unit: "m", healthUnit: { .meter() }),
        Kind(id: .flightsClimbed, type: "floors_climbed", unit: "count", healthUnit: { .count() }),
    ]

    static let ranges: [Kind] = [
        Kind(id: .heartRate, type: "heart_rate", unit: "bpm", healthUnit: { .perMinute }),
        Kind(
            id: .heartRateVariabilitySDNN, type: "HRV_SDNN", unit: "ms",
            healthUnit: { .secondUnit(with: .milli) }),
        Kind(
            id: .respiratoryRate, type: "respiratory_rate", unit: "breaths/min",
            healthUnit: { .perMinute }),
        Kind(
            id: .oxygenSaturation, type: "blood_oxygen_saturation", unit: "percent",
            healthUnit: { .percent() }, factor: 100),
    ]

    static let readings: [Kind] = [
        Kind(id: .bodyMass, type: "weight", unit: "kg", healthUnit: { .gramUnit(with: .kilo) }),
        Kind(
            id: .bodyFatPercentage, type: "body_fat", unit: "%", healthUnit: { .percent() },
            factor: 100),
        Kind(
            id: .restingHeartRate, type: "resting_heart_rate", unit: "bpm",
            healthUnit: { .perMinute }),
        Kind(
            id: .vo2Max, type: "vo2_max", unit: "ml/kg/min",
            healthUnit: { HKUnit(from: "ml/kg*min") }),
        Kind(
            id: .bodyTemperature, type: "body_temperature", unit: "celsius",
            healthUnit: { .degreeCelsius() }),
    ]

    /// Marks on what the official app wrote here from the diary. Read again, it
    /// would count twice.
    private static let writtenFromDiary = [
        "SparkyExerciseWriteback", "SparkyBodyWriteback", "SparkyVo2MaxWriteback",
        "SparkyFitnessSessionId",
    ]

    let store: HKHealthStore
    /// A midnight.
    let start: Date
    let end: Date

    private func period(from start: Date? = nil) -> NSPredicate {
        HKQuery.predicateForSamples(withStart: start ?? self.start, end: end)
    }

    // MARK: Numbers

    func numbers(usesMoveRing: Bool) async throws -> [JSONValue] {
        var result: [JSONValue] = []
        let ring = usesMoveRing ? try await moveRing() : [:]
        for kind in Self.sums {
            for (day, sum) in try await days(of: kind, .cumulativeSum) {
                let value = sum.sumQuantity()?.doubleValue(for: kind.healthUnit()) ?? 0
                let isEnergy = kind.type == "active_calories"
                let shown = ((isEnergy ? ring[day] : nil) ?? value).rounded()
                if shown > 0 { result.append(HealthRecord.day(kind.type, kind.unit, shown, on: day)) }
            }
        }
        for kind in Self.ranges {
            let options: HKStatisticsOptions = [.discreteMin, .discreteMax, .discreteAverage]
            for (day, range) in try await days(of: kind, options) {
                let values = [
                    ("min", range.minimumQuantity()), ("max", range.maximumQuantity()),
                    ("avg", range.averageQuantity()),
                ]
                for (name, quantity) in values {
                    guard let quantity else { continue }
                    let value = quantity.doubleValue(for: kind.healthUnit()) * kind.factor
                    result.append(
                        HealthRecord.day(
                            "\(kind.type)_\(name)", kind.unit, (value * 100).rounded() / 100,
                            on: day))
                }
            }
        }
        for kind in Self.readings {
            let samples = try await HKSampleQueryDescriptor(
                predicates: [
                    .quantitySample(type: HKQuantityType(kind.id), predicate: period())
                ],
                sortDescriptors: [SortDescriptor(\.startDate)]
            ).result(for: store)
            result += HealthRecord.readings(
                kind.type, kind.unit,
                samples.filter { $0.startDate >= start && !Self.isFromDiary($0) }.map {
                    ($0.startDate, $0.quantity.doubleValue(for: kind.healthUnit()) * kind.factor)
                })
        }
        return result
    }

    /// Apple Health itself leaves out what a phone and a watch both counted.
    private func days(
        of kind: Kind, _ options: HKStatisticsOptions
    ) async throws -> [(String, HKStatistics)] {
        let isFromDiary = HKQuery.predicateForObjects(
            withMetadataKey: "SparkyExerciseWriteback")
        let predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
            period(), NSCompoundPredicate(notPredicateWithSubpredicate: isFromDiary),
        ])
        let collection = try await HKStatisticsCollectionQueryDescriptor(
            predicate: .quantitySample(type: HKQuantityType(kind.id), predicate: predicate),
            options: options, anchorDate: start, intervalComponents: DateComponents(day: 1)
        ).result(for: store)
        return collection.statistics().filter { $0.startDate >= start }
            .map { (Day.text($0.startDate), $0) }
    }

    /// The red ring of each day, which can be set apart from the sum.
    private func moveRing() async throws -> [String: Double] {
        let calendar = Calendar.current
        func components(_ date: Date) -> DateComponents {
            var parts = calendar.dateComponents([.year, .month, .day], from: date)
            parts.calendar = calendar
            return parts
        }
        let predicate = HKQuery.predicate(
            forActivitySummariesBetweenStart: components(start), end: components(end))
        let summaries = try await HKActivitySummaryQueryDescriptor(predicate: predicate)
            .result(for: store)
        var result: [String: Double] = [:]
        for summary in summaries {
            let value = summary.activeEnergyBurned.doubleValue(for: .kilocalorie())
            let date = calendar.date(from: summary.dateComponents(for: calendar))
            if value > 0, let date { result[Day.text(date)] = value }
        }
        return result
    }

    private static func isFromDiary(_ sample: HKSample) -> Bool {
        writtenFromDiary.contains { sample.metadata?[$0] != nil }
    }

    private static func timeZone(_ sample: HKSample) -> String? {
        sample.metadata?[HKMetadataKeyTimeZone] as? String
    }

    // MARK: Sleep and workouts

    func nights() async throws -> [JSONValue] {
        // The first night began the evening before.
        let evening = start.addingTimeInterval(-18 * 3600)
        let samples = try await HKSampleQueryDescriptor(
            predicates: [
                .categorySample(
                    type: HKCategoryType(.sleepAnalysis), predicate: period(from: evening))
            ],
            sortDescriptors: [SortDescriptor(\.startDate)]
        ).result(for: store)
        return SleepSample.nights(
            samples.compactMap { sample in
                let stage: SleepSample.Stage? =
                    switch HKCategoryValueSleepAnalysis(rawValue: sample.value) {
                    case .inBed: .inBed
                    case .asleepUnspecified: .asleep
                    case .awake: .awake
                    case .asleepCore: .light
                    case .asleepDeep: .deep
                    case .asleepREM: .rem
                    default: nil
                    }
                return stage.map {
                    SleepSample(
                        start: sample.startDate, end: sample.endDate, stage: $0,
                        timeZone: Self.timeZone(sample))
                }
            }, endingAfter: start)
    }

    func workouts() async throws -> [JSONValue] {
        let found = try await HKSampleQueryDescriptor(
            predicates: [.workout(period())], sortDescriptors: [SortDescriptor(\.startDate)]
        ).result(for: store)
        let meters: [HKQuantityTypeIdentifier] = [
            .distanceWalkingRunning, .distanceCycling, .distanceSwimming, .distanceWheelchair,
            .distanceDownhillSnowSports,
        ]
        return HealthWorkout.records(
            found.filter { !Self.isFromDiary($0) }.map { workout in
                func sum(_ id: HKQuantityTypeIdentifier, _ unit: HKUnit) -> Double {
                    workout.statistics(for: HKQuantityType(id))?.sumQuantity()?
                        .doubleValue(for: unit) ?? 0
                }
                let source = workout.sourceRevision.source.bundleIdentifier
                let isSparkyWatch =
                    source.contains(".SparkyFitnessMobile") && source.hasSuffix(".watchkitapp")
                let isIndoor = workout.metadata?[HKMetadataKeyIndoorWorkout] as? Bool ?? false
                return HealthWorkout(
                    id: workout.uuid, activity: Int(workout.workoutActivityType.rawValue),
                    start: workout.startDate, end: workout.endDate, seconds: workout.duration,
                    calories: sum(.activeEnergyBurned, .kilocalorie()),
                    meters: meters.lazy.map { sum($0, .meter()) }.first { $0 > 0 } ?? 0,
                    steps: sum(.stepCount, .count()), timeZone: Self.timeZone(workout),
                    isIndoorOnSparkyWatch: isSparkyWatch ? isIndoor : nil)
            }, from: start)
    }
}

extension HKUnit {
    fileprivate static var perMinute: HKUnit { .count().unitDivided(by: .minute()) }
}
