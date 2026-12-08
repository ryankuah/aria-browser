import Foundation
import LocalAuthentication
import Security
import SQLite3

/// Profile-scoped SQLite connection manager exposed to add-ons with `"sqlite"` permission.
///
/// - `open("browser")` opens the profile's `browser.sqlite` so storage add-ons can adopt
///   existing tables (`history_visits`, `bookmarks`, `favicons`, `settings`, `addon_kv`) in place.
/// - Any other name opens `<profile>/AddonData/<addonName>/<sanitized>.sqlite`.
/// - Secret tables (`login_credentials`, `passkeys`, `password_never_save`) are strictly denied
///   via `sqlite3_set_authorizer`, regardless of SQL statement shape.
/// One open database. Its lock is held for every operation and for closing, so the connection is never
/// freed while a query on an add-on's queue is still using it.
private final class KernelSQLiteHandle: @unchecked Sendable {
    let db: OpaquePointer
    /// The VM that opened it; only that VM may use or close it.
    let owner: String
    let url: URL
    let lock = NSLock()
    var isClosed = false

    init(db: OpaquePointer, owner: String, url: URL) {
        self.db = db
        self.owner = owner
        self.url = url
    }

    func close() {
        lock.lock()
        defer { lock.unlock() }
        guard !isClosed else { return }
        isClosed = true
        _ = sqlite3_close_v2(db)
    }
}

final class KernelSQLiteStore: @unchecked Sendable {
    private static let deniedSecretTables: Set<String> = [
        "login_credentials",
        "passkeys",
        "password_never_save",
    ]

    private static let allowedReadPragmas: Set<String> = [
        "table_info",
        "table_xinfo",
        "index_list",
        "index_info",
        "foreign_key_list",
        "user_version",
    ]

    private let lock = NSLock()
    private var profileDirectory: URL
    private var browserDatabaseURL: URL
    private var handles: [String: KernelSQLiteHandle] = [:]
    private var nextHandleID: UInt64 = 0

    init(profileDirectory: URL, browserDatabaseURL: URL) {
        self.profileDirectory = profileDirectory
        self.browserDatabaseURL = browserDatabaseURL
    }

    func updateProfile(directory: URL, browserDatabaseURL: URL) {
        closeAll()
        lock.lock()
        self.profileDirectory = directory
        self.browserDatabaseURL = browserDatabaseURL
        lock.unlock()
    }

