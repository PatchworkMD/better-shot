import Foundation
import Security

/// Keychain storage for the paired deck/relay bearer token. The token is
/// the only secret the app keeps, so it lives in a this-device-only,
/// after-first-unlock Keychain item: it never migrates to another device
/// or a backup, and it is never logged, cached in UserDefaults, or exposed
/// through any interface.
enum MobileKeychain {
    enum KeychainError: Error {
        case unhandled(OSStatus)
    }

    private static let service = "com.bettershot.mobile"
    private static let pairedTokenAccount = "paired-bearer-token"

    // MARK: Paired bearer token

    /// Saves the token, replacing any previous item.
    static func savePairedToken(_ token: String) throws {
        let data = Data(token.utf8)
        var query = baseQuery(account: pairedTokenAccount)
        SecItemDelete(query as CFDictionary)
        query[kSecValueData as String] = data
        query[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let status = SecItemAdd(query as CFDictionary, nil)
        guard status == errSecSuccess else {
            throw KeychainError.unhandled(status)
        }
    }

    /// Reads the token, or nil when nothing is stored or the item is
    /// locked. Never logs or surfaces the value.
    static func readPairedToken() -> String? {
        var query = baseQuery(account: pairedTokenAccount)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    /// Removes the token; a missing item is already removed.
    static func deletePairedToken() {
        SecItemDelete(baseQuery(account: pairedTokenAccount) as CFDictionary)
    }

    private static func baseQuery(account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }
}
