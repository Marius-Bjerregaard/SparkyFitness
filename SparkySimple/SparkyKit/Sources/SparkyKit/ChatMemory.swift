import Foundation

/// What only this phone knows about the conversation: the message the server
/// has not got yet, and answers that logged something, which the server does
/// not keep when they break off.
struct ChatMemory {
    struct Entry: Codable {
        var turnID: String
        var message: ChatMessage
        /// It was posted, so the server may have it without having said so.
        var posted: Bool?
        /// The answer was seen to its end.
        var isWhole: Bool?
    }

    private struct Content: Codable {
        var owner: String
        var unsent: Entry?
        var broken: [Entry] = []
        var doubtful: [String]?
        var givenBack: Entry?
        var warning: String?
    }

    private static let mostBroken = 5

    private var file: URL?
    private var content: Content

    /// Without a file nothing outlives the app.
    init(file: URL?, account: Account) {
        self.file = file
        let owner = [account.server.absoluteString, account.name ?? ""].joined(separator: " ")
        let saved = file.flatMap { try? Data(contentsOf: $0) }
            .flatMap { try? JSONDecoder().decode(Content.self, from: $0) }
        content = saved?.owner == owner ? saved! : Content(owner: owner)
    }

    var unsent: Entry? {
        get { content.unsent }
        set {
            guard newValue != nil || content.unsent != nil else { return }
            content.unsent = newValue
            save()
        }
    }

    var broken: [Entry] { content.broken }

    /// Turns whose message may have arrived although the person got it back.
    var doubtful: [String] {
        get { content.doubtful ?? [] }
        set {
            content.doubtful = newValue.isEmpty ? nil : newValue
            save()
        }
    }

    /// The message last put back in the field, until something is sent.
    var givenBack: Entry? {
        get { content.givenBack }
        set {
            guard newValue != nil || content.givenBack != nil else { return }
            content.givenBack = newValue
            save()
        }
    }

    /// What the person should know before they write again, until they do.
    var warning: String? {
        get { content.warning }
        set {
            guard newValue != content.warning else { return }
            content.warning = newValue
            save()
        }
    }

    mutating func drop(turnID: String) {
        guard content.broken.contains(where: { $0.turnID == turnID }) else { return }
        content.broken.removeAll { $0.turnID == turnID }
        save()
    }

    mutating func keep(_ message: ChatMessage, turnID: String, isWhole: Bool = false) {
        content.broken.removeAll { $0.turnID == turnID }
        content.broken = (content.broken
            + [Entry(turnID: turnID, message: message, isWhole: isWhole)])
            .suffix(Self.mostBroken)
        save()
    }

    mutating func erase() {
        content.unsent = nil
        content.broken = []
        content.doubtful = nil
        content.givenBack = nil
        content.warning = nil
        if let file { try? FileManager.default.removeItem(at: file) }
    }

    /// Erases everything and writes nothing more.
    mutating func close() {
        erase()
        file = nil
    }

    private func save() {
        guard let file, let data = try? JSONEncoder().encode(content) else { return }
        #if os(iOS)
            try? data.write(
                to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        #else
            try? data.write(to: file, options: .atomic)
        #endif
    }
}