    /// Opens a database for `addonName`, owned by the VM identified by `owner`.
    func open(name: String, addonName: String, owner: String) throws -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw BrowserDatabaseError.sqliteFailure("Database name cannot be empty.")
        }

        let targetURL: URL
        lock.lock()
        let currentProfileDir = profileDirectory
        let currentBrowserDB = browserDatabaseURL
        lock.unlock()

        if trimmed == "browser" {
            // Ensure base schema & WAL mode exist before any add-on queries browser.sqlite.
            if let initDB = try? BrowserDatabase.open(at: currentBrowserDB) {
                initDB.close()
            }
            targetURL = currentBrowserDB
        } else {
            let safeName = trimmed
                .replacingOccurrences(of: #"[^A-Za-z0-9._-]"#, with: "_", options: .regularExpression)
                .trimmingCharacters(in: CharacterSet(charactersIn: "."))
            guard !safeName.isEmpty else {
                throw BrowserDatabaseError.sqliteFailure("Invalid database name \"\(trimmed)\".")
            }
            let fileName = safeName.hasSuffix(".sqlite") ? safeName : "\(safeName).sqlite"
            let dir = currentProfileDir
                .appendingPathComponent("AddonData", isDirectory: true)
                .appendingPathComponent(Self.sanitizeComponent(addonName), isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            targetURL = dir.appendingPathComponent(fileName)
        }

        var db: OpaquePointer?
        let flags = SQLite.openReadWrite | SQLite.openCreate | SQLite.openFullMutex
        let result = targetURL.path.withCString { sqlite3_open_v2($0, &db, flags, nil) }
        guard result == SQLite.ok, let db else {
            let message = db.map { SQLite.message(for: $0) } ?? "Unable to open SQLite database."
            if let db { _ = sqlite3_close_v2(db) }
            throw BrowserDatabaseError.openFailed(message)
        }

        do {
            try Self.execRaw(db, "PRAGMA foreign_keys = ON")
            try Self.execRaw(db, "PRAGMA busy_timeout = 5000")
            try Self.execRaw(db, "PRAGMA journal_mode = WAL")
            try Self.execRaw(db, "PRAGMA synchronous = NORMAL")
        } catch {
            _ = sqlite3_close_v2(db)
            throw error
        }

        // Install strict authorizer AFTER pragma configuration.
        sqlite3_set_authorizer(db, { _, actionCode, arg1, arg2, dbName, _ in
            if let dbName {
                let dbString = String(cString: dbName).lowercased()
                if !dbString.isEmpty && dbString != "main" && dbString != "temp" {
                    return SQLITE_DENY
                }
            }
            let target1 = arg1.map { String(cString: $0).lowercased() }
            let target2 = arg2.map { String(cString: $0).lowercased() }
            func touchesSecretTable() -> Bool {
                if let target1, KernelSQLiteStore.deniedSecretTables.contains(target1) { return true }
                if let target2, KernelSQLiteStore.deniedSecretTables.contains(target2) { return true }
                return false
            }
            switch actionCode {
            case SQLITE_ATTACH, SQLITE_DETACH:
                return SQLITE_DENY
            case SQLITE_PRAGMA:
                if let target1, KernelSQLiteStore.allowedReadPragmas.contains(target1) {
                    return SQLITE_OK
                }
                return SQLITE_DENY
            case SQLITE_READ, SQLITE_INSERT, SQLITE_UPDATE, SQLITE_DELETE,
                 SQLITE_CREATE_TABLE, SQLITE_DROP_TABLE, SQLITE_ALTER_TABLE,
                 SQLITE_CREATE_INDEX, SQLITE_DROP_INDEX, SQLITE_REINDEX,
                 SQLITE_CREATE_TRIGGER, SQLITE_DROP_TRIGGER,
                 SQLITE_CREATE_VIEW, SQLITE_DROP_VIEW:
                if touchesSecretTable() {
                    return SQLITE_DENY
                }
                return SQLITE_OK
            case SQLITE_SELECT, SQLITE_FUNCTION, SQLITE_RECURSIVE,
                 SQLITE_TRANSACTION, SQLITE_SAVEPOINT,
                 SQLITE_CREATE_TEMP_TABLE, SQLITE_DROP_TEMP_TABLE,
                 SQLITE_CREATE_TEMP_INDEX, SQLITE_DROP_TEMP_INDEX,
                 SQLITE_CREATE_TEMP_VIEW, SQLITE_DROP_TEMP_VIEW,
                 SQLITE_CREATE_TEMP_TRIGGER, SQLITE_DROP_TEMP_TRIGGER:
                return SQLITE_OK
            default:
                return SQLITE_DENY
            }
        }, nil)

        lock.lock()
        nextHandleID &+= 1
        let handle = "db-\(nextHandleID)"
        handles[handle] = KernelSQLiteHandle(db: db, owner: owner, url: targetURL)
        lock.unlock()
        return handle
    }

    func query(handle: String, owner: String, sql: String, params: [AnyJSON] = [], limit: Int = 2000) throws -> AnyJSON {
        let entry = try lockedConnection(for: handle, owner: owner)
        defer { entry.lock.unlock() }
        let db = entry.db
        let trimmed = sql.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw BrowserDatabaseError.sqliteFailure("SQL query cannot be empty.")
        }

        let statement = try SQLiteStatement(db: db, sql: trimmed)
        let maxRows = max(1, min(limit, 10_000))
        try Self.bindAll(params, to: statement)

        let colCount = statement.columnCount
        var columns: [String] = []
        var seen: [String: Int] = [:]
        for idx in 0..<colCount {
            let raw = statement.columnName(at: idx)
            let count = seen[raw, default: 0] + 1
            seen[raw] = count
            columns.append(count == 1 ? raw : "\(raw)_\(count)")
        }

        var rows: [AnyJSON] = []
        var truncated = false
        while try statement.step() == SQLite.row {
            if rows.count >= maxRows {
                truncated = true
                break
            }
            var row: [String: AnyJSON] = [:]
            row.reserveCapacity(Int(colCount))
            for idx in 0..<colCount {
                row[columns[Int(idx)]] = Self.readColumnJSON(statement, at: idx)
            }
            rows.append(.object(row))
        }

        return .object([
            "columns": .array(columns.map(AnyJSON.string)),
            "rows": .array(rows),
            "rowCount": AnyJSON(rows.count),
            "truncated": AnyJSON(truncated),
        ])
    }

    func exec(handle: String, owner: String, sql: String, params: [AnyJSON] = []) throws -> AnyJSON {
        let entry = try lockedConnection(for: handle, owner: owner)
        defer { entry.lock.unlock() }
        let db = entry.db
        let trimmed = sql.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw BrowserDatabaseError.sqliteFailure("SQL statement cannot be empty.")
        }

        let statement = try SQLiteStatement(db: db, sql: trimmed)
        try Self.bindAll(params, to: statement)
        while try statement.step() == SQLite.row {}

        return .object([
            "changes": AnyJSON(Int(sqlite3_changes(db))),
            "lastInsertRowId": AnyJSON(Double(sqlite3_last_insert_rowid(db))),
        ])
    }

    func transaction(handle: String, owner: String, statements: [(sql: String, params: [AnyJSON])]) throws -> AnyJSON {
        let entry = try lockedConnection(for: handle, owner: owner)
        defer { entry.lock.unlock() }
        let db = entry.db
        try Self.execRaw(db, "BEGIN IMMEDIATE TRANSACTION")
        do {
            var results: [AnyJSON] = []
            results.reserveCapacity(statements.count)
            for item in statements {
                let trimmed = item.sql.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { continue }
                let stmt = try SQLiteStatement(db: db, sql: trimmed)
                try Self.bindAll(item.params, to: stmt)
                while try stmt.step() == SQLite.row {}
                results.append(.object([
                    "changes": AnyJSON(Int(sqlite3_changes(db))),
                    "lastInsertRowId": AnyJSON(Double(sqlite3_last_insert_rowid(db))),
                ]))
            }
            try Self.execRaw(db, "COMMIT")
            return .array(results)
        } catch {
            try? Self.execRaw(db, "ROLLBACK")
            throw error
        }
    }

    func tables(handle: String, owner: String) throws -> AnyJSON {
        let entry = try lockedConnection(for: handle, owner: owner)
        defer { entry.lock.unlock() }
        let db = entry.db
        let listStmt = try SQLiteStatement(
            db: db,
            sql: """
            SELECT name FROM sqlite_master
            WHERE type = 'table'
              AND name NOT LIKE 'sqlite_%'
              AND name NOT IN ('login_credentials', 'passkeys', 'password_never_save')
            ORDER BY name ASC
            """
        )
        var names: [String] = []
        while try listStmt.step() == SQLite.row {
            if let name = listStmt.text(at: 0) { names.append(name) }
        }

        var result: [AnyJSON] = []
        for name in names {
            let escaped = name.replacingOccurrences(of: "\"", with: "\"\"")
            let colStmt = try SQLiteStatement(db: db, sql: "PRAGMA table_info(\"\(escaped)\")")
            var cols: [AnyJSON] = []
            while try colStmt.step() == SQLite.row {
                if let col = colStmt.text(at: 1) { cols.append(.string(col)) }
            }
            let countStmt = try SQLiteStatement(db: db, sql: "SELECT COUNT(*) FROM \"\(escaped)\"")
            let rowCount = (try countStmt.step() == SQLite.row) ? Int(countStmt.int64(at: 0)) : 0
            result.append(.object([
                "name": .string(name),
                "columns": .array(cols),
                "rowCount": AnyJSON(rowCount),
            ]))
        }
        return .array(result)
    }

    func close(handle: String, owner: String) {
        lock.lock()
        guard let entry = handles[handle], entry.owner == owner else {
            lock.unlock()
            return
        }
        handles.removeValue(forKey: handle)
        lock.unlock()
        entry.close()
    }

    /// Closes the handles one VM opened, waiting for any operation still running on them.
    func closeAll(forOwner owner: String) {
        lock.lock()
        let toClose = handles.filter { $0.value.owner == owner }
        for key in toClose.keys { handles.removeValue(forKey: key) }
        lock.unlock()
        for entry in toClose.values { entry.close() }
    }

    func closeAll() {
        lock.lock()
        let all = Array(handles.values)
        handles.removeAll()
        lock.unlock()
        for entry in all { entry.close() }
    }

    deinit {
        closeAll()
    }

    /// The handle, with its lock held; the caller unlocks it when the operation finishes.
    private func lockedConnection(for handle: String, owner: String) throws -> KernelSQLiteHandle {
        lock.lock()
        let entry = handles[handle]
        lock.unlock()
        guard let entry, entry.owner == owner else {
            throw BrowserDatabaseError.sqliteFailure("SQLite handle \"\(handle)\" is closed or invalid.")
        }
        entry.lock.lock()
        guard !entry.isClosed else {
            entry.lock.unlock()
            throw BrowserDatabaseError.sqliteFailure("SQLite handle \"\(handle)\" is closed or invalid.")
        }
        return entry
    }

    private static func bindAll(_ params: [AnyJSON], to statement: SQLiteStatement) throws {
        for (offset, param) in params.enumerated() {
            let index = Int32(offset + 1)
            if case .object(let dict) = param,
               dict.count == 1,
               let b64 = dict["__base64__"]?.string,
               let data = Data(base64Encoded: b64) {
                try statement.bind(data, at: index)
            } else {
                try statement.bind(json: param, at: index)
            }
        }
    }

    private static func readColumnJSON(_ statement: SQLiteStatement, at index: Int32) -> AnyJSON {
        if let data = statement.data(at: index) {
            // Check raw column type via columnJSONValue fallback only for non-BLOBs.
            let raw = statement.columnJSONValue(at: index)
            if case .string(let s) = raw, s.hasPrefix("[BLOB ") {
                return .object(["__base64__": .string(data.base64EncodedString())])
            }
            return raw
        }
        return statement.columnJSONValue(at: index)
    }

    private static func execRaw(_ db: OpaquePointer, _ sql: String) throws {
        var errorMessage: UnsafeMutablePointer<CChar>?
        let result = sql.withCString { sqlite3_exec(db, $0, nil, nil, &errorMessage) }
        guard result == SQLite.ok else {
            let message: String
            if let errorMessage {
                message = String(cString: errorMessage)
                sqlite3_free(errorMessage)
            } else {
                message = SQLite.message(for: db)
            }
            throw BrowserDatabaseError.sqliteFailure(message)
        }
    }

    static func sanitizeComponent(_ raw: String) -> String {
        let cleaned = raw.replacingOccurrences(of: #"[^A-Za-z0-9._-]"#, with: "_", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: "."))
        return cleaned.isEmpty ? "addon" : cleaned
    }
}

