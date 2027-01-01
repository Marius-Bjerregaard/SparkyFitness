/// The words of one dictation. After a pause, iOS can begin again with an empty
/// sentence, so what was said before is kept here.
public struct DictationText: Sendable {
    private var finished = ""
    private var latest = ""

    public init() {}

    public var text: String {
        [finished, latest].filter { !$0.isEmpty }.joined(separator: " ")
    }

    /// Takes what iOS has heard so far. It corrects words on the way, but only
    /// a new beginning makes the text much shorter.
    public mutating func hear(_ text: String) {
        func words(_ text: String) -> Int { text.split(separator: " ").count }
        if words(latest) >= 3, words(text) * 2 < words(latest) {
            finished = self.text
        }
        latest = text
    }
}
