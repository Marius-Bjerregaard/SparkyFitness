import Foundation
import Security
import SparkyKit

/// Keeps the login in the Keychain. It can be read while the phone is locked,
/// so the background check for coach messages works, and never leaves the phone.
enum AccountStorage {
    private static func query(_ item: String) -> [CFString: Any] {
        [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: "SparkySimple",
            kSecAttrAccount: item,
        ]
    }

    static func load() -> Account? { load("account") }

    static func save(_ account: Account) { save(account, as: "account") }

    static func delete() { delete("account") }

    /// The key to Cloudflare Access outlives a login the server ended, as
    /// Cloudflare shows it only once.
    static var accessKey: AccessKey? {
        get { load("access") }
        set { if let newValue { save(newValue, as: "access") } else { delete("access") } }
    }

    private static func load<Value: Decodable>(_ item: String) -> Value? {
        var query = query(item)
        query[kSecReturnData] = true
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
            let data = result as? Data
        else { return nil }
        return try? JSONDecoder().decode(Value.self, from: data)
    }

    private static func save(_ value: some Encodable, as item: String) {
        guard let data = try? JSONEncoder().encode(value) else { return }
        delete(item)
        var query = query(item)
        query[kSecValueData] = data
        query[kSecAttrAccessible] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let status = SecItemAdd(query as CFDictionary, nil)
        assert(status == errSecSuccess, "Keychain: \(status)")
    }

    private static func delete(_ item: String) {
        SecItemDelete(query(item) as CFDictionary)
    }
}