/// Sandboxed per-add-on file system access restricted to `<profile>/AddonData/<addonName>/`.
final class KernelFileStore: @unchecked Sendable {
    private let lock = NSLock()
    private var profileDirectory: URL

    init(profileDirectory: URL) {
        self.profileDirectory = profileDirectory
    }

    func updateProfile(directory: URL) {
        lock.lock()
        self.profileDirectory = directory
        lock.unlock()
    }

    private func root(for addonName: String) throws -> URL {
        lock.lock()
        let base = profileDirectory
        lock.unlock()
        let dir = base
            .appendingPathComponent("AddonData", isDirectory: true)
            .appendingPathComponent(KernelSQLiteStore.sanitizeComponent(addonName), isDirectory: true)
            .standardizedFileURL
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func resolvedURL(relativePath: String, addonName: String) throws -> URL {
        let rootURL = try root(for: addonName)
        let trimmed = relativePath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.hasPrefix("/") else {
            throw AddonRuntimeError.executionFailed(addon: addonName, message: "Path must be relative and non-empty.")
        }
        let candidate = rootURL.appendingPathComponent(trimmed).standardizedFileURL
        let rootPrefix = rootURL.path.hasSuffix("/") ? rootURL.path : rootURL.path + "/"
        guard candidate.path.hasPrefix(rootPrefix) else {
            throw AddonRuntimeError.executionFailed(addon: addonName, message: "Path escapes add-on data directory.")
        }
        return candidate
    }

    func readText(path: String, addonName: String) throws -> String? {
        let url = try resolvedURL(relativePath: path, addonName: addonName)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return try String(contentsOf: url, encoding: .utf8)
    }

    func writeText(path: String, text: String, addonName: String) throws {
        let url = try resolvedURL(relativePath: path, addonName: addonName)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url, options: .atomic)
    }

