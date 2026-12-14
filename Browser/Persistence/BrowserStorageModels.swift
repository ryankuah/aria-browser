import Foundation

struct WindowSnapshot: Sendable {
    let pages: [BrowserPageSnapshot]
    let focused: UUID?
    let presentation: AnyJSON
}

struct StoredBrowserSession: Sendable {
    let focusedPageID: UUID?
    let pages: [StoredBrowserPage]
}

struct StoredBrowserPage: Sendable {
    let id: UUID
    let position: Int
    let title: String
    let url: URL?
    let faviconData: Data?
}

struct BrowserPageSnapshot: Sendable {
    let id: UUID
    let position: Int
    let title: String
    let url: URL?
}

struct StoredBrowserBookmark: Sendable {
    let id: UUID
    let position: Int
    let title: String
    let url: URL
}

struct StoredHistoryVisit: Sendable, Identifiable {
    let id: Int64
    let title: String
    let url: URL
    let visitedAt: Date
    let faviconData: Data?
}

struct StoredHistoryTreeNode: Sendable, Identifiable {
    let id: Int64
    let journeyID: UUID
    let parentID: Int64?
    let title: String
    let url: URL
    let visitedAt: Date
    let faviconData: Data?
}

struct StoredMediaPermissionDecision: Sendable {
    let origin: String
    let deviceKind: String
    let isAllowed: Bool
}

struct StoredHistorySnapshot: Sendable {
    let visits: [StoredHistoryVisit]
    let treeNodes: [StoredHistoryTreeNode]
    let faviconsByOrigin: [String: Data]
}

struct StoredLoginCredential: Sendable, Identifiable, Equatable {
    let id: UUID
    let origin: String
    let scheme: String
    let host: String
    let port: Int?
    let username: String
    let usernameFieldName: String?
    let passwordFieldName: String?
    let createdAt: Date
    let updatedAt: Date
    var lastUsedAt: Date?

    var displayHost: String {
        if let port {
            return "\(host):\(port)"
        }
        return host
    }

    /// Canonical normalized origin (`scheme://host[:nonDefaultPort]`) used for strict origin matching.
    var normalizedOrigin: String {
        if !origin.isEmpty,
           (origin.hasPrefix("https://") || origin.hasPrefix("http://")),
           origin.utf8.allSatisfy({ !($0 >= 65 && $0 <= 90) && $0 > 32 }) {
            return origin
        }
        return Self.canonicalOrigin(scheme: scheme, host: host, port: port)
    }

    static func canonicalOrigin(scheme: String, host: String, port: Int?) -> String {
        let lowerScheme = scheme.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let lowerHost = host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let effectivePort = effectivePort(for: lowerScheme, explicitPort: port)
        let defaultPort = defaultPort(for: lowerScheme)
        if let effectivePort, effectivePort != defaultPort {
            return "\(lowerScheme)://\(lowerHost):\(effectivePort)"
        }
        return "\(lowerScheme)://\(lowerHost)"
    }

    static func parseOrigin(from raw: String) -> (origin: String, scheme: String, host: String, port: Int?)? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let candidate = trimmed.contains("://") ? trimmed : "https://\(trimmed)"
        guard let components = URLComponents(string: candidate),
              let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = components.host?.lowercased(),
              !host.isEmpty else {
            return nil
        }
        let defaultP = defaultPort(for: scheme)
        let normalizedPort: Int? = {
            guard let p = components.port, p != defaultP else { return nil }
            return p
        }()
        let origin = canonicalOrigin(scheme: scheme, host: host, port: normalizedPort)
        return (origin, scheme, host, normalizedPort)
    }

    static func normalizedOrigin(for url: URL?) -> String? {
        guard let url,
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = url.host?.lowercased(),
              !host.isEmpty else {
            return nil
        }
        return canonicalOrigin(scheme: scheme, host: host, port: url.port)
    }

    private static func defaultPort(for scheme: String) -> Int? {
        switch scheme {
        case "http": return 80
        case "https": return 443
        default: return nil
        }
    }

    private static func effectivePort(for scheme: String, explicitPort: Int?) -> Int? {
        explicitPort ?? defaultPort(for: scheme)
    }
}

/// A passkey Aria made for a site. Its private key stays sealed in the database and is only read to sign in.
struct StoredPasskey: Sendable, Identifiable, Equatable {
    /// The credential id, base64url-encoded.
    let id: String
    let rpID: String
    let userHandle: Data
    let userName: String
    let displayName: String
    var signCount: UInt32
    let createdAt: Date
    var lastUsedAt: Date?
}

struct StoredDatabaseTable: Sendable, Equatable {
    let name: String
    let columns: [String]
    let rowCount: Int
}

struct StoredDatabaseQueryResult: Sendable, Equatable {
    let sql: String
    let columns: [String]
    let rows: [[String: AnyJSON]]
    let rowCount: Int
    let truncated: Bool
    let error: String?
}

struct StoredDatabaseOverview: Sendable {
    let path: String
    let tables: [StoredDatabaseTable]
    let kv: [String: [String: AnyJSON]]
    let settings: [String: String]
}

enum BrowserDatabaseError: LocalizedError {
    case openFailed(String)
    case sqliteFailure(String)
    case invalidApplicationSupportDirectory

    var errorDescription: String? {
        switch self {
        case .openFailed(let message), .sqliteFailure(let message):
            return message
        case .invalidApplicationSupportDirectory:
            return "Could not locate the Application Support directory."
        }
    }
}

struct CredentialImport: Identifiable, Equatable, Sendable {
    let id: Int64
    let collection: String
    let row: AnyJSON?
    var site: String? {
        if collection == "sealed_passkeys" {
            guard let rp = row?["rpId"]?.string, !rp.isEmpty, URL(string: "https://" + rp)?.host == rp else { return nil }
            return rp
        }
        guard let text = row?["origin"]?.string, let url = URL(string: text),
              StoredLoginCredential.normalizedOrigin(for: url) == text else { return nil }
        return text
    }
    var account: String { row?["username"]?.string ?? row?["userName"]?.string ?? "" }
    var kind: String {
        switch collection {
        case "sealed_logins": "Password"
        case "sealed_passkeys": "Passkey"
        default: "Never save"
        }
    }
}
