import Foundation
import Security
import SparkyKit

/// Keeps the login in the Keychain. It can be read while the phone is locked,
/// so the background check for coach messages works, and never leaves the phone.
enum AccountStorage {
    private static var query: [CFString: Any] {
        [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: "SparkySimple",
            kSecAttrAccount: "account",
        ]
    }

    static func load() -> Account? {
        var query = query
        query[kSecReturnData] = true
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
            let data = result as? Data
        else { return nil }
        return try? JSONDecoder().decode(Account.self, from: data)
    }

    static func save(_ account: Account) {
        guard let data = try? JSONEncoder().encode(account) else { return }
        delete()
        var query = query
        query[kSecValueData] = data
        query[kSecAttrAccessible] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let status = SecItemAdd(query as CFDictionary, nil)
        assert(status == errSecSuccess, "Keychain: \(status)")
    }

    static func delete() {
        SecItemDelete(query as CFDictionary)
    }
}