    func exists(path: String, addonName: String) throws -> Bool {
        let url = try resolvedURL(relativePath: path, addonName: addonName)
        return FileManager.default.fileExists(atPath: url.path)
    }

    func remove(path: String, addonName: String) throws -> Bool {
        let url = try resolvedURL(relativePath: path, addonName: addonName)
        guard FileManager.default.fileExists(atPath: url.path) else { return false }
        try FileManager.default.removeItem(at: url)
        return true
    }

    func list(path: String?, addonName: String) throws -> [String] {
        let dir: URL
        if let path, !path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            dir = try resolvedURL(relativePath: path, addonName: addonName)
        } else {
            dir = try root(for: addonName)
        }
        guard FileManager.default.fileExists(atPath: dir.path) else { return [] }
        return try FileManager.default.contentsOfDirectory(atPath: dir.path).sorted()
    }
}

/// Permission-checked HTTP(S) client for `kernel.fetch`.
/// Stops a fetch from following a redirect to a URL the add-on isn't allowed to reach.
private final class AddonRedirectGuard: NSObject, URLSessionTaskDelegate, Sendable {
    let manifest: AddonManifest

    init(manifest: AddonManifest) {
        self.manifest = manifest
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? {
        guard let url = request.url, let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              manifest.allowsNetwork(url: url) else { return nil }
        return request
    }
}

final class KernelNetworkClient: @unchecked Sendable {
    private static let maxResponseBytes = 8 * 1024 * 1024
    private let session: URLSession

