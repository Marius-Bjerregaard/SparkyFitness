import SparkyKit
import SwiftUI

struct SettingsView: View {
    let session: Session
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var problem: String?
    @State private var asksToClear = false
    @State private var isMuted = false
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase

    private static let coachDetails = [
        ("daily_outlook", "Om morgenen", "Et kort blik på dagen"),
        ("nutrition", "Om mad", "En hjælpende hånd i løbet af dagen"),
        ("weekly_review", "Om ugen", "Et tilbageblik en gang om ugen"),
    ]

    var body: some View {
        NavigationStack {
            Form {
                if let coach = session.coach {
                    Section {
                        Toggle("Altid venlig", isOn: saving(coach.isKind) { try await session.setKindTone($0) })
                    } footer: {
                        Text("Sparky skælder aldrig ud og gør dig aldrig skamfuld. Det gælder også på hjemmesiden og i den officielle app.")
                    }
                    Section {
                        ForEach(Self.coachDetails, id: \.0) { key, title, detail in
                            let isOn = coach.featureIsOn
                                && coach.coaches.contains { $0.builtinKey == key && $0.isOn }
                            Toggle(isOn: saving(isOn) { try await session.setCoach(key, on: $0) }) {
                                Text(title)
                                Text(detail)
                            }
                        }
                        if isMuted, coach.featureIsOn, coach.coaches.contains(where: \.isOn) {
                            Button("Slå notifikationer til på din iPhone") {
                                if let url = URL(
                                    string: UIApplication.openNotificationSettingsURLString)
                                {
                                    openURL(url)
                                }
                            }
                        }
                    } header: {
                        Text("Sparky må skrive til mig")
                    } footer: {
                        Text(
                            "Beskederne kommer som notifikationer og står også i samtalen. De kan være forsinket, når appen er lukket."
                        )
                    }
                }
                if let fast = session.fastSettings {
                    Section {
                        Toggle(
                            "Start efter aftensmad",
                            isOn: saving(fast.isAutomatic) { try await session.setAutomaticFast($0) })
                        if fast.isAutomatic {
                            Picker(
                                "Længde",
                                selection: saving(fast.hours) { try await session.setFastLength($0) }
                            ) {
                                ForEach(Set(FastSettings.lengths + [fast.hours]).sorted(), id: \.self) {
                                    Text("\($0) timer")
                                }
                            }
                        }
                    } header: {
                        Text("Faste")
                    } footer: {
                        Text("Fasten regnes fra det tidspunkt, du spiste, og begynder forfra, hvis du spiser mere. Glemte du at skrive det ind, så skriv for eksempel \"jeg spiste aftensmad kl. 18\".")
                    }
                }
                if HealthSync.isAvailable {
                    Section {
                        Toggle(
                            "Hent fra Apple Health",
                            isOn: saving(session.healthIsOn) { try await session.setHealth($0) })
                    } footer: {
                        Text("Sender skridt, forbrænding, puls, søvn, vægt og træning til din server, når du åbner appen. Du kan også have det slået til i den officielle app. Har uret optaget en træning, så lad være med også at skrive den i samtalen, for så tæller den to gange.")
                    }
                }
                if let problem {
                    Section { Text(problem).foregroundStyle(.secondary) }
                }
                Section("Konto") {
                    if let name = session.api.account.name {
                        LabeledContent("Logget ind som", value: name)
                    }
                    LabeledContent(
                        "Server",
                        value: session.api.account.server.host() ?? "")
                    Button("Ryd samtalen", role: .destructive) { asksToClear = true }
                        .disabled(session.chat.isBusy)
                        .confirmationDialog(
                            "Ryd samtalen?", isPresented: $asksToClear, titleVisibility: .visible
                        ) {
                            Button("Ryd samtalen", role: .destructive) {
                                Task { await session.chat.clear() }
                                dismiss()
                            }
                        } message: {
                            Text("Samtalen slettes på din server og kan ikke hentes igen. Det, du har skrevet ind i dagbogen, bliver.")
                        }
                    Button("Log ud") {
                        dismiss()
                        model.logOut()
                    }
                }
            }
            .navigationTitle("Indstillinger")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Færdig", role: .close) { dismiss() }
                }
            }
            .task {
                async let fast: Void = session.refreshFastSettings()
                await session.refreshCoach()
                await fast
            }
            .task(id: scenePhase) { isMuted = await CoachNotifier.isMuted() }
        }
    }

    /// A switch that saves on the server and only moves once that worked.
    private func saving<Value: Sendable>(
        _ value: Value, _ save: @escaping (Value) async throws -> Void
    ) -> Binding<Value> {
        Binding(
            get: { value },
            set: { new in
                Task {
                    do {
                        try await save(new)
                        problem = nil
                        isMuted = await CoachNotifier.isMuted()
                    } catch {
                        problem = error.localizedDescription
                    }
                }
            })
    }
}
