import CryptoKit
import Foundation

/// A software WebAuthn authenticator: the encoding a site expects back from `navigator.credentials`.
/// Keys are P-256 (ES256, COSE algorithm -7) and attestation is "none".
enum WebAuthn {
    static let es256: Int = -7

    /// Authenticator data flags.
    private static let userPresent: UInt8 = 0x01
    private static let userVerified: UInt8 = 0x04
    private static let attestedCredentialData: UInt8 = 0x40

    struct Failure: Error {
        let name: String
        let message: String

        static let notAllowed = Failure(name: "NotAllowedError", message: "The operation either timed out or was not allowed.")
        static func security(_ message: String) -> Failure { Failure(name: "SecurityError", message: message) }
    }

    // MARK: Origins and relying parties

    /// The page's origin as WebAuthn reports it, or nil when it isn't a secure context.
    static func origin(scheme: String, host: String, port: Int) -> String? {
        let scheme = scheme.lowercased(), host = host.lowercased()
        guard !host.isEmpty else { return nil }
        let isLocal = host == "localhost" || host.hasSuffix(".localhost") || host == "127.0.0.1" || host == "::1"
        guard scheme == "https" || (scheme == "http" && isLocal) else { return nil }
        let defaultPort = scheme == "https" ? 443 : 80
        return port == 0 || port == defaultPort ? "\(scheme)://\(host)" : "\(scheme)://\(host):\(port)"
    }

    static func origin(of url: URL) -> String? {
        origin(scheme: url.scheme ?? "", host: url.host ?? "", port: url.port ?? 0)
    }

    /// The relying party a page may use: its own host or a parent domain of it, but never a public suffix.
    static func relyingParty(_ requested: String?, host: String) async throws -> String {
        let host = host.lowercased()
        guard let requested, !requested.isEmpty else { return host }
        let rpID = requested.lowercased()
        // WebKit supplies the origin host. Parent checks use a canonical ASCII DNS name.
        guard rpID == host || rpID.utf8.allSatisfy({ byte in
            (97...122).contains(byte) || (48...57).contains(byte) || byte == 45 || byte == 46
        }) else { throw Failure.security("Invalid relying party ID.") }
        guard host == rpID || host.hasSuffix("." + rpID) else {
            throw Failure.security("The relying party ID isn't a registrable domain suffix of the page's origin.")
        }
        if rpID == host { return rpID }
        guard !host.allSatisfy({ $0.isNumber || $0 == "." }),
              await PublicSuffixList.allowsParent(rpID) else {
            throw Failure.security("The relying party ID is a public suffix.")
        }
        return rpID
    }

    // MARK: Responses

    static func clientDataJSON(type: String, challenge: Data, origin: String) -> Data {
        // Written the way browsers do, without escaping "/", for servers that compare it byte for byte.
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        func quoted(_ value: String) -> String {
            (try? encoder.encode(value)).flatMap { String(data: $0, encoding: .utf8) } ?? "\"\""
        }
        let json = "{\"type\":\(quoted(type)),\"challenge\":\(quoted(base64URL(challenge))),\"origin\":\(quoted(origin)),\"crossOrigin\":false}"
        return Data(json.utf8)
    }

    static func authenticatorData(rpID: String, verified: Bool, signCount: UInt32, attested: Data? = nil) -> Data {
        var data = Data(SHA256.hash(data: Data(rpID.utf8)))
        var flags = userPresent
        if verified { flags |= userVerified }
        if attested != nil { flags |= attestedCredentialData }
        data.append(flags)
        withUnsafeBytes(of: signCount.bigEndian) { data.append(contentsOf: $0) }
        if let attested { data.append(attested) }
        return data
    }

    /// What `navigator.credentials.create()` answers with, as base64url strings the page bridge decodes.
    static func registration(
        credentialID: Data,
        key: P256.Signing.PrivateKey,
        rpID: String,
        origin: String,
        challenge: Data,
        verified: Bool,
        credProps: Bool
    ) -> [String: Any] {
        let publicKey = key.publicKey
        var attested = Data(count: 16) // AAGUID: none
        attested.append(UInt8(credentialID.count >> 8))
        attested.append(UInt8(credentialID.count & 0xFF))
        attested.append(credentialID)
        attested.append(coseKey(publicKey))
        let authData = authenticatorData(rpID: rpID, verified: verified, signCount: 0, attested: attested)
        let attestation = CBOR.encode(.map([
            (.text("fmt"), .text("none")),
            (.text("attStmt"), .map([])),
            (.text("authData"), .bytes(authData)),
        ]))
        var result: [String: Any] = [
            "id": base64URL(credentialID),
            "clientDataJSON": base64URL(clientDataJSON(type: "webauthn.create", challenge: challenge, origin: origin)),
            "attestationObject": base64URL(attestation),
            "authenticatorData": base64URL(authData),
            "publicKey": base64URL(publicKey.derRepresentation),
        ]
        if credProps { result["extensions"] = ["credProps": ["rk": true]] }
        return result
    }