    init() {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 30
        self.session = URLSession(configuration: config)
    }

    func fetch(urlString: String, options: AnyJSON?, manifest: AddonManifest) async throws -> AnyJSON {
        guard let url = URL(string: urlString),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
            throw AddonRuntimeError.executionFailed(addon: manifest.name, message: "Only http:// and https:// URLs are supported.")
        }
        guard manifest.allowsNetwork(url: url) else {
            let host = url.host() ?? urlString
            throw AddonRuntimeError.permissionDenied(addon: manifest.name, permission: "net:\(host)")
        }

        var request = URLRequest(url: url)
        request.httpMethod = options?["method"]?.string?.uppercased() ?? "GET"
        if let timeoutMs = options?["timeoutMs"]?.number, timeoutMs > 0 {
            request.timeoutInterval = min(max(timeoutMs / 1000.0, 0.5), 30.0)
        }
        if let headers = options?["headers"]?.object {
            for (k, v) in headers {
                if let str = v.string {
                    request.setValue(str, forHTTPHeaderField: k)
                }
            }
        }
        if let body = options?["body"] {
            switch body {
            case .string(let str):
                request.httpBody = Data(str.utf8)
            case .null:
                break
            default:
                request.httpBody = Data(body.jsonString().utf8)
                if request.value(forHTTPHeaderField: "Content-Type") == nil {
                    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                }
            }
        }

        // Every redirect hop must also be http(s) and allowed by the add-on's net: permissions.
        let (data, response) = try await session.data(for: request, delegate: AddonRedirectGuard(manifest: manifest))
        guard data.count <= Self.maxResponseBytes else {
            throw AddonRuntimeError.executionFailed(addon: manifest.name, message: "Response exceeded 8 MB limit.")
        }

        let http = response as? HTTPURLResponse
        let status = http?.statusCode ?? 0
        let statusText = HTTPURLResponse.localizedString(forStatusCode: status)
        var respHeaders: [String: AnyJSON] = [:]
        if let allHeaders = http?.allHeaderFields {
            for (k, v) in allHeaders {
                respHeaders[String(describing: k).lowercased()] = .string(String(describing: v))
            }
        }
        let bodyText = String(data: data, encoding: .utf8) ?? data.base64EncodedString()
        let parsedJSON = AnyJSON.parseJSONString(bodyText)

        return .object([
            "ok": AnyJSON((200...299).contains(status)),
            "status": AnyJSON(status),
            "statusText": .string(statusText),
            "headers": .object(respHeaders),
            "text": .string(bodyText),
            "json": parsedJSON ?? .null,
        ])
    }
}

/// Kernel crypto, owner verification (Touch ID / macOS login password), and legacy ciphertext migration
/// exposed ONLY to add-ons with `"secrets"` permission. Plaintext secrets stay inside Swift; add-ons
/// store and sync opaque AES-256-GCM ciphertext blobs sealed with the profile's Keychain key.
final class KernelSecretsVault: @unchecked Sendable {
    private let lock = NSLock()
    private var profileID: String
    private var browserDatabaseURL: URL

    init(profileID: String, browserDatabaseURL: URL) {
        self.profileID = profileID
        self.browserDatabaseURL = browserDatabaseURL
    }

