import Foundation

/// Why the AI did not answer. The server passes on the words of the AI service,
/// so the usual reasons are said in Danish, and anything else is left as it is.
enum DanishProblem {
    static func answer(_ text: String?) -> String {
        guard let text, !text.isEmpty else { return "Sparky kunne ikke svare. Prøv igen." }
        func says(_ words: String...) -> Bool {
            words.contains { text.range(of: $0, options: .caseInsensitive) != nil }
        }
        if says("credit balance", "insufficient_quota", "billing", "exceeded your current quota") {
            return
                "Sparky kunne ikke svare, for der er ikke flere penge på kontoen hos din AI-tjeneste."
        }
        if says("api key", "api-key", "unauthorized", "authentication") {
            return
                "Sparky kunne ikke svare, for din AI-tjeneste godtager ikke nøglen. Ret den på hjemmesiden under Indstillinger."
        }
        if says("rate limit", "too many requests", "overloaded", "high demand", "quota") {
            return "Sparky kunne ikke svare, for din AI-tjeneste har for travlt. Vent lidt, og prøv igen."
        }
        if says("timed out", "timeout", "took too long") {
            return "Det tog for lang tid at svare. Prøv igen."
        }
        if says("could not complete the request", "empty response") {
            return "Din AI-tjeneste svarede ikke rigtigt. Prøv igen."
        }
        return "Sparky kunne ikke svare: \(text)"
    }
}
