/// The server words approval cards in English. The amounts and names on them
/// are left exactly as they are; only its short dates are turned into Danish.
enum DanishDates {
    private static let months = [
        "Jan": "jan.", "Feb": "feb.", "Mar": "marts", "Apr": "april", "May": "maj",
        "Jun": "juni", "Jul": "juli", "Aug": "aug.", "Sep": "sept.", "Oct": "okt.",
        "Nov": "nov.", "Dec": "dec.",
    ]

    static func translate(_ text: String) -> String {
        text.replacing(
            /(, from )?\b(Jan|Feb|Mar|Apr|May|Jun|Jul|Aug|Sep|Oct|Nov|Dec) (\d{1,2})\b/
        ) { match in
            "\(match.1 == nil ? "" : ", fra ")\(match.3). \(months[String(match.2)] ?? "")"
        }
    }
}