    func updateProfile(profileID: String, browserDatabaseURL: URL) {
        lock.lock()
        self.profileID = profileID
        self.browserDatabaseURL = browserDatabaseURL
        lock.unlock()
    }

    func currentProfileID() -> String {
        lock.lock()
        defer { lock.unlock() }
        return profileID
    }

    func sealString(_ plaintext: String) throws -> String {
        let sealed = try BrowserSecretBox.seal(plaintext, profileID: currentProfileID())
        return sealed.base64EncodedString()
    }

    func openString(_ sealedBase64: String) throws -> String {
        guard let data = Data(base64Encoded: sealedBase64) else {
            throw BrowserSecretBox.Failure.unreadable
        }
        return try BrowserSecretBox.openString(data, profileID: currentProfileID())
    }

    func randomBytesBase64URL(count: Int) throws -> String {
        let clamped = max(1, min(count, 256))
        var bytes = Data(count: clamped)
        let status = bytes.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, clamped, $0.baseAddress!) }
        guard status == errSecSuccess else {
            throw BrowserSecretBox.Failure.keyUnavailable(status)
        }
        return bytes.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    func verifyUser(reason: String) async -> Bool {
        let context = LAContext()
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: nil) else { return false }
        return (try? await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)) == true
    }

    /// Exports already-sealed login rows from legacy `browser.sqlite` `login_credentials` without decrypting them.
    func exportLegacySealedLogins() -> [AnyJSON] {
        lock.lock()
        let dbURL = browserDatabaseURL
        lock.unlock()
        guard FileManager.default.fileExists(atPath: dbURL.path),
              let db = try? BrowserDatabase.open(at: dbURL) else {
            return []
        }
        defer { db.close() }
        guard let credentials = try? db.loadLoginCredentials() else { return [] }
        return credentials.compactMap { item in
            guard let sealed = try? db.passwordSecret(credentialID: item.id) else { return nil }
            return .object([
                "id": .string(item.id.uuidString),
                "origin": .string(item.normalizedOrigin),
                "scheme": .string(item.scheme),
                "host": .string(item.host),
                "port": item.port.map { .number(Double($0)) } ?? .null,
                "username": .string(item.username),
                "usernameFieldName": item.usernameFieldName.map(AnyJSON.string) ?? .null,
                "passwordFieldName": item.passwordFieldName.map(AnyJSON.string) ?? .null,
                "sealedPassword": .string(sealed.base64EncodedString()),
                "createdAt": .number(item.createdAt.timeIntervalSince1970),
                "updatedAt": .number(item.updatedAt.timeIntervalSince1970),
                "lastUsedAt": item.lastUsedAt.map { .number($0.timeIntervalSince1970) } ?? .null,
            ])
        }
    }

    func exportLegacyNeverSaveOrigins() -> [String] {
        lock.lock()
        let dbURL = browserDatabaseURL
        lock.unlock()
        guard FileManager.default.fileExists(atPath: dbURL.path),
              let db = try? BrowserDatabase.open(at: dbURL) else {
            return []
        }
        defer { db.close() }
        return (try? db.loadNeverSaveOrigins()) ?? []
    }

    /// Exports already-sealed passkeys from legacy `browser.sqlite` `passkeys` without decrypting private keys.
    func exportLegacySealedPasskeys() -> [AnyJSON] {
        lock.lock()
        let dbURL = browserDatabaseURL
        lock.unlock()
        guard FileManager.default.fileExists(atPath: dbURL.path),
              let db = try? BrowserDatabase.open(at: dbURL) else {
            return []
        }
        defer { db.close() }
        guard let passkeys = try? db.loadPasskeys() else { return [] }
        return passkeys.compactMap { pk in
            guard let sealed = try? db.passkeyPrivateKey(id: pk.id) else { return nil }
            return .object([
                "id": .string(pk.id),
                "rpId": .string(pk.rpID),
                "userHandleBase64": .string(pk.userHandle.base64EncodedString()),
                "userName": .string(pk.userName),
                "displayName": .string(pk.displayName),
                "sealedPrivateKey": .string(sealed.base64EncodedString()),
                "signCount": .number(Double(pk.signCount)),
                "createdAt": .number(pk.createdAt.timeIntervalSince1970),
                "lastUsedAt": pk.lastUsedAt.map { .number($0.timeIntervalSince1970) } ?? .null,
            ])
        }
    }
}
