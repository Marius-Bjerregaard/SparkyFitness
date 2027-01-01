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
    case emailNotVerified
    case mfaEnrollmentRequired
    case ssoFailed
    case ssoNotLinked
    case ssoNoAccount
    case tooManyAttempts
    case behindAccess
    case accessRefused
    case server(status: Int, message: String?)

    /// The code a failed sign-in with a provider comes back with. Anyone can
    /// write such a link, so a text in it is never shown.
    init(ssoError code: String) {
        self =
            switch code.replacingOccurrences(of: " ", with: "_") {
            case "account_not_linked": .ssoNotLinked
            case "signup_disabled": .ssoNoAccount
            case "email_not_verified": .emailNotVerified
            default: .ssoFailed
            }
    }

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
        case .emailNotVerified:
            "Din server mangler at få bekræftet din e-mail. Tryk på linket i den mail, den har sendt dig."
        case .mfaEnrollmentRequired:
            "Din server kræver totrinslogin. Slå det til på hjemmesiden først."
        case .ssoFailed:
            "Login blev ikke gennemført. Prøv igen."
        case .ssoNotLinked:
            "Det login er ikke koblet til din SparkyFitness-konto. Log ind på en anden måde, eller kobl dem på hjemmesiden."
        case .ssoNoAccount:
            "Der er ingen SparkyFitness-konto til det login, og nye konti er slået fra."
        case .tooManyAttempts:
            "Det gik lidt for hurtigt for serveren. Vent et øjeblik, og prøv igen."
        case .behindAccess:
            "Din server er beskyttet af Cloudflare Access. Log ud og ind igen for at give appen en nøgle."
        case .accessRefused:
            "Cloudflare Access afviser appens nøgle. Den kan være udløbet eller mangle adgang til din server."
        case .server(let status, let message):
            message.map { "Serveren svarede: \($0)" } ?? "Serveren svarede med fejl \(status)."
        }
    }
}
