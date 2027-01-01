import Foundation
import Observation

/// What goes back into the field to be changed.
public struct Draft: Sendable, Equatable {
    public var text: String
    public var pictures: [Data]
}

/// The conversation: loads it, sends messages, and follows each answer until
/// it is whole, also when the connection drops on the way.
@MainActor
@Observable
public final class ChatStore {
    public enum Phase: Sendable, Equatable {
        case idle, waiting, answering
        /// The connection is gone, and the answer may be ready on the server.
        case interrupted
    }

    public private(set) var messages: [ChatMessage] = []
    public private(set) var phase = Phase.idle
    public private(set) var isLoaded = false
    public private(set) var needsAIService = false
    /// Set when the server no longer accepts the login.
    public private(set) var isLoggedOut = false
    /// Grows with each finished answer, which may have changed today's numbers.
    public private(set) var finishedTurns = 0
    public private(set) var problem: String?

    private struct Turn {
        var id = UUID().uuidString.lowercased()
        /// What to post, or nil to only follow an answer under way. An approval
        /// posts up to the message it answers.
        var post: (conversation: String, upTo: Int?)?
        /// The conversation before the answer. The server replays an answer
        /// from its start, so each attempt starts from here.
        var before: [ChatMessage]
    }

    /// What can be done about the problem shown. Nil when there is nothing, as
    /// when trying again would log something twice.
    private enum Retry {
        case load
        /// Asks for a new answer, under this id when the server never got the
        /// message.
        case turn(id: String?)
        /// Nobody saw whether something was logged, so the person looks first
        /// and then writes it again.
        case unsure
    }

    /// Pictures weigh megabytes, so only a few go along, and only while new.
    private static let sentMessages = 30
    private static let sentPictures = 4
    private static let messagesWithPictures = 4

    private let api: SparkyAPI
    private let conversationID: String
    private let retryDelays: [Duration]
    /// Counts turns, to see whether one started while something loaded.
    private var startedTurns = 0
    private var needsReload = false
    /// Failed and stopped turns this phone saw all of, and which logged nothing.
    private var harmless: Set<String> = []
    /// Stopped turns this phone saw all of, and where everything was saved.
    private var saved: Set<String> = []
    private var turn: Turn?
    private var work: Task<Void, Never>?
    /// The turn whose answer is arriving right now.
    private var streaming: String?
    /// A stopped answer, read to its end to see what it did.
    private var draining: Task<Void, Never>?
    private var drained: (turnID: String, message: ChatMessage, isWhole: Bool)?
    /// Tells the server to stop. Nothing new is sent before that is known.
    private var stopping: Task<Void, Never>?
    private var next: Retry?
    private var memory: ChatMemory

    /// `file` keeps what the server does not have when the app is closed.
    public init(
        api: SparkyAPI, conversationID: String, file: URL? = nil,
        retryDelays: [Duration] = [.seconds(1), .seconds(2), .seconds(4), .seconds(8)]
    ) {
        self.api = api
        self.conversationID = conversationID
        self.retryDelays = retryDelays
        memory = ChatMemory(file: file, account: api.account)
        problem = memory.warning
    }

    public var isBusy: Bool { phase != .idle }
    public var canRetry: Bool {
        switch next {
        case .load, .turn: phase == .idle || phase == .interrupted
        case .unsure, nil: phase == .interrupted
        }
    }
    /// The server has not said it got the latest message, so it can be taken
    /// back.
    public var canTakeBack: Bool {
        (phase == .idle || phase == .interrupted) && memory.unsent != nil
    }
    /// Pictures of a message that came back before the app was closed.
    public var returnedPictures: [Data] {
        memory.givenBack.map { Self.draft(of: $0.message).pictures } ?? []
    }
    /// Waiting for an answer that does not come, with nothing to take back.
    public var canGiveUpWaiting: Bool { phase == .interrupted && memory.unsent == nil }
    /// The latest message can be written again once the person has looked.
    public var canWriteAgain: Bool {
        if phase == .idle, case .unsure = next { true } else { false }
    }

