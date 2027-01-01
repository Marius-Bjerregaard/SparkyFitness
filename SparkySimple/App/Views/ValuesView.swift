import Charts
import SparkyKit
import SwiftUI

/// Everything SparkyFitness knows about a day: meals, workouts and every value
/// that is kept, each with its own history.
struct ValuesView: View {
    let session: Session
    @Environment(\.dismiss) private var dismiss
    @State private var date = Date.now
    @State private var log: DayLog?
    @State private var series: [Series]?
    @State private var problem: String?

    private var day: String { Day.text(date) }
    private var isToday: Bool { Calendar.current.isDateInToday(date) }

    var body: some View {
        NavigationStack {
            List {
                if let problem {
                    Section { Text(problem).foregroundStyle(.quiet) }
                }
                if let log { logged(log) }
                if let series { values(series) }
            }
            .overlay { if log == nil, series == nil, problem == nil { ProgressView() } }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .navigationDestination(for: Series.self) { series in
                ValueView(session: session, value: series.value, recent: series)
            }
            .toolbar {
                ToolbarItemGroup(placement: .topBarLeading) {
                    Button("Dagen før", systemImage: "chevron.left") { move(-1) }
                    Button("Dagen efter", systemImage: "chevron.right") { move(1) }
                        .disabled(isToday)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Færdig", role: .close) { dismiss() }
                }
            }
            .task(id: day) { await load() }
            .refreshable { await load() }
        }
    }

    private var title: String {
        if isToday { return "I dag" }
        if Calendar.current.isDateInYesterday(date) { return "I går" }
        return date.formatted(.dateTime.weekday(.abbreviated).day().month())
    }

    private func move(_ days: Int) {
        date = Calendar.current.date(byAdding: .day, value: days, to: date) ?? date
    }

    /// The history reaches 90 days back from the day shown, so an old day still
    /// has the value that was the latest then.
    private func load() async {
        let day = day
        log = nil
        problem = nil
        let start = Calendar.current.date(byAdding: .day, value: -89, to: date) ?? date
        async let logged = session.api.dayLog(day)
        async let found = session.api.series(from: Day.text(start), to: day)
        do {
            let logged = try await logged
            guard !Task.isCancelled else { return }
            log = logged
            let found = try await found
            guard !Task.isCancelled else { return }
            series = found
        } catch {
            if !Task.isCancelled, !(error is CancellationError) {
                problem = error.localizedDescription
            }
        }
    }

    // MARK: The day

    @ViewBuilder private func logged(_ log: DayLog) -> some View {
        Section("Energi") {
            LabeledContent("Spist", value: kcal(log.eaten))
            LabeledContent("Forbrændt", value: kcal(log.burned))
            if log.goal > 0 { LabeledContent("Mål", value: kcal(log.goal)) }
        }
        ForEach(log.meals) { meal in
            Section {
                ForEach(meal.foods) { row($0) }
            } header: {
                HStack {
                    Text(meal.name)
                    Spacer()
                    Text(kcal(meal.calories))
                }
            }
        }
        if !log.workouts.isEmpty {
            Section("Dagens træning") { ForEach(log.workouts) { row($0) } }
        }
    }

    private func row(_ entry: DayLog.Entry) -> some View {
        LabeledContent {
            Text(kcal(entry.calories))
        } label: {
            Text(entry.name)
            if !entry.amount.isEmpty { Text(entry.amount) }
        }
    }

    private func kcal(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(0))) + " kcal"
    }

    // MARK: The values

    @ViewBuilder private func values(_ series: [Series]) -> some View {
        ForEach(Value.Group.allCases, id: \.self) { group in
            let rows = series.filter { $0.value.group == group && $0.latest(upTo: day) != nil }
            if !rows.isEmpty {
                Section(group.rawValue) {
                    ForEach(rows) { series in
                        NavigationLink(value: series) { ValueRow(series: series, day: day) }
                    }
                }
            }
        }
        if series.isEmpty {
            Section {
                Text("Når du har skrevet noget ind, kan du følge det her.")
                    .foregroundStyle(.quiet)
            }
        }
    }
}

private struct ValueRow: View {
    let series: Series
    let day: String

    var body: some View {
        if let latest = series.latest(upTo: day) {
            HStack {
                VStack(alignment: .leading) {
                    Text(series.value.name)
                    if latest.day != day {
                        Text(latest.date, format: .dateTime.day().month())
                            .font(.caption)
                            .foregroundStyle(.quiet)
                    }
                }
                Spacer()
                if series.points.count > 1 {
                    Chart(series.points) { point in
                        LineMark(
                            x: .value("Dag", point.date, unit: .day),
                            y: .value(series.value.name, series.value.drawn(point.value)))
                    }
                    .chartXAxis(.hidden)
                    .chartYAxis(.hidden)
                    .chartYScale(domain: .automatic(includesZero: false))
                    .frame(width: 56, height: 24)
                    .accessibilityHidden(true)
                }
                Text(series.value.text(latest.value))
                    .foregroundStyle(.quiet)
                    .monospacedDigit()
            }
            .accessibilityElement(children: .combine)
        }
    }
}

/// One value over time.
private struct ValueView: View {
    let session: Session
    let value: Value
    @State var recent: Series
    @State private var days = 30
    @State private var problem: String?

    /// Whole days up to and with today.
    private var period: ClosedRange<Date> {
        let today = Calendar.current.startOfDay(for: .now)
        let start = Calendar.current.date(byAdding: .day, value: 1 - days, to: today) ?? today
        return start...(Calendar.current.date(byAdding: .day, value: 1, to: today) ?? .now)
    }

    private var shown: Series {
        let first = Day.text(period.lowerBound)
        return Series(value: value, points: recent.points.filter { $0.day >= first })
    }

    var body: some View {
        let shown = shown
        List {
            Section {
                Picker("Periode", selection: $days) {
                    Text("Uge").tag(7)
                    Text("Måned").tag(30)
                    Text("3 mdr.").tag(90)
                    Text("År").tag(365)
                }
                .pickerStyle(.segmented)
                .listRowSeparator(.hidden)
                if shown.points.isEmpty {
                    Text("Der er ingen tal i den periode.").foregroundStyle(.quiet)
                } else {
                    Chart(shown.points) { point in
                        LineMark(
                            x: .value("Dag", point.date, unit: .day),
                            y: .value(value.name, value.drawn(point.value)))
                        PointMark(
                            x: .value("Dag", point.date, unit: .day),
                            y: .value(value.name, value.drawn(point.value))
                        )
                        .symbolSize(shown.points.count > 60 ? 0 : 20)
                    }
                    .chartYScale(domain: .automatic(includesZero: false))
                    .chartXScale(domain: period)
                    .chartYAxisLabel(value.unitOnAxis)
                    .frame(height: 220)
                    .padding(.vertical, 8)
                }
                if let average = shown.average, shown.points.count > 1 {
                    LabeledContent("Gennemsnit", value: value.text(average))
                }
                if let problem { Text(problem).foregroundStyle(.quiet) }
            }
            Section {
                ForEach(shown.points.reversed()) { point in
                    LabeledContent(
                        point.date.formatted(.dateTime.day().month().year()),
                        value: value.text(point.value))
                }
            }
        }
        .navigationTitle(value.name)
        .navigationBarTitleDisplayMode(.inline)
        .task {
            let start = Calendar.current.date(byAdding: .day, value: -364, to: .now) ?? .now
            do {
                recent = try await session.api.series(
                    of: value, from: Day.text(start), to: Day.text(.now))
            } catch {
                if !(error is CancellationError) { problem = error.localizedDescription }
            }
        }
    }
}
