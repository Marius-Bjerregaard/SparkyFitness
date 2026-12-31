import SparkyKit
import SwiftUI

/// The app: today's numbers, the conversation, and the field to write in.
struct ChatView: View {
    let session: Session
    @Environment(AppModel.self) private var model
    @State private var draft = ""
    @State private var showsSettings = false
    @State private var position = ScrollPosition(edge: .bottom)

    private var chat: ChatStore { session.chat }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 20) {
                if chat.isLoaded && chat.messages.isEmpty { greeting }
                ForEach(chat.messages) { message in
                    MessageView(
                        message: message, isLatest: message.id == chat.messages.last?.id,
                        canAnswer: chat.canAnswer(message),
                        onAnswer: { chat.answer($0, in: message.id, allow: $1) },
                        onChoose: { send($0) })
                }
                if chat.phase == .waiting { waiting }
                if chat.needsAIService { missingAI }
                if let problem = chat.problem { trouble(problem) }
                if showsToneQuestion { toneQuestion }
            }
            .padding()
        }
        .scrollPosition($position)
        .defaultScrollAnchor(chat.messages.isEmpty ? .top : .bottom)
        .scrollDismissesKeyboard(.interactively)
        .overlay {
            if !chat.isLoaded && chat.problem == nil { ProgressView() }
        }
        .safeAreaInset(edge: .top, spacing: 0) { header }
        .safeAreaBar(edge: .bottom) {
            Composer(
                isBusy: chat.phase == .waiting || chat.phase == .answering, text: $draft,
                onSend: { send($0, pictures: $1) }, onStop: chat.stop)
        }
        .sheet(isPresented: $showsSettings) { SettingsView(session: session) }
        .task { await session.refresh() }
        .onChange(of: chat.finishedTurns) {
            Task { await session.refreshToday() }
        }
        .onChange(of: chat.isLoggedOut) { _, loggedOut in
            if loggedOut { model.logOut() }
        }
    }

    @discardableResult
    private func send(_ text: String, pictures: [Data] = []) -> Bool {
        let isSent = chat.send(text, pictures: pictures)
        withAnimation { position.scrollTo(edge: .bottom) }
        return isSent
    }

    /// Has a background of its own, so the conversation never shows through
    /// the numbers.
    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("I dag")
                    .font(.title2.bold())
                    .fontDesign(.rounded)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Button("Indstillinger", systemImage: "gearshape") { showsSettings = true }
                    .labelStyle(.iconOnly)
                    .font(.title3)
                    .frame(width: 44, height: 44)
                    .contentShape(.rect)
            }
            .padding(.leading)
            .padding(.trailing, 6)
            TodayBar(today: session.today)
        }
        .padding(.bottom, 4)
        .background(.background)
        .overlay(alignment: .bottom) { Divider() }
    }

    private var greeting: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                Text(Self.greeting(at: .now))
                    .font(.largeTitle.bold())
                    .fontDesign(.rounded)
                Text("Fortæl mig, hvad du har spist, så skriver jeg det ind for dig.")
                    .foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 8) {
                suggestion("Jeg har drukket et glas vand")
                suggestion("Hvad mangler jeg i dag?")
                suggestion("Giv mig en idé til aftensmad")
            }
        }
        .padding(.top, 24)
    }

    private func suggestion(_ text: String) -> some View {
        Button(text) { send(text) }
            .buttonStyle(.bordered)
            .buttonBorderShape(.capsule)
    }

    static func greeting(at date: Date) -> String {
        switch Calendar.current.component(.hour, from: date) {
        case 5..<10: "Godmorgen"
        case 10..<18: "Hej"
        default: "Godaften"
        }
    }

    private var waiting: some View {
        HStack {
            ProgressView()
            Text("Et øjeblik …").foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }

    private var missingAI: some View {
        Text(
            "Din server har ingen AI sat op endnu. Log ind på hjemmesiden, og vælg en under Indstillinger. Så er jeg klar."
        )
        .foregroundStyle(.secondary)
    }

    private func trouble(_ text: String) -> some View {
        VStack(alignment: .leading) {
            Text(text).foregroundStyle(.secondary)
            Button("Prøv igen") { chat.retry() }
                .buttonStyle(.bordered)
        }
    }

    private var showsToneQuestion: Bool {
        guard !session.toneAsked, let coach = session.coach else { return false }
        return !coach.isKind && !chat.isBusy
    }

    private var toneQuestion: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Skal jeg altid være venlig?").font(.headline)
            Text(
                "Så skælder jeg aldrig ud, heller ikke når en dag går anderledes end planlagt. Det gælder alle steder, du skriver med Sparky."
            )
            HStack {
                Button("Nej tak") { session.toneAsked = true }
                    .buttonStyle(.bordered)
                Button("Ja tak") {
                    Task {
                        do { try await session.setKindTone(true) } catch {
                            chat.problem = error.localizedDescription
                        }
                    }
                }
                .buttonStyle(.borderedProminent)
            }
            .controlSize(.large)
        }
        .padding()
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.fill.tertiary, in: .rect(cornerRadius: 20))
    }
}
