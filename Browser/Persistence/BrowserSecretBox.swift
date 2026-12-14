import CryptoKit
import Foundation
import os
import Security

/// Seals passwords and passkey private keys before they're written to a profile's database.
///
/// Each profile has one random 256-bit key, kept as a single item in the login keychain; everything it
/// protects lives in the database with AES-GCM. Nothing here touches iCloud Keychain or Apple Passwords.
enum BrowserSecretBox {
    enum Failure: LocalizedError {
        case keyUnavailable(OSStatus)
        case unreadable

        var errorDescription: String? {
            switch self {
            case .keyUnavailable(let status):
                let reason = SecCopyErrorMessageString(status, nil) as String? ?? "error \(status)"
                return "Aria's encryption key for this profile isn't available (\(reason))."
            case .unreadable:
                return "A saved secret couldn't be decrypted."
            }
        }
    }

    /// Named after the app, so a test copy with its own bundle id never touches the real app's key.
    private static let service = (Bundle.main.bundleIdentifier ?? "com.ryankuah.browser") + ".v3.secrets"
    private static let keys = OSAllocatedUnfairLock<[String: Data]>(initialState: [:])

    static func seal(_ plaintext: Data, profileID: String) throws -> Data {
        let key = SymmetricKey(data: try keyData(for: profileID))
        guard let combined = try AES.GCM.seal(plaintext, using: key).combined else { throw Failure.unreadable }
        return combined
    }

    static func open(_ sealed: Data, profileID: String) throws -> Data {
        let key = SymmetricKey(data: try keyData(for: profileID))
        do {
            return try AES.GCM.open(AES.GCM.SealedBox(combined: sealed), using: key)
        } catch {
            throw Failure.unreadable
        }
    }

    static func seal(_ text: String, profileID: String) throws -> Data {
        try seal(Data(text.utf8), profileID: profileID)
    }

    static func openString(_ sealed: Data, profileID: String) throws -> String {
        guard let text = String(data: try open(sealed, profileID: profileID), encoding: .utf8) else {
            throw Failure.unreadable
        }
        return text
    }

    /// An add-on key cannot open a native credential or another package's ciphertext.
    static func addonKey(profileID: String, owner: String) throws -> SymmetricKey {
        HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: try keyData(for: profileID)),
                               info: Data(("aria.addon.v3/" + owner).utf8), outputByteCount: 32)
    }

    /// Forgets a deleted profile's key, which makes anything left in its database unreadable.
    static func deleteKey(for profileID: String) {
        keys.withLock { _ = $0.removeValue(forKey: profileID) }
        _ = SecItemDelete(query(for: profileID) as CFDictionary)
    }

    private static func keyData(for profileID: String) throws -> Data {
        if let cached = keys.withLock({ $0[profileID] }) { return cached }

        var lookup = query(for: profileID)
        lookup[kSecReturnData as String] = true
        lookup[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(lookup as CFDictionary, &item)
        if status == errSecSuccess, let data = item as? Data, data.count == 32 {
            keys.withLock { $0[profileID] = data }
            return data
        }
        guard status == errSecItemNotFound else { throw Failure.keyUnavailable(status) }

        var generated = Data(count: 32)
        let random = generated.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, 32, $0.baseAddress!) }
        guard random == errSecSuccess else { throw Failure.keyUnavailable(random) }
        let bytes = generated
        var add = query(for: profileID)
        add[kSecValueData as String] = bytes
        add[kSecAttrLabel as String] = "Aria profile encryption key"
        add[kSecAttrDescription as String] = "Encrypts the passwords and passkeys Aria saves"
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        let added = SecItemAdd(add as CFDictionary, nil)
        guard added == errSecSuccess else { throw Failure.keyUnavailable(added) }
        keys.withLock { $0[profileID] = bytes }
        return bytes
    }

    private static func query(for profileID: String) -> [String: Any] {
        [
            kSecUseDataProtectionKeychain as String: false,
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: profileID.isEmpty ? BrowserProfile.defaultID : profileID,
        ]
    }
}
