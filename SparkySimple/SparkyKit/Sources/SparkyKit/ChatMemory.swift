import Foundation

/// What only this phone knows about the conversation: the message the server
/// has not got yet, and answers that logged something but broke off, which the
/// server does not keep.
struct ChatMemory {
    struct Entry: Codable {
        var turnID: String
        var message: ChatMessage
    }

    private struct Content: Codable {
        var owner: String
        var unsent: Entry?
        var broken: [Entry] = []
    }

    private static let mostBroken = 5

    private let file: URL?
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

    mutating func keep(_ message: ChatMessage, turnID: String) {
        content.broken.removeAll { $0.turnID == turnID }
        content.broken = (content.broken + [Entry(turnID: turnID, message: message)])
            .suffix(Self.mostBroken)
        save()
    }

    mutating func erase() {
        content.unsent = nil
        content.broken = []
        if let file { try? FileManager.default.removeItem(at: file) }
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
