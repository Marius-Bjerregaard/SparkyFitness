import Foundation

public enum SparkyError: Error, Equatable, LocalizedError {
    case invalidAddress
    case notASparkyServer
    case unreachable
    case insecure
    case tooLarge
    case unauthorized
    case wrongLogin
    case wrongCode
    case codeExpired
    case mfaEnrollmentRequired
    case ssoFailed
    case tooManyAttempts
    case server(status: Int, message: String?)

    public var errorDescription: String? {
        switch self {
        case .invalidAddress:
            "Adressen ser ikke rigtig ud. Prøv for eksempel https://sparky.mitdomæne.dk"
        case .notASparkyServer:
            "Der svarer ikke en SparkyFitness-server på den adresse."
        case .unreachable:
            "Der er ingen forbindelse til din server."
        case .insecure:
            "Forbindelsen er ikke sikker nok til iPhone. Brug https med et gyldigt certifikat eller serverens IP-adresse."
        case .tooLarge:
            "Beskeden fylder for meget til din server. Prøv med færre billeder."
        case .unauthorized:
            "Du er blevet logget ud. Log ind igen."
        case .wrongLogin:
            "E-mail eller adgangskode passer ikke."
        case .wrongCode:
            "Koden passer ikke. Prøv igen."
        case .codeExpired:
            "Koden er udløbet. Log ind igen, så får du en ny."
        case .mfaEnrollmentRequired:
            "Din server kræver totrinslogin. Slå det til på hjemmesiden først."
        case .ssoFailed:
            "Login blev ikke gennemført. Prøv igen."
        case .tooManyAttempts:
            "Det gik lidt for hurtigt for serveren. Vent et øjeblik, og prøv igen."
        case .server(let status, let message):
            message.map { "Serveren svarede: \($0)" } ?? "Serveren svarede med fejl \(status)."
        }
    }
}