    /// Waits for the answer in progress. For tests.
    func settle() async {
        while let work, phase != .idle, phase != .interrupted { await work.value }
    }

    /// Follows the answer under way until it is here, also one the app was
    /// closed in the middle of. Ends early when the connection is gone or the
    /// caller is cancelled.
    public func waitForAnswer() async {
        if phase == .interrupted {
            retry()
        } else if phase == .idle, !isLoaded {
            await load()
        }
        while phase == .waiting || phase == .answering, !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(200))
        }
    }

    /// The latest answer in the words of a notification, or nil while there is
    /// none.
    public var news: String? {
        guard phase == .idle, isLoaded,
            let last = messages.last(where: { !$0.isCoachMessage })
        else { return nil }
        guard last.role == .assistant, problem == nil else { return "Jeg blev ikke færdig. Åbn appen for at se hvorfor." }
        let question = last.pendingApprovals.isEmpty ? "" : "Er det i orden? Svar i appen."
        let text = [last.text.replacingOccurrences(of: "**", with: ""), question]
            .filter { !$0.isEmpty }.joined(separator: " ")
        return text.isEmpty ? "Dit svar er klar." : text
    }

    /// The answer to this broke off today, and not all it did shows here.
    public func isUnclear(_ message: ChatMessage) -> Bool {
        guard message.role == .user, message.turnState == "failed", let id = message.turnID,
            !harmless.contains(id), message.createdAt.map(Calendar.current.isDateInToday) == true
        else { return false }
        return memory.broken.last { $0.turnID == id }?.isWhole != true
    }

    // MARK: Loading

    /// Returns whether the conversation is now as the server has it.
    @discardableResult
    public func load() async -> Bool {
        guard phase == .idle else { return false }
        let turnsBefore = startedTurns
        do {
            async let service = api.activeServiceID()
            let (loaded, others) = try await fetch()
            let hasService = try await service != nil
            // A message can have been sent while this was loading.
            guard phase == .idle, startedTurns == turnsBefore else {
                needsReload = true
                return false
            }
            needsAIService = !hasService
            messages = merged(loaded, others)
            isLoaded = true
            needsReload = false
            problem = nil
            next = nil
            settleDoubts(loaded)
            if !showUnsent(loaded) { continueUnfinishedTurn(in: loaded) }
            if phase == .idle, let warning = memory.warning { problem = warning }
            return true
        } catch {
            guard phase == .idle, startedTurns == turnsBefore, !(error is CancellationError)
            else { return false }
            if let unsent = memory.unsent?.message, !messages.contains(where: { $0.id == unsent.id })
            {
                messages.append(unsent)
            }
            next = .load
            report(error)
            if let warning = memory.warning {
                problem = [problem, warning].compactMap(\.self).joined(separator: " ")
            }
            return false
        }
    }

    /// The conversation on the server, alone and with what belongs around it.
    private func fetch() async throws -> (loaded: [ChatMessage], others: [ChatMessage]) {
        async let main = api.history()
        async let coaches = coachMessages()
        return (try await main, await coaches)
    }

    private func merged(_ loaded: [ChatMessage], _ others: [ChatMessage]) -> [ChatMessage] {
        (Self.withoutRetried(withBroken(loaded)) + others).sorted {
            ($0.createdAt ?? .distantPast) < ($1.createdAt ?? .distantPast)
        }
    }

    /// Puts back the answers that broke off after they had logged something.
    private func withBroken(_ messages: [ChatMessage]) -> [ChatMessage] {
        var result = messages
        for entry in memory.broken where !result.contains(where: { $0.id == entry.message.id }) {
            guard
                let prompt = result.lastIndex(where: {
                    $0.turnID == entry.turnID && ["failed", "cancelled"].contains($0.turnState)
                })
            else { continue }
            var message = entry.message
            message.settleOpenCalls()
            message.createdAt = result[prompt].createdAt
            result.insert(message, at: prompt + 1)
        }
        return result
    }

    /// Ends the doubt about messages that now show in the conversation, and
    /// keeps what the person should know before writing one of them again.
    private func settleDoubts(_ loaded: [ChatMessage]) {
        let arrived = loaded.filter { message in
            (message.turnState != nil || message.role == .assistant)
                && message.turnID.map(memory.doubtful.contains) == true
        }
        let ids = Set(arrived.compactMap(\.turnID))
        memory.doubtful.removeAll(where: ids.contains)
        guard arrived.contains(where: { $0.role == .user }) else { return }
        if memory.unsent != nil || memory.givenBack != nil {
            memory.warning = Self.arrivedAfterAll
        } else if memory.warning == nil,
            arrived.contains(where: {
                $0.role == .user && $0.turnState != "complete"
                    && $0.turnID.map(saved.contains) != true
            })
        {
            // Only a whole answer shows all it did.
            memory.warning = Self.maybeDone
        }
    }

    /// Shows a message that was on its way when the app closed.
    private func showUnsent(_ loaded: [ChatMessage]) -> Bool {
        guard let unsent = memory.unsent else { return false }
        if loaded.contains(where: { $0.turnID == unsent.turnID }) {
            memory.unsent = nil
            return false
        }
        messages.append(unsent.message)
        next = .turn(id: unsent.turnID)
        if !needsAIService { problem = "Din besked er ikke sendt endnu." }
        return true
    }

    /// A message sent again after a failed answer is on the server twice.
    static func withoutRetried(_ messages: [ChatMessage]) -> [ChatMessage] {
        messages.enumerated().filter { index, message in
            guard message.turnState == "failed", index + 1 < messages.count
            else { return true }
            let next = messages[index + 1]
            return next.role != .user || next.parts != message.parts
        }
        .map(\.element)
    }

    /// What the coaches wrote lately, shown in the one conversation this app
    /// has. A server without coaches gives none.
    private func coachMessages() async -> [ChatMessage] {
        guard let coaches = try? await api.coachSettings().coaches else { return [] }
        let recent = Date.now.addingTimeInterval(-7 * 24 * 3600)
        var result: [ChatMessage] = []
        for coach in coaches where coach.isOn || coach.unread > 0 {
            guard let id = coach.threadID, let rows = try? await api.history(coachID: id) else {
                continue
            }
            let messages = rows.filter {
                $0.isCoachMessage && ($0.createdAt ?? .distantPast) > recent
            }
            result += messages
            if coach.unread > 0, let last = messages.last {
                try? await api.markRead(id, upTo: last.id)
            }
        }
        return result
    }

    /// Picks up an answer the app was closed in the middle of.
    private func continueUnfinishedTurn(in loaded: [ChatMessage]) {
        guard let last = loaded.last else { return }
        if let pending = last.metadata["pendingTurnId"]?.string {
            follow(Turn(id: pending, before: messages))
        } else if last.role == .user, last.turnState == nil, let id = last.turnID {
            follow(Turn(id: id, before: messages))
        } else if last.role == .user, last.turnState == "failed" {
            let text = DanishProblem.answer(last.metadata["turnError"]?.string)
            if let kept = memory.broken.last(where: { $0.turnID == last.turnID }) {
                explain(brokenOff: kept.message, isWhole: kept.isWhole == true)
            } else if let id = last.turnID, harmless.contains(id) {
                problem = text
                next = .turn(id: nil)
            } else {
                problem = text + " " + Self.lookFirst
                next = .unsure
            }
        }
    }

    // MARK: Sending

    /// False when it was not sent, so the text can stay in the field.
    @discardableResult
    public func send(_ text: String, pictures: [Data] = []) -> Bool {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard phase == .idle, !text.isEmpty || !pictures.isEmpty else { return false }
        for index in messages.indices { messages[index].settleOpenCalls() }
        var parts = pictures.map(MessagePart.jpeg) + (text.isEmpty ? [] : [.text(text)])
        // A message still waiting to be sent goes along with this one.
        if let unsent = memory.unsent {
            parts = unsent.message.dated() + parts
            giveUp(unsent)
        }
        memory.givenBack = nil
        messages.append(ChatMessage(role: .user, parts: parts, createdAt: .now))
        startTurn(conversation: conversationID)
        return true
    }

    /// Answers one Allow / Deny card. The server wants every card of a message
    /// answered before it goes on.
    public func answer(_ callID: String, in messageID: String, allow: Bool) {
        guard phase == .idle,
            let index = messages.firstIndex(where: { $0.id == messageID }),
            let part = messages[index].parts.firstIndex(where: {
                $0.toolCallID == callID && $0.state == "approval-requested"
            }),
            let approvalID = messages[index].parts[part].approvalID
        else { return }
        messages[index].parts[part].set("state", "approval-responded")
        messages[index].parts[part].set(
            "approval", ["id": .string(approvalID), "approved": .bool(allow)])
        guard messages[index].pendingApprovals.isEmpty else { return }
        startTurn(
            conversation: messages[index].conversationID
                ?? messages[..<index].last { $0.role == .user }?.conversationID
                ?? conversationID,
            upTo: index)
    }

    /// Whether the cards of this message can still be answered.
    public func canAnswer(_ message: ChatMessage) -> Bool {
        guard phase == .idle, !message.pendingApprovals.isEmpty else { return false }
        return messages.last { !$0.isCoachMessage }?.id == message.id
    }

    public func retry() {
        guard canRetry else { return }
        problem = nil
        // A coach can have written since.
        if let index = messages.lastIndex(where: { !$0.isCoachMessage }),
            messages[index].role == .user
        {
            messages.append(messages.remove(at: index))
        }
        if phase == .interrupted {
            if let turn { follow(turn) }
            return
        }
        switch next {
        case .turn(let id) where messages.last?.role == .user:
            startTurn(id: id, conversation: conversationID)
        default:
            Task { await load() }
        }
    }

    /// Gives the latest message back to be changed. One the server never
    /// confirmed leaves the conversation.
    public func takeBack() -> Draft? {
        let draft: Draft
        if canTakeBack, let unsent = memory.unsent {
            draft = Self.draft(of: unsent.message)
            giveUp(unsent)
            memory.givenBack = unsent
            work?.cancel()
            turn = nil
            phase = .idle
        } else if canWriteAgain, let message = messages.last(where: { $0.role == .user }) {
            draft = Self.draft(of: message)
        } else {
            return nil
        }
        problem = nil
        next = nil
        memory.warning = nil
        return draft
    }

    private static func draft(of message: ChatMessage) -> Draft {
        Draft(text: message.text, pictures: message.parts.compactMap(\.imageData))
    }

    /// Takes an unconfirmed message off the screen. If it may have arrived, the
    /// server is asked about it before anything else is sent.
    private func giveUp(_ unsent: ChatMemory.Entry) {
        messages.removeAll { $0.id == unsent.message.id }
        if unsent.posted == true { memory.doubtful.append(unsent.turnID) }
        memory.unsent = nil
    }

    /// Forgets what this phone keeps, when the person logs out.
    public func forget() {
        work?.cancel()
        stopping?.cancel()
        draining?.cancel()
        memory.close()
    }

    /// Stops the answer. A message the server has not confirmed comes back, so
    /// nothing the person wrote is lost.
    @discardableResult
    public func stop() -> Draft? {
        guard let turn, phase != .idle else { return nil }
        drained = nil
        let shown = messages.last?.changes ?? []
        if streaming == turn.id {
            draining = work
        } else {
            work?.cancel()
            draining = nil
        }
        work = nil
        var draft: Draft?
        if let unsent = memory.unsent, unsent.turnID == turn.id {
            draft = Self.draft(of: unsent.message)
            giveUp(unsent)
            memory.givenBack = unsent
        } else {
            let hasAnswer = messages.last?.role == .assistant
            if !keepChanges(of: turn), turn.before.last?.role == .user,
                let prompt = messages.firstIndex(where: { $0.id == turn.before.last?.id })
            {
                messages[prompt].metadata = messages[prompt].metadata
                    .merging(["turnState": "cancelled"])
            }
            if hasAnswer { messages[messages.count - 1].settleOpenCalls() }
        }
        self.turn = nil
        phase = .idle
        problem = nil
        next = nil
        if !memory.doubtful.contains(turn.id) { memory.doubtful.append(turn.id) }
        // The server's list does not show how an answer after a card ended.
        if turn.before.last?.role == .assistant {
            memory.warning = Self.maybeDone
            problem = Self.maybeDone
        }
        stopping = Task { await settleStop(of: turn, shown: shown) }
        return draft
    }

    /// Once stopped, a turn cannot start any more, so the conversation on the
    /// server shows whether it ever did. What it did shows only in the answer.
    /// `shown` is what the person saw it do before they stopped it.
    private func settleStop(of turn: Turn, shown: [ToolCall]) async {
        defer { finishedTurns += 1 }
        guard (try? await api.stopTurn(turn.id)) != nil, !Task.isCancelled else {
            draining?.cancel()
            return
        }
        if let draining {
            let limit = Task {
                try? await Task.sleep(for: .seconds(3))
                if !Task.isCancelled { draining.cancel() }
            }
            await draining.value
            limit.cancel()
        }
        let seen = drained?.turnID == turn.id ? drained : nil
        var isDone = false
        let isCard = turn.before.last?.role == .assistant
        if let seen, seen.isWhole {
            let changes = seen.message.changes
            if changes.isEmpty {
                harmless.insert(turn.id)
                memory.drop(turnID: turn.id)
                memory.doubtful.removeAll { $0 == turn.id }
                if isCard, phase == .idle {
                    memory.warning = nil
                    problem = nil
                }
                if phase == .idle, needsReload || !isLoaded { await load() }
                return
            }
            isDone = changes.allSatisfy(\.isSaved)
            if isDone { saved.insert(turn.id) }
            // Anything else the person has to see first.
            if isDone, changes.allSatisfy(shown.contains) {
                memory.doubtful.removeAll { $0 == turn.id }
            }
        }
        if let message = seen?.message, !message.changes.isEmpty,
            !turn.before.contains(where: { $0.id == message.id })
        {
            memory.keep(message, turnID: turn.id, isWhole: seen?.isWhole == true)
        }
        // With a new message under way, `prepare` looks instead.
        guard phase == .idle else {
            needsReload = true
            return
        }
        if isCard, isDone { memory.warning = nil }
        guard await load() else { return }
        memory.doubtful.removeAll { $0 == turn.id }
        if isCard, messages.contains(where: { $0.role == .assistant && $0.turnID == turn.id }) {
            if phase == .idle, problem == Self.maybeDone {
                memory.warning = nil
                problem = nil
            }
            return
        }
        let prompt = messages.last { $0.role == .user && $0.turnID == turn.id }
        if !isDone, problem == nil, phase == .idle,
            prompt.map({ $0.turnState != "complete" }) ?? isCard
        {
            memory.warning = Self.maybeDone
            problem = Self.maybeDone
        }
    }

    public func clear() async {
        guard phase == .idle else { return }
        do {
            try await api.clearHistory()
            messages = []
            problem = nil
            next = nil
            memory.erase()
        } catch {
            report(error)
        }
    }

    private func startTurn(
        id: String? = nil, conversation: String, upTo last: Int? = nil
    ) {
        problem = nil
        next = nil
        memory.warning = nil
        let id = id ?? UUID().uuidString.lowercased()
        startedTurns += 1
        if last == nil, !messages.isEmpty {
            messages[messages.count - 1].metadata = messages[messages.count - 1].metadata
                .merging(["turnId": .string(id)])
            let message = messages[messages.count - 1]
            let posted = memory.unsent?.turnID == id ? memory.unsent?.posted : nil
            memory.unsent = .init(turnID: id, message: message, posted: posted)
        }
        follow(Turn(id: id, post: (conversation, last), before: messages))
    }

    static func outgoing(
        _ messages: [ChatMessage], harmless: Set<String> = []
    ) -> [JSONValue] {
        var recent = Array(withoutStopped(messages, harmless).suffix(sentMessages))
        if let last = recent.indices.last, recent[last].role == .user {
            recent[last].parts = recent[last].dated()
        }
        // A conversation has to begin with the person.
        if let first = recent.firstIndex(where: { $0.role == .user }) {
            recent.removeFirst(first)
        }
        var pictures = 0
        for index in recent.indices.reversed() {
            if index < recent.count - 1 {
                recent[index].settleOpenCalls()
                if recent[index].role == .user, recent[index + 1].role == .user,
                    recent[index].turnID.map(harmless.contains) != true
                {
                    recent[index].parts.append(.text(lostAnswer))
                }
            }
            for part in recent[index].parts.indices.reversed()
            where recent[index].parts[part].type == "file" {
                pictures += 1
                if pictures > sentPictures || recent.count - index > messagesWithPictures {
                    recent[index].parts[part] = .text("[Billede]")
                }
            }
        }
        return recent.map(\.outgoing)
    }

    /// What was stopped before it logged anything is not part of the
    /// conversation the AI sees.
    private static func withoutStopped(
        _ messages: [ChatMessage], _ harmless: Set<String>
    ) -> [ChatMessage] {
        var isLeftOut = false
        return messages.filter { message in
            if message.isCoachMessage { return true }
            if message.role == .user {
                isLeftOut = message.isStopped && message.turnID.map(harmless.contains) == true
            }
            return !isLeftOut
        }
    }

    // MARK: Following an answer

    private func follow(_ turn: Turn) {
        self.turn = turn
        phase = .waiting
        work?.cancel()
        work = Task { await run(turn) }
    }

    private func run(_ started: Turn) async {
        var turn = started
        // After a drop the answer is asked for first. If the server never got
        // the message it says so, and the message is posted again. The server
        // runs a turn id at most once, so that never logs anything twice.
        var body: JSONValue?
        var isPosting = turn.post != nil
        var failures = 0
        var trouble: (any Error)?
        while !Task.isCancelled, self.turn?.id == turn.id {
            do {
                if turn.post != nil, body == nil {
                    guard let ready = try await prepare(&turn) else { return }
                    body = ready
                }
                let outcome = try await attempt(turn, posting: isPosting ? body : nil)
                // Stopped meanwhile. `settleStop` has the rest.
                guard self.turn?.id == turn.id else { return }
                switch outcome {
                case .done:
                    memory.drop(turnID: turn.id)
                    if memory.givenBack?.turnID != turn.id {
                        memory.doubtful.removeAll { $0 == turn.id }
                    }
                    end(turn)
                    if needsReload { await load() }
                    return
                case .reload:
                    end(turn)
                    await load()
                    return
                case .problem(let text, let isWatched):
                    return fail(turn, text, isWatched: isWatched)
                case .notReceived where body != nil && !isPosting:
                    isPosting = true
                    continue
                case .notReceived:
                    return end(turn)
                case .again:
                    isPosting = false
                }
            } catch is CancellationError {
                return
            } catch SparkyError.unreachable {
                trouble = nil
                isPosting = isPosting && body == nil
            } catch SparkyError.server(let status, let message) where status >= 500 {
                trouble = SparkyError.server(status: status, message: message)
                isPosting = isPosting && body == nil
            } catch {
                return refuse(turn, error)
            }
            guard failures < retryDelays.count else { return interrupt(turn, trouble) }
            try? await Task.sleep(for: retryDelays[failures])
            failures += 1
        }
    }

    /// Makes the request, or returns nil when the message cannot go now.
    private func prepare(_ turn: inout Turn) async throws -> JSONValue? {
        guard let service = try await api.activeServiceID() else {
            try Task.checkCancellation()
            needsAIService = true
            end(turn)
            next = .turn(id: turn.id)
            return nil
        }
        // The AI has to know what was said before.
        if !isLoaded, let message = turn.before.last {
            let (loaded, others) = try await fetch()
            try Task.checkCancellation()
            turn.before = merged(loaded, others) + [message]
            self.turn = turn
            messages = turn.before
            isLoaded = true
            needsReload = loaded.last?.role == .user && loaded.last?.turnState == nil
        }
        await stopping?.value
        var hasArrived = false
        if !memory.doubtful.isEmpty {
            for id in memory.doubtful { try await api.stopTurn(id) }
            let known = Set(try await api.history().compactMap(\.turnID))
            try Task.checkCancellation()
            hasArrived = memory.doubtful.contains(where: known.contains)
            if !hasArrived { memory.doubtful = [] }
        }
        if hasArrived {
            end(turn)
            // Showing them ends the doubt. Until that works, nothing is sent.
            await load()
            return nil
        }
        try Task.checkCancellation()
        needsAIService = false
        if memory.unsent?.turnID == turn.id { memory.unsent?.posted = true }
        let sent = turn.post?.upTo.map { Array(turn.before[...$0]) } ?? turn.before
        return [
            "messages": .array(Self.outgoing(sent, harmless: harmless)),
            "conversationId": .string(turn.post?.conversation ?? conversationID),
            "approvals": true, "service_config_id": .string(service),
        ]
    }

    private enum Attempt {
        case done, reload, notReceived, again
        /// Watched means that this phone saw everything the answer did.
        case problem(String, isWatched: Bool)
    }

    private func attempt(_ turn: Turn, posting body: JSONValue?) async throws -> Attempt {
        let (response, chunks) = try await SparkyAPI.reaching {
            if let body { return try await api.startTurn(turn.id, body: body) }
            return try await api.resumeTurn(turn.id)
        }
        // From here on the server has the message.
        if [200, 410, 422].contains(response.statusCode), memory.unsent?.turnID == turn.id {
            memory.unsent = nil
        }
        guard response.statusCode == 200 else {
            var data = Data()
            for try await chunk in chunks { data.append(chunk) }
            let error = (try? JSONValue(parsing: data))?["error"]?.string
            switch response.statusCode {
            case 404 where body == nil: return .notReceived
            case 410: return .reload
            case 422: return .problem(DanishProblem.answer(error), isWatched: false)
            case 429: return .again
            default:
                try SparkyAPI.check(response, data)
                return .again
            }
        }

        streaming = turn.id
        defer { if streaming == turn.id { streaming = nil } }
        var parser = EventStreamParser()
        var reducer: StreamReducer?
        do {
            for try await chunk in chunks {
                try Task.checkCancellation()
                for event in parser.push(chunk) {
                    guard let json = try? JSONValue(parsing: Data(event.utf8)) else { continue }
                    if reducer == nil {
                        // After an approval the answer goes on in the same message.
                        let id = json["messageId"]?.string
                        reducer = StreamReducer(continuing: turn.before.last { $0.id == id })
                    }
                    reducer?.apply(json)
                }
                if let reducer {
                    show(reducer.message, in: turn)
                    if self.turn?.id != turn.id {
                        drained = (turn.id, reducer.message, reducer.outcome != .running)
                    }
                }
            }
        } catch let error as URLError {
            if error.code == .cancelled || Task.isCancelled { throw CancellationError() }
        }
        if let reducer, self.turn?.id != turn.id {
            drained = (turn.id, reducer.message, reducer.outcome != .running)
        }
        try Task.checkCancellation()
        switch reducer?.outcome {
        case .finished: return .done
        case .aborted: return .reload
        case .failed(let text): return .problem(DanishProblem.answer(text), isWatched: true)
        case .running, nil: return .again
        }
    }

    private func show(_ message: ChatMessage, in turn: Turn) {
        guard self.turn?.id == turn.id else { return }
        var all = turn.before
        if let index = all.lastIndex(where: { $0.id == message.id }) {
            all[index] = message
        } else if !message.parts.isEmpty {
            all.append(message)
        }
        messages = all
        rememberChanges(of: message, in: turn)
        if message.parts.contains(where: { $0.text?.isEmpty == false }) { phase = .answering }
    }

    private func end(_ turn: Turn) {
        guard self.turn?.id == turn.id else { return }
        self.turn = nil
        phase = .idle
        finishedTurns += 1
    }

    private func interrupt(_ turn: Turn, _ error: (any Error)?) {
        guard self.turn?.id == turn.id else { return }
        phase = .interrupted
        problem = (error ?? SparkyError.unreachable).localizedDescription
    }

    /// The answer broke off. Asking again is only safe when nothing was logged.
    private func fail(_ turn: Turn, _ text: String, isWatched: Bool) {
        guard self.turn?.id == turn.id else { return }
        if keepChanges(of: turn, isWhole: isWatched), let message = messages.last {
            explain(brokenOff: message, isWhole: isWatched)
        } else {
            let isCard = turn.before.last { !$0.isCoachMessage }?.role != .user
            if !isCard { messages = turn.before }
            if isCard {
                // The server keeps what came of it.
                problem = isWatched ? text : text + " " + Self.lookFirst
                next = nil
            } else if isWatched {
                harmless.insert(turn.id)
                problem = text
                next = .turn(id: nil)
            } else {
                problem = text + " " + Self.lookFirst
                next = .unsure
            }
        }
        end(turn)
    }

    /// The server would not take the message.
    private func refuse(_ turn: Turn, _ error: any Error) {
        guard self.turn?.id == turn.id else { return }
        if memory.unsent?.turnID == turn.id {
            next = .turn(id: turn.id)
        } else {
            next = .load
            // It may still log something, so the server is asked before more is sent.
            if !memory.doubtful.contains(turn.id) { memory.doubtful.append(turn.id) }
        }
        end(turn)
        report(error)
    }

    private func explain(brokenOff message: ChatMessage, isWhole: Bool) {
        let isSaved = message.changes.map(\.isSaved)
        if isSaved.contains(true), isSaved.contains(false) || !isWhole {
            problem =
                "Svaret gik i stå på vejen. Det, der står som gemt, er gemt. Resten ved jeg ikke. "
                + Self.lookFirst
            next = nil
        } else if isSaved.contains(true) {
            problem =
                "Svaret gik i stå på vejen. Det, der står som gemt, er gemt. Se dagens tal, og skriv kun det igen, der mangler."
            next = nil
        } else {
            problem = "Svaret gik i stå på vejen, og jeg ved ikke, om det blev gemt. " + Self.lookFirst
            next = .unsure
        }
    }

    /// Keeps an answer that logs something as soon as it does, so it is known
    /// here even if the app is closed before the answer ends.
    private func rememberChanges(of message: ChatMessage, in turn: Turn) {
        let changes = message.changes
        guard !turn.before.contains(where: { $0.id == message.id }) else { return }
        if changes.isEmpty { return memory.drop(turnID: turn.id) }
        let kept = memory.broken.last { $0.turnID == turn.id }
        if kept?.message.changes != changes { memory.keep(message, turnID: turn.id) }
    }

    @discardableResult
    private func keepChanges(of turn: Turn, isWhole: Bool = false) -> Bool {
        guard let message = messages.last, message.role == .assistant, !message.changes.isEmpty,
            !turn.before.contains(message)
        else { return false }
        // The server keeps an answer that went on after an approval itself.
        if turn.before.contains(where: { $0.id == message.id }) { return true }
        memory.keep(message, turnID: turn.id, isWhole: isWhole)
        return true
    }

    private static let arrivedAfterAll =
        "Din forrige besked nåede frem alligevel. Se samtalen og dagens tal, og ret så den nye, hvis den siger det samme."
    private static let maybeDone =
        "Jeg kan have nået at gøre det, før du stoppede mig. Se dagens tal."
    private static let lostAnswer =
        "(The answer to this was lost. It may already be saved. Do not log it again unless asked.)"
    private static let lookFirst = "Se dagens tal, før du skriver det igen."

    private func report(_ error: any Error) {
        if error is CancellationError { return }
        if error as? SparkyError == .unauthorized { isLoggedOut = true }
        problem = error.localizedDescription
    }
}