    /// What `navigator.credentials.get()` answers with.
    static func assertion(
        credentialID: String,
        userHandle: Data,
        key: P256.Signing.PrivateKey,
        rpID: String,
        origin: String,
        challenge: Data,
        verified: Bool
    ) throws -> [String: Any] {
        let clientData = clientDataJSON(type: "webauthn.get", challenge: challenge, origin: origin)
        let authData = authenticatorData(rpID: rpID, verified: verified, signCount: 0)
        var signed = authData
        signed.append(Data(SHA256.hash(data: clientData)))
        let signature = try key.signature(for: signed)
        return [
            "id": credentialID,
            "clientDataJSON": base64URL(clientData),
            "authenticatorData": base64URL(authData),
            "signature": base64URL(signature.derRepresentation),
            "userHandle": base64URL(userHandle),
        ]
    }

    /// An EC2 P-256 public key in COSE form.
    static func coseKey(_ key: P256.Signing.PublicKey) -> Data {
        let point = key.x963Representation // 0x04 || x || y
        return CBOR.encode(.map([
            (.unsigned(1), .unsigned(2)),           // kty: EC2
            (.unsigned(3), .negative(es256)),       // alg: ES256
            (.negative(-1), .unsigned(1)),          // crv: P-256
            (.negative(-2), .bytes(point.subdata(in: 1..<33))),
            (.negative(-3), .bytes(point.subdata(in: 33..<65))),
        ]))
    }

    // MARK: Base64url

    static func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    static func data(base64URL text: String) -> Data? {
        var base64 = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        base64 += String(repeating: "=", count: (4 - base64.count % 4) % 4)
        return Data(base64Encoded: base64)
    }
}

/// The little CBOR WebAuthn needs, written in canonical order by the caller.
enum CBOR {
    indirect enum Value {
        case unsigned(Int)
        case negative(Int)
        case bytes(Data)
        case text(String)
        case map([(Value, Value)])
    }

    static func encode(_ value: Value) -> Data {
        var out = Data()
        write(value, to: &out)
        return out
    }

    private static func write(_ value: Value, to out: inout Data) {
        switch value {
        case .unsigned(let number):
            header(0, UInt64(number), to: &out)
        case .negative(let number):
            header(1, UInt64(-1 - number), to: &out)
        case .bytes(let data):
            header(2, UInt64(data.count), to: &out)
            out.append(data)
        case .text(let text):
            let data = Data(text.utf8)
            header(3, UInt64(data.count), to: &out)
            out.append(data)
        case .map(let pairs):
            header(5, UInt64(pairs.count), to: &out)
            for (key, item) in pairs {
                write(key, to: &out)
                write(item, to: &out)
            }
        }
    }

    private static func header(_ major: UInt8, _ length: UInt64, to out: inout Data) {
        let type = major << 5
        switch length {
        case 0..<24:
            out.append(type | UInt8(length))
        case 24..<0x100:
            out.append(type | 24)
            out.append(UInt8(length))
        case 0x100..<0x10000:
            out.append(type | 25)
            withUnsafeBytes(of: UInt16(length).bigEndian) { out.append(contentsOf: $0) }
        default:
            out.append(type | 26)
            withUnsafeBytes(of: UInt32(truncatingIfNeeded: length).bigEndian) { out.append(contentsOf: $0) }
        }
    }
}

/// Parent RP IDs must sit below both registry and private hosting boundaries.
/// The bundled list includes exact rules, wildcard rules and their exceptions.
enum PublicSuffixList {
    private static let loadTask: Task<Set<String>?, Never> = Task.detached(priority: .userInitiated) {
        guard let url = Bundle.main.url(forResource: "public_suffix_list", withExtension: "dat"),
              let source = try? String(contentsOf: url, encoding: .utf8),
              source.contains("// ===END PRIVATE DOMAINS===") else { return nil }
        var result = Set<String>()
        result.reserveCapacity(11_000)
        for line in source.split(whereSeparator: \.isNewline) where !line.hasPrefix("//") {
            let rule = String(line)
            let prefix = rule.hasPrefix("*.") ? "*." : (rule.hasPrefix("!") ? "!" : "")
            let domain = String(rule.dropFirst(prefix.count))
            if domain.utf8.allSatisfy({ $0 < 128 }) {
                result.insert(rule)
            } else if let ascii = URLComponents(string: "https://" + domain)?.encodedHost {
                result.insert(prefix + ascii.lowercased())
            } else {
                return nil
            }
        }
        return result
    }

    static func allowsParent(_ domain: String) async -> Bool {
        let labels = domain.components(separatedBy: ".")
        guard labels.count >= 2, labels.allSatisfy({ !$0.isEmpty }),
              let rules = await loadTask.value else { return false }
        if rules.contains("!" + domain) { return true }
        return !rules.contains(domain) && !rules.contains("*." + labels.dropFirst().joined(separator: "."))
    }
}
