import Accessibility
import SparkyKit
import SwiftUI

/// The app: today's numbers, the conversation, and the field to write in.
struct ChatView: View {
    let session: Session
    @Environment(AppModel.self) private var model
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.scenePhase) private var scenePhase
    @State private var toneProblem: String?
    /// Outlives the app, as it can be a message that came back.
    @AppStorage(Session.draftKey) private var draft = ""
    @State private var isRestoringPictures = false
    /// The answer VoiceOver last read.
    @State private var readAnswer: [MessagePart]?
    @State private var pictures: [Picture] = []
    @State private var showsSettings = false
    @State private var showsValues = false
    @State private var position = ScrollPosition(edge: .bottom)

    private var chat: ChatStore { session.chat }

    var body: some View {
        conversation
            .sheet(isPresented: $showsSettings) { SettingsView(session: session) }
            .sheet(isPresented: $showsValues) { ValuesView(session: session) }
            .onAppear { if pictures.isEmpty { putBack(chat.returnedPictures) } }
            // Only when the app is open: iOS also starts it to look for messages
            // from the coach, and those must not count as read then.
            .onChange(of: scenePhase, initial: true) { _, phase in
                switch phase {
                case .active: Task { await session.open() }
                case .background: session.leave()
                default: break
                }
            }
            .onReceive(
                NotificationCenter.default.publisher(for: .NSCalendarDayChanged)
                    .receive(on: RunLoop.main)
            ) { _ in
                Task { await session.refreshToday() }
            }
            .onChange(of: chat.finishedTurns) {
                readAloud()
                Task { await session.refreshToday() }
            }
            .onChange(of: chat.problem) { _, problem in
                if let problem { AccessibilityNotification.Announcement(problem).post() }
            }
            .onChange(of: chat.isLoggedOut) { _, loggedOut in
                if loggedOut { model.logOut(keepingUnsent: true) }
            }
    }

    private var conversation: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 20) {
                // Fixed at the top, large text would leave no room to read.
                if typeSize.isAccessibilitySize { TodayBar(today: session.today, fast: session.fast) }
                if chat.isLoaded && chat.messages.isEmpty { greeting }
                ForEach(chat.messages) { message in
                    MessageView(
                        message: message, isLatest: message.id == chat.messages.last?.id,
                        canAnswer: chat.canAnswer(message), isUnclear: chat.isUnclear(message),
                        onAnswer: { chat.answer($0, in: message.id, allow: $1) },
                        onChoose: { send($0) }
                    )
                    .equatable()
                }
                if chat.phase == .waiting { waiting }
                if chat.needsAIService { missingAI }
                if let problem = chat.problem { Text(problem).foregroundStyle(.secondary) }
                if chat.canRetry || chat.canTakeBack || chat.canWriteAgain { wayOut }
                if showsToneQuestion { toneQuestion }
            }
            .padding()
        }
        .scrollPosition($position)
        .defaultScrollAnchor(chat.messages.isEmpty ? .top : .bottom)
        .scrollDismissesKeyboard(.interactively)
        .overlay {
            if !chat.isLoaded && chat.messages.isEmpty && chat.problem == nil { ProgressView() }
        }
        .safeAreaInset(edge: .top, spacing: 0) { header }
        .safeAreaBar(edge: .bottom) {
            Composer(
                isBusy: chat.phase == .waiting || chat.phase == .answering,
                isReady: chat.phase == .idle && !isRestoringPictures, text: $draft, pictures: $pictures,
                onSend: { send($0, pictures: $1) }, onStop: { putBack(chat.stop()) })
        }
    }

    @discardableResult
    private func send(_ text: String, pictures: [Data] = []) -> Bool {
        let isSent = chat.send(text, pictures: pictures)
        withAnimation { position.scrollTo(edge: .bottom) }
        return isSent
    }

    /// Puts a message back in the field, before anything written since.
    private func putBack(_ old: Draft?) {
        guard let old else { return }
        draft = [old.text, draft].filter { !$0.isEmpty }.joined(separator: " ")
        putBack(old.pictures)
    }

    private func putBack(_ old: [Data]) {
        guard !old.isEmpty else { return }
        isRestoringPictures = true
        Task {
            var returned: [Picture] = []
            for data in old {
                if let picture = await Picture.make(from: data) { returned.append(picture) }
            }
            pictures = returned + pictures
            isRestoringPictures = false
        }
    }

    /// VoiceOver says when an answer is ready, as it is otherwise not noticed.
    private func readAloud() {
        guard chat.phase == .idle, let answer = chat.messages.last, answer.role == .assistant,
            answer.parts != readAnswer
        else { return }
        readAnswer = answer.parts
        let question = answer.pendingApprovals.isEmpty ? "" : "Sparky spørger, om det er i orden."
        let words = answer.text.replacingOccurrences(of: "**", with: "")
        let text = [words, question].filter { !$0.isEmpty }.joined(separator: " ")
        if !text.isEmpty { AccessibilityNotification.Announcement(text).post() }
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
                Button("Alle tal", systemImage: "chart.xyaxis.line") { showsValues = true }
                    .labelStyle(.iconOnly)
                    .font(.title3)
                    .frame(width: 44, height: 44)
                    .contentShape(.rect)
                Button("Indstillinger", systemImage: "gearshape") { showsSettings = true }
                    .labelStyle(.iconOnly)
                    .font(.title3)
                    .frame(width: 44, height: 44)
                    .contentShape(.rect)
            }
            .padding(.leading)
            .padding(.trailing, 6)
            if !typeSize.isAccessibilitySize {
                TodayBar(today: session.today, fast: session.fast).padding(.horizontal)
            }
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
                Text("Fortæl mig, hvad du har spist, så skriver jeg det ind for dig. Bliver noget forkert, så sig det bare, og jeg retter det.")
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

    private var wayOut: some View {
        HStack {
            if chat.canRetry { Button("Prøv igen") { chat.retry() } }
            if chat.canTakeBack {
                Button("Ret beskeden") { putBack(chat.takeBack()) }
            } else if chat.canWriteAgain {
                Button("Skriv den igen") { putBack(chat.takeBack()) }
            } else if chat.canGiveUpWaiting {
                Button("Stop") { putBack(chat.stop()) }
            }
        }
        .buttonStyle(.bordered)
    }

    private var showsToneQuestion: Bool {
        guard !session.toneAsked, let coach = session.coach else { return false }
        return !coach.isKind && !chat.isBusy
    }

    private var toneQuestion: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Skal jeg altid være venlig?").font(.headline)
            Text(
                "Så skælder jeg aldrig ud, heller ikke når en dag går anderledes end planlagt. Det gælder også på hjemmesiden og i den officielle app."
            )
            HStack {
                Button("Nej tak") { session.toneAsked = true }
                    .buttonStyle(.bordered)
                Button("Ja tak") {
                    toneProblem = nil
                    Task {
                        do { try await session.setKindTone(true) } catch {
                            toneProblem = error.localizedDescription
                        }
                    }
                }
                .buttonStyle(.borderedProminent)
            }
            .controlSize(.large)
            if let toneProblem { Text(toneProblem).foregroundStyle(.secondary) }
        }
        .padding()
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.fill.tertiary, in: .rect(cornerRadius: 20))
    }
}
