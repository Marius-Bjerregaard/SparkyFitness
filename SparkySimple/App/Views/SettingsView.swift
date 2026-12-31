import SparkyKit
import SwiftUI

struct SettingsView: View {
    let session: Session
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var problem: String?
    @State private var asksToClear = false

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
                        Text("Sparky skælder aldrig ud og gør dig aldrig skamfuld. Det gælder også i de andre Sparky-apps.")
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
                    } header: {
                        Text("Sparky må skrive til mig")
                    } footer: {
                        Text("Beskeder kan komme forsinket, når appen er lukket.")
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
            .task { await session.refreshCoach() }
        }
    }

    /// A switch that saves on the server and only moves once that worked.
    private func saving(
        _ value: Bool, _ save: @escaping (Bool) async throws -> Void
    ) -> Binding<Bool> {
        Binding(
            get: { value },
            set: { on in
                Task {
                    do {
                        try await save(on)
                        problem = nil
                    } catch {
                        problem = error.localizedDescription
                    }
                }
            })
    }
}
