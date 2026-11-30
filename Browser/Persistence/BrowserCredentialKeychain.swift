import Foundation
import Security

enum BrowserCredentialKeychainError: LocalizedError {
    case unexpectedPasswordData
    case unhandledStatus(OSStatus)

    var errorDescription: String? {
        switch self {
        case .unexpectedPasswordData:
            return "The stored password could not be decoded."
        case .unhandledStatus(let status):
            return SecCopyErrorMessageString(status, nil) as String? ?? "Keychain error \(status)."
        }
    }
}

enum BrowserCredentialKeychain {
    static func securityDomain(for profileID: String) -> String {
        if profileID == BrowserProfile.defaultID || profileID.isEmpty {
            return "com.ryankuah.browser"
        }
        return "com.ryankuah.browser.profile.\(profileID)"
    }

    static func savePassword(_ password: String, for credential: StoredLoginCredential, profileID: String) throws {
        let passwordData = Data(password.utf8)
        var query = baseQuery(for: credential, profileID: profileID)
        query[kSecValueData as String] = passwordData

        let addStatus = SecItemAdd(query as CFDictionary, nil)
        if addStatus == errSecSuccess {
            return
        }

        if addStatus == errSecDuplicateItem {
            try updatePassword(password, for: credential, profileID: profileID)
            return
        }

        throw BrowserCredentialKeychainError.unhandledStatus(addStatus)
    }

    static func updatePassword(_ password: String, for credential: StoredLoginCredential, profileID: String) throws {
        let update: [String: Any] = [
            kSecValueData as String: Data(password.utf8)
        ]

        let status = SecItemUpdate(matchQuery(for: credential, profileID: profileID) as CFDictionary, update as CFDictionary)
        guard status == errSecSuccess else {
            throw BrowserCredentialKeychainError.unhandledStatus(status)
        }
    }

    static func password(for credential: StoredLoginCredential, profileID: String) throws -> String {
        var query = matchQuery(for: credential, profileID: profileID)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess else {
            throw BrowserCredentialKeychainError.unhandledStatus(status)
        }

        guard let data = item as? Data,
              let password = String(data: data, encoding: .utf8) else {
            throw BrowserCredentialKeychainError.unexpectedPasswordData
        }

        return password
    }

    static func deletePassword(for credential: StoredLoginCredential, profileID: String) throws {
        let status = SecItemDelete(matchQuery(for: credential, profileID: profileID) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw BrowserCredentialKeychainError.unhandledStatus(status)
        }
    }

    static func deleteAllPasswords(for profileID: String) {
        guard profileID != BrowserProfile.defaultID, !profileID.isEmpty else { return }
        let query: [String: Any] = [
            kSecUseDataProtectionKeychain as String: false,
            kSecClass as String: kSecClassInternetPassword,
            kSecAttrSecurityDomain as String: securityDomain(for: profileID),
        ]
        _ = SecItemDelete(query as CFDictionary)
    }

    private static func baseQuery(for credential: StoredLoginCredential, profileID: String) -> [String: Any] {
        var query = matchQuery(for: credential, profileID: profileID)
        query[kSecAttrLabel as String] = "Aria password for \(credential.displayHost)"
        query[kSecAttrDescription as String] = "Website password saved by Aria"
        return query
    }

    private static func matchQuery(for credential: StoredLoginCredential, profileID: String) -> [String: Any] {
        var query: [String: Any] = [
            // Developer ID builds store passwords in the macOS login keychain.
            kSecUseDataProtectionKeychain as String: false,
            kSecClass as String: kSecClassInternetPassword,
            kSecAttrSecurityDomain as String: securityDomain(for: profileID),
            kSecAttrServer as String: credential.host,
            kSecAttrAccount as String: credential.username
        ]

        if let protocolValue = protocolValue(for: credential.scheme) {
            query[kSecAttrProtocol as String] = protocolValue
        }

        if let port = credential.port {
            query[kSecAttrPort as String] = port
        }

        return query
    }

    private static func protocolValue(for scheme: String) -> CFString? {
        switch scheme.lowercased() {
        case "http":
            return kSecAttrProtocolHTTP
        case "https":
            return kSecAttrProtocolHTTPS
        default:
            return nil
        }
    }
}
