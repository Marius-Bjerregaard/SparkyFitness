import Foundation
import Observation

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
    public var problem: String?

    private struct Turn {
        var id = UUID().uuidString.lowercased()
        var body: JSONValue?
        /// The conversation before the answer. The server replays an answer
        /// from its start, so each attempt starts from here.
        var before: [ChatMessage]
    }

    /// Messages with pictures weigh megabytes, and the server only looks at
    /// the latest ones.
    private static let sentMessages = 30
    private static let sentPictures = 4

    private let api: SparkyAPI
    private let conversationID: String
    private let retryDelays: [Duration]
    private var serviceID: String?
    private var turn: Turn?
    private var work: Task<Void, Never>?

    public init(
        api: SparkyAPI, conversationID: String,
        retryDelays: [Duration] = [.seconds(1), .seconds(2), .seconds(4), .seconds(8)]
    ) {
        self.api = api
        self.conversationID = conversationID
        self.retryDelays = retryDelays
    }

    public var isBusy: Bool { phase != .idle }

    /// Waits for the answer in progress. For tests.
    func settle() async {
        while let work, phase != .idle, phase != .interrupted { await work.value }
    }

    // MARK: Loading

    public func load() async {
        guard phase == .idle else { return }
        do {
            async let service = api.activeServiceID()
            async let main = api.history()
            async let coaches = coachMessages()
            serviceID = try await service
            let loaded = try await main
            let all = (Self.withoutRetried(loaded) + (await coaches)).sorted {
                ($0.createdAt ?? .distantPast) < ($1.createdAt ?? .distantPast)
            }
            // A message can have been sent while this was loading.
            guard phase == .idle else { return }
            needsAIService = serviceID == nil
            messages = all
            isLoaded = true
            problem = nil
            continueUnfinishedTurn(in: loaded)
        } catch {
            report(error)
        }
    }

    /// A message sent again after a failed answer is on the server twice.
    static func withoutRetried(_ messages: [ChatMessage]) -> [ChatMessage] {
        messages.enumerated().filter { index, message in
            guard message.metadata["turnState"]?.string == "failed", index + 1 < messages.count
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
        let state = last.metadata["turnState"]?.string
        if let pending = last.metadata["pendingTurnId"]?.string {
            follow(Turn(id: pending, before: messages))
        } else if last.role == .user, state == nil, let id = last.turnID {
            follow(Turn(id: id, before: messages))
        } else if last.role == .user, state == "failed" {
            problem = Self.answerProblem(last.metadata["turnError"]?.string)
        }
    }

    // MARK: Sending

    /// False when it was not sent, so the text can stay in the field.
    @discardableResult
    public func send(_ text: String, pictures: [Data] = []) -> Bool {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard phase == .idle, !text.isEmpty || !pictures.isEmpty else { return false }
        for index in messages.indices { messages[index].settleOpenCalls() }
        let parts = pictures.map(MessagePart.jpeg) + (text.isEmpty ? [] : [.text(text)])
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
            conversation: messages[index].conversationID ?? conversationID, upTo: index)
    }

    /// Whether the cards of this message can still be answered.
    public func canAnswer(_ message: ChatMessage) -> Bool {
        guard phase == .idle, !message.pendingApprovals.isEmpty else { return false }
        return messages.last { !$0.isCoachMessage }?.id == message.id
    }

    public func retry() {
        problem = nil
        switch phase {
        case .interrupted:
            if let turn { follow(turn) }
        case .idle where messages.last?.role == .user:
            startTurn(conversation: conversationID)
        case .idle:
            Task { await load() }
        default:
            break
        }
    }

    public func stop() {
        guard let turn, phase != .idle else { return }
        work?.cancel()
        self.turn = nil
        phase = .idle
        if let index = messages.indices.last { messages[index].settleOpenCalls() }
        Task {
            try? await api.stopTurn(turn.id)
            finishedTurns += 1
        }
    }

    public func clear() async {
        guard phase == .idle else { return }
        do {
            try await api.clearHistory()
            messages = []
            problem = nil
        } catch {
            report(error)
        }
    }

    private func startTurn(conversation: String, upTo last: Int? = nil) {
        problem = nil
        let sent = Self.outgoing(last.map { Array(messages[...$0]) } ?? messages)
        follow(
            Turn(
                body: [
                    "messages": .array(sent), "conversationId": .string(conversation),
                    "approvals": true,
                ],
                before: messages))
    }

    static func outgoing(_ messages: [ChatMessage]) -> [JSONValue] {
        var recent = Array(messages.suffix(sentMessages))
        // A conversation has to begin with the person.
        if let first = recent.firstIndex(where: { $0.role == .user }) {
            recent.removeFirst(first)
        }
        return recent.enumerated().map { index, message in
            var message = message
            let isLast = index == recent.count - 1
            if !isLast { message.settleOpenCalls() }
            if recent.count - index > sentPictures {
                message.parts = message.parts.map {
                    $0.type == "file" ? .text("[Billede]") : $0
                }
            }
            return message.outgoing
        }
    }

    // MARK: Following an answer

    private func follow(_ turn: Turn) {
        self.turn = turn
        phase = .waiting
        work?.cancel()
        work = Task { await run(turn) }
    }

    private func run(_ turn: Turn) async {
        var body = turn.body
        if body != nil {
            do {
                if serviceID == nil { serviceID = try await api.activeServiceID() }
            } catch {
                return interrupt(turn, error)
            }
            guard let serviceID else {
                needsAIService = true
                return end(turn)
            }
            needsAIService = false
            body = body?.merging(["service_config_id": .string(serviceID)])
        }
        // After a drop the answer is asked for first. If the server never got
        // the message it says so, and the message is posted again. The server
        // runs a turn id at most once, so that never logs anything twice.
        var post = body != nil
        var failures = 0
        while !Task.isCancelled {
            do {
                switch try await attempt(turn, posting: post ? body : nil) {
                case .done:
                    return end(turn)
                case .reload:
                    end(turn)
                    return await load()
                case .problem(let text):
                    end(turn)
                    problem = text
                    return
                case .notReceived where body != nil && !post:
                    post = true
                    continue
                case .notReceived:
                    return end(turn)
                case .again:
                    post = false
                }
            } catch is CancellationError {
                return
            } catch SparkyError.unreachable {
                post = false
            } catch {
                end(turn)
                return report(error)
            }
            guard failures < retryDelays.count else { return interrupt(turn, nil) }
            try? await Task.sleep(for: retryDelays[failures])
            failures += 1
        }
    }

    private enum Attempt {
        case done, reload, notReceived, again
        case problem(String)
    }

    private func attempt(_ turn: Turn, posting body: JSONValue?) async throws -> Attempt {
        let (response, chunks) = try await SparkyAPI.reaching {
            if let body { return try await api.startTurn(turn.id, body: body) }
            return try await api.resumeTurn(turn.id)
        }
        guard response.statusCode == 200 else {
            var data = Data()
            for try await chunk in chunks { data.append(chunk) }
            let error = (try? JSONValue(parsing: data))?["error"]?.string
            switch response.statusCode {
            case 404: return .notReceived
            case 410: return .reload
            case 422: return .problem(Self.answerProblem(error))
            case 429, 502, 503, 504: return .again
            default:
                try SparkyAPI.check(response, data)
                return .again
            }
        }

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
                if let reducer { show(reducer.message, in: turn) }
            }
        } catch let error as URLError {
            if error.code == .cancelled || Task.isCancelled { throw CancellationError() }
        }
        try Task.checkCancellation()
        switch reducer?.outcome {
        case .finished: return .done
        case .aborted: return .reload
        case .failed(let text): return .problem(Self.answerProblem(text))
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
        if let error, error as? SparkyError != .unreachable {
            end(turn)
            return report(error)
        }
        phase = .interrupted
        problem = SparkyError.unreachable.errorDescription
    }

    private func report(_ error: any Error) {
        if error is CancellationError { return }
        if error as? SparkyError == .unauthorized { isLoggedOut = true }
        problem = error.localizedDescription
    }

    private static func answerProblem(_ text: String?) -> String {
        guard let text, !text.isEmpty else { return "Sparky kunne ikke svare. Prøv igen." }
        return "Sparky kunne ikke svare: \(text)"
    }
}
