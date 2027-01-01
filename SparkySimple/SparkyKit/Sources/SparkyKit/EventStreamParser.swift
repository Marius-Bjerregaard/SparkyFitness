import Foundation

/// Splits a server-sent event stream into the text of its `data:` lines.
/// Bytes arrive in pieces of any size, so an unfinished line is kept until the
/// rest of it comes.
public struct EventStreamParser: Sendable {
    private var buffer = Data()

    public init() {}

    public mutating func push(_ data: Data) -> [String] {
        buffer.append(data)
        var events: [String] = []
        while let newline = buffer.firstIndex(of: 0x0A) {
            var line = buffer[buffer.startIndex..<newline]
            if line.last == 0x0D { line = line.dropLast() }
            let text = String(decoding: line, as: UTF8.self)
            buffer.removeSubrange(buffer.startIndex...newline)
            guard text.hasPrefix("data:") else { continue }
            events.append(String(text.dropFirst(5)).trimmingPrefix(" ").description)
        }
        return events
    }
}

extension String {
    fileprivate func trimmingPrefix(_ prefix: String) -> Substring {
        hasPrefix(prefix) ? dropFirst(prefix.count) : self[...]
    }
}
