import Foundation
import SQLite3

final class BrowserDatabase {
    static let defaultSessionID = "default"

    let url: URL
    private var db: OpaquePointer?
    private var sdkReadDB: OpaquePointer?
    private var sdkWriteDB: OpaquePointer?

    static func openDefault() throws -> BrowserDatabase {
        let fileManager = FileManager.default
        guard let supportDirectory = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
            throw BrowserDatabaseError.invalidApplicationSupportDirectory
        }

        let bundleID = Bundle.main.bundleIdentifier ?? "com.ryankuah.browser"
        let databaseDirectory = supportDirectory.appendingPathComponent(bundleID, isDirectory: true)
        return try open(at: databaseDirectory.appendingPathComponent("browser.sqlite"))
    }

    static func open(at url: URL) throws -> BrowserDatabase {
        let directory = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return try BrowserDatabase(url: url)
    }

    init(url: URL) throws {
        self.url = url
        db = try Self.open(url, flags: SQLite.openReadWrite | SQLite.openCreate | SQLite.openFullMutex,
                           failure: "Unable to open SQLite database.")
        try configure()
        try migrateIfNeeded()
    }

    /// Opens a connection to the database at `url`, throwing `failure` when SQLite gives no reason.
    private static func open(_ url: URL, flags: Int32, failure: String) throws -> OpaquePointer {
        var connection: OpaquePointer?
        let result = url.path.withCString { sqlite3_open_v2($0, &connection, flags, nil) }
        guard result == SQLite.ok, let connection else {
            let message = connection.map { SQLite.message(for: $0) } ?? failure
            if let connection { _ = sqlite3_close_v2(connection) }
            throw BrowserDatabaseError.openFailed(message)
        }
        return connection
    }

    func close() {
        if let sdkReadDB {
            _ = sqlite3_close_v2(sdkReadDB)
            self.sdkReadDB = nil
        }
        if let sdkWriteDB {
            _ = sqlite3_close_v2(sdkWriteDB)
            self.sdkWriteDB = nil
        }
        if let db {
            _ = sqlite3_close_v2(db)
            self.db = nil
        }
    }

    deinit {
        close()
    }

    func loadSession(sessionID: String = BrowserDatabase.defaultSessionID) throws -> StoredBrowserSession? {
        let focusedPageID = try loadSelectedPageID(sessionID: sessionID)
        let tabs = try loadPages(sessionID: sessionID)

        guard focusedPageID != nil || !tabs.isEmpty else {
            return nil
        }

        return StoredBrowserSession(focusedPageID: focusedPageID, pages: tabs)
    }

    func saveSession(sessionID: String = BrowserDatabase.defaultSessionID, tabs: [BrowserPageSnapshot], focusedPageID: UUID?,
                     presentation: AnyJSON, replacing previous: String? = nil) throws {
        try transaction {
            if let previous, previous != sessionID { try removeSessionRows(previous) }
            let now = Date().timeIntervalSince1970

            try withStatement(
                """
                INSERT INTO sessions (id, selected_tab_id, updated_at, presentation)
                VALUES (?, ?, ?, ?)
                ON CONFLICT(id) DO UPDATE SET
                    selected_tab_id = excluded.selected_tab_id,
                    presentation = excluded.presentation,
                    updated_at = excluded.updated_at
                """
            ) { statement in
                try statement.bind(sessionID, at: 1)
                try statement.bind(focusedPageID?.uuidString, at: 2)
                try statement.bind(now, at: 3)
                try statement.bind(presentation.jsonString(), at: 4)
                try statement.stepDone()
            }

            try withStatement("DELETE FROM tabs WHERE session_id = ?") { statement in
                try statement.bind(sessionID, at: 1)
                try statement.stepDone()
            }

            if !tabs.isEmpty {
                try withStatement(
                    """
                    INSERT INTO tabs (id, session_id, position, title, url, created_at, updated_at)
                    VALUES (?, ?, ?, ?, ?, ?, ?)
                    """
                ) { statement in
                    for tab in tabs {
                        try statement.reset()
                        try statement.bind(tab.id.uuidString, at: 1)
                        try statement.bind(sessionID, at: 2)
                        try statement.bind(Int64(tab.position), at: 3)
                        try statement.bind(tab.title, at: 4)
                        try statement.bind(tab.url?.absoluteString, at: 5)
                        try statement.bind(now, at: 6)
                        try statement.bind(now, at: 7)
                        try statement.stepDone()
                    }
                }
            }
        }
    }

    func recordHistoryVisit(url: URL, title: String, pageID: UUID?, journeyID: UUID?, parentVisitID: Int64?) throws -> Int64 {
        var historyVisitID: Int64 = 0

        try transaction {
            let visitedAt = Date().timeIntervalSince1970
            let origin = BrowserNavigation.originKey(for: url)
            let resolvedParentVisitID = try resolvedHistoryParentVisitID(
                parentVisitID,
                pageID: pageID,
                journeyID: journeyID
            )
            try withStatement(
                """
                INSERT INTO history_visits (url, title, tab_id, visited_at, origin, history_journey_id, history_parent_visit_id)
                VALUES (?, ?, ?, ?, ?, ?, ?)
                """
            ) { statement in
                try statement.bind(url.absoluteString, at: 1)
                try statement.bind(title, at: 2)
                try statement.bind(pageID?.uuidString, at: 3)
                try statement.bind(visitedAt, at: 4)
                try statement.bind(origin, at: 5)
                try statement.bind(journeyID?.uuidString, at: 6)
                try statement.bind(resolvedParentVisitID, at: 7)
                try statement.stepDone()
            }

            historyVisitID = sqlite3_last_insert_rowid(db)
        }

        return historyVisitID
    }

    private func resolvedHistoryParentVisitID(_ parentVisitID: Int64?, pageID: UUID?, journeyID: UUID?) throws -> Int64? {
        guard let journeyID else {
            return nil
        }

        if let parentVisitID,
           try isHistoryParentVisitID(parentVisitID, in: journeyID) {
            return parentVisitID
        }

        guard let pageID else {
            return nil
        }

        return try latestHistoryVisitID(pageID: pageID, journeyID: journeyID)
    }

    private func isHistoryParentVisitID(_ parentVisitID: Int64, in journeyID: UUID) throws -> Bool {
        try withStatement(
            """
            SELECT 1
            FROM history_visits
            WHERE id = ?
              AND history_journey_id = ?
            LIMIT 1
            """
        ) { statement in
            try statement.bind(parentVisitID, at: 1)
            try statement.bind(journeyID.uuidString, at: 2)
            return try statement.step() == SQLite.row
        }
    }

    private func latestHistoryVisitID(pageID: UUID, journeyID: UUID) throws -> Int64? {
        return try withStatement(
            """
            SELECT id
            FROM history_visits
            WHERE tab_id = ?
              AND history_journey_id = ?
            ORDER BY visited_at DESC, id DESC
            LIMIT 1
            """
        ) { statement in
            try statement.bind(pageID.uuidString, at: 1)
            try statement.bind(journeyID.uuidString, at: 2)
            return try statement.step() == SQLite.row ? statement.int64(at: 0) : nil
        }
    }


    func loadRecentHistorySnapshot(limit: Int) throws -> StoredHistorySnapshot {
        var origins = Set<String>()

        let visits: [StoredHistoryVisit] = try withStatement(
            """
            SELECT id, title, url, visited_at, origin
            FROM history_visits
            ORDER BY visited_at DESC, id DESC
            LIMIT ?
            """
        ) { statement in
            try statement.bind(Int64(limit), at: 1)
            var result: [StoredHistoryVisit] = []
            while try statement.step() == SQLite.row {
                guard let rawURL = statement.text(at: 2),
                      let url = URL(string: rawURL) else {
                    continue
                }
                if let origin = statement.text(at: 4), !origin.isEmpty {
                    origins.insert(origin)
                }
                result.append(
                    StoredHistoryVisit(
                        id: statement.int64(at: 0),
                        title: statement.text(at: 1) ?? url.host() ?? rawURL,
                        url: url,
                        visitedAt: Date(timeIntervalSince1970: statement.double(at: 3)),
                        faviconData: nil
                    )
                )
            }
            return result
        }

        let scanWindow = max(limit * 4, 2000)
        let nodeCap = max(limit * 4, 2000)
        let treeNodes: [StoredHistoryTreeNode] = try withStatement(
            """
            WITH recent_window AS (
                SELECT history_journey_id, visited_at
                FROM history_visits
                WHERE history_journey_id IS NOT NULL
                ORDER BY visited_at DESC, id DESC
                LIMIT ?
            ),
            recent_journeys AS (
                SELECT history_journey_id, MAX(visited_at) AS latest_visit
                FROM recent_window
                GROUP BY history_journey_id
                ORDER BY latest_visit DESC
                LIMIT ?
            )
            SELECT history_visits.id,
                   history_visits.history_journey_id,
                   history_visits.history_parent_visit_id,
                   history_visits.title,
                   history_visits.url,
                   history_visits.visited_at,
                   history_visits.origin
            FROM history_visits
            INNER JOIN recent_journeys
                ON recent_journeys.history_journey_id = history_visits.history_journey_id
            WHERE history_visits.history_journey_id IS NOT NULL
            ORDER BY recent_journeys.latest_visit DESC, history_visits.visited_at ASC
            LIMIT ?
            """
        ) { statement in
            try statement.bind(Int64(scanWindow), at: 1)
            try statement.bind(Int64(limit), at: 2)
            try statement.bind(Int64(nodeCap), at: 3)

            var nodes: [StoredHistoryTreeNode] = []
            while try statement.step() == SQLite.row {
                guard let rawJourneyID = statement.text(at: 1),
                      let journeyID = UUID(uuidString: rawJourneyID),
                      let rawURL = statement.text(at: 4),
                      let url = URL(string: rawURL) else {
                    continue
                }
                if let origin = statement.text(at: 6), !origin.isEmpty {
                    origins.insert(origin)
                }
                nodes.append(
                    StoredHistoryTreeNode(
                        id: statement.int64(at: 0),
                        journeyID: journeyID,
                        parentID: statement.optionalInt64(at: 2),
                        title: statement.text(at: 3) ?? url.host() ?? rawURL,
                        url: url,
                        visitedAt: Date(timeIntervalSince1970: statement.double(at: 5)),
                        faviconData: nil
                    )
                )
            }
            return nodes
        }

        let faviconsByOrigin = try loadFavicons(forOrigins: origins)
        return StoredHistorySnapshot(visits: visits, treeNodes: treeNodes, faviconsByOrigin: faviconsByOrigin)
    }

    func loadFavicons(forOrigins origins: Set<String>) throws -> [String: Data] {
        guard !origins.isEmpty else { return [:] }
        var result: [String: Data] = [:]
        result.reserveCapacity(origins.count)
        let originList = Array(origins)
        let chunkSize = 200
        var start = 0
        while start < originList.count {
            let end = min(start + chunkSize, originList.count)
            let chunk = originList[start..<end]
            let placeholders = Array(repeating: "?", count: chunk.count).joined(separator: ", ")
            try withStatement("SELECT origin, image_data FROM favicons WHERE origin IN (\(placeholders))") { statement in
                for (offset, origin) in chunk.enumerated() {
                    try statement.bind(origin, at: Int32(offset + 1))
                }
                while try statement.step() == SQLite.row {
                    if let origin = statement.text(at: 0), let data = statement.data(at: 1) {
                        result[origin] = data
                    }
                }
            }
            start = end
        }
        return result
    }

    func saveFavicon(origin: String, pageURL: URL, imageData: Data) throws {
        try withStatement(
            """
            INSERT INTO favicons (origin, page_url, image_data, updated_at)
            VALUES (?, ?, ?, ?)
            ON CONFLICT(origin) DO UPDATE SET
                page_url = excluded.page_url,
                image_data = excluded.image_data,
                updated_at = excluded.updated_at
            """
        ) { statement in
            try statement.bind(origin, at: 1)
            try statement.bind(pageURL.absoluteString, at: 2)
            try statement.bind(imageData, at: 3)
            try statement.bind(Date().timeIntervalSince1970, at: 4)
            try statement.stepDone()
        }
    }

    private static func autocompleteHostParts(for url: URL) -> (host: String, registrableDomain: String, subdomain: String?)? {
        guard let rawHost = url.host()?.lowercased() else {
            return nil
        }

        let host = rawHost.removingWWWPrefix
        let parts = host.split(separator: ".").map(String.init)
        guard parts.count >= 2 else {
            return host == "localhost" ? (host, host, nil) : nil
        }

        let registrableDomain = parts.suffix(2).joined(separator: ".")
        let subdomainParts = parts.dropLast(2)
        let subdomain = subdomainParts.isEmpty ? nil : subdomainParts.joined(separator: ".")
        return (host, registrableDomain, subdomain)
    }

    private static func siteURLString(for url: URL, host: String) -> String {
        let scheme = url.scheme?.lowercased() ?? "https"
        return "\(scheme)://\(host)"
    }

    func loadBookmarks() throws -> [StoredBrowserBookmark] {
        try withStatement(
            """
            SELECT id, position, title, url
            FROM bookmarks
            ORDER BY position ASC
            """
        ) { statement in
            var bookmarks: [StoredBrowserBookmark] = []
            while try statement.step() == SQLite.row {
                guard let rawID = statement.text(at: 0),
                      let id = UUID(uuidString: rawID),
                      let rawURL = statement.text(at: 3),
                      let url = URL(string: rawURL) else {
                    continue
                }

                bookmarks.append(
                    StoredBrowserBookmark(
                        id: id,
                        position: Int(statement.int64(at: 1)),
                        title: statement.text(at: 2) ?? url.host() ?? rawURL,
                        url: url
                    )
                )
            }

            return bookmarks
        }
    }

    func saveBookmark(_ bookmark: StoredBrowserBookmark) throws {
        try withStatement(
            """
            INSERT INTO bookmarks (id, position, title, url, created_at, updated_at)
            VALUES (?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET
                position = excluded.position,
                title = excluded.title,
                url = excluded.url,
                updated_at = excluded.updated_at
            """
        ) { statement in
            let now = Date().timeIntervalSince1970
            try statement.bind(bookmark.id.uuidString, at: 1)
            try statement.bind(Int64(bookmark.position), at: 2)
            try statement.bind(bookmark.title, at: 3)
            try statement.bind(bookmark.url.absoluteString, at: 4)
            try statement.bind(now, at: 5)
            try statement.bind(now, at: 6)
            try statement.stepDone()
        }
    }

    func deleteBookmark(id: UUID) throws {
        try withStatement("DELETE FROM bookmarks WHERE id = ?") { statement in
            try statement.bind(id.uuidString, at: 1)
            try statement.stepDone()
        }
    }

    func loadSettings() throws -> [String: String] {
        try withStatement("SELECT key, value FROM settings") { statement in
            var settings: [String: String] = [:]
            while try statement.step() == SQLite.row {
                guard let key = statement.text(at: 0),
                      let value = statement.text(at: 1) else {
                    continue
                }

                settings[key] = value
            }

            return settings
        }
    }

    func saveSetting(key: String, value: String) throws {
        try withStatement(
            """
            INSERT INTO settings (key, value, updated_at)
            VALUES (?, ?, ?)
            ON CONFLICT(key) DO UPDATE SET
                value = excluded.value,
                updated_at = excluded.updated_at
            """
        ) { statement in
            try statement.bind(key, at: 1)
            try statement.bind(value, at: 2)
            try statement.bind(Date().timeIntervalSince1970, at: 3)
            try statement.stepDone()
        }
    }

    func listTables() throws -> [StoredDatabaseTable] {
        let names = try withStatement(
            """
            SELECT name
            FROM sqlite_master
            WHERE type = 'table'
              AND name NOT LIKE 'sqlite_%'
              AND name NOT IN ('login_credentials', 'passkeys', 'password_never_save', 'credential_import')
            ORDER BY name ASC
            """
        ) { statement in
            var result: [String] = []
            while try statement.step() == SQLite.row {
                if let name = statement.text(at: 0) {
                    result.append(name)
                }
            }
            return result
        }

        var tables: [StoredDatabaseTable] = []
        for name in names {
            let escaped = name.replacingOccurrences(of: "\"", with: "\"\"")
            let cols = try withStatement("PRAGMA table_info(\"\(escaped)\")") { statement in
                var list: [String] = []
                while try statement.step() == SQLite.row {
                    if let colName = statement.text(at: 1) {
                        list.append(colName)
                    }
                }
                return list
            }
            let rowCount = try withStatement("SELECT COUNT(*) FROM \"\(escaped)\"") { statement in
                guard try statement.step() == SQLite.row else { return 0 }
                return Int(statement.int64(at: 0))
            }
            tables.append(StoredDatabaseTable(name: name, columns: cols, rowCount: rowCount))
        }
        return tables
    }

    static let sdkProtectedCoreTables: Set<String> = [
        "credential_import", "bookmarks",
        "sessions",
        "tabs",
        "history_visits",
        "site_visit_frequencies",
        "site_visit_tokens",
        "favicons",
        "downloads",
        "media_permissions",
        "login_credentials",
        "passkeys",
        "password_never_save",
        "user_scripts",
        "addon_kv",
        "settings",
    ]

    /// Tables holding secrets or isolated per-addon storage, hidden from raw SDK SQL queries.
    static let sdkHiddenTables: Set<String> = ["login_credentials", "passkeys", "password_never_save", "credential_import", "addon_kv", "sessions"]

    private func sdkReadConnection() throws -> OpaquePointer {
        if let sdkReadDB {
            return sdkReadDB
        }
        let connection = try Self.open(url, flags: SQLite.openReadOnly | SQLite.openFullMutex,
                                       failure: "Unable to open read-only SDK database connection.")
        sqlite3_busy_timeout(connection, 5_000)
        sqlite3_set_authorizer(connection, { _, actionCode, arg1, arg2, dbName, _ in
            if let dbName {
                let db = String(cString: dbName).lowercased()
                if db != "main" && db != "temp" {
                    return SQLITE_DENY
                }
            }
            switch actionCode {
            case SQLITE_SELECT, SQLITE_FUNCTION, SQLITE_RECURSIVE:
                return SQLITE_OK
            case SQLITE_READ:
                if let arg1 {
                    let table = String(cString: arg1).lowercased()
                    if BrowserDatabase.sdkHiddenTables.contains(table) {
                        return SQLITE_DENY
                    }
                }
                return SQLITE_OK
            default:
                return SQLITE_DENY
            }
        }, nil)
        sdkReadDB = connection
        return connection
    }

    private func sdkWriteConnection() throws -> OpaquePointer {
        if let sdkWriteDB {
            return sdkWriteDB
        }
        let connection = try Self.open(url, flags: SQLite.openReadWrite | SQLite.openFullMutex,
                                       failure: "Unable to open SDK database connection.")
        sqlite3_busy_timeout(connection, 5_000)
        sqlite3_set_authorizer(connection, { _, actionCode, arg1, arg2, dbName, _ in
            if let dbName {
                let db = String(cString: dbName).lowercased()
                if db != "main" && db != "temp" {
                    return SQLITE_DENY
                }
            }
            let targetPagele = arg1.map { String(cString: $0).lowercased() }
            switch actionCode {
            case SQLITE_ATTACH, SQLITE_DETACH, SQLITE_PRAGMA,
                 SQLITE_CREATE_VTABLE, SQLITE_DROP_VTABLE, SQLITE_REINDEX, SQLITE_ANALYZE:
                return SQLITE_DENY
            case SQLITE_READ:
                if let targetPagele, BrowserDatabase.sdkHiddenTables.contains(targetPagele) {
                    return SQLITE_DENY
                }
                return SQLITE_OK
            case SQLITE_INSERT, SQLITE_UPDATE, SQLITE_DELETE,
                 SQLITE_DROP_TABLE, SQLITE_ALTER_TABLE, SQLITE_CREATE_TABLE,
                 SQLITE_CREATE_TRIGGER, SQLITE_DROP_TRIGGER, SQLITE_CREATE_INDEX, SQLITE_DROP_INDEX:
                if [targetPagele, arg2.map { String(cString: $0).lowercased() }].compactMap({ $0 }).contains(where: BrowserDatabase.sdkProtectedCoreTables.contains) {
                    return SQLITE_DENY
                }
                return SQLITE_OK
            case SQLITE_SELECT, SQLITE_FUNCTION, SQLITE_RECURSIVE, SQLITE_TRANSACTION, SQLITE_SAVEPOINT,
                 SQLITE_CREATE_TEMP_TABLE, SQLITE_DROP_TEMP_TABLE, SQLITE_CREATE_TEMP_INDEX, SQLITE_DROP_TEMP_INDEX,
                 SQLITE_CREATE_VIEW, SQLITE_DROP_VIEW, SQLITE_CREATE_TEMP_VIEW, SQLITE_DROP_TEMP_VIEW:
                return SQLITE_OK
            default:
                return SQLITE_DENY
            }
        }, nil)
        sdkWriteDB = connection
        return connection
    }

    func runQuery(sql: String, params: [AnyJSON] = [], limit: Int = 500) throws -> StoredDatabaseQueryResult {
        let trimmed = sql.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw BrowserDatabaseError.sqliteFailure("SQL query cannot be empty.")
        }

        let readDB = try sdkReadConnection()
        let maxRows = max(1, min(limit, 2000))
        let statement = try SQLiteStatement(db: readDB, sql: trimmed)
        guard statement.isReadOnly else {
            throw BrowserDatabaseError.sqliteFailure("Only read-only SELECT queries are permitted in queryDatabase.")
        }

        for (offset, param) in params.enumerated() {
            try statement.bind(json: param, at: Int32(offset + 1))
        }

        let count = statement.columnCount
        var columnNames: [String] = []
        var seenCounts: [String: Int] = [:]
        for idx in 0..<count {
            let raw = statement.columnName(at: idx)
            let seen = seenCounts[raw, default: 0] + 1
            seenCounts[raw] = seen
            columnNames.append(seen == 1 ? raw : "\(raw)_\(seen)")
        }

        var rows: [[String: AnyJSON]] = []
        var truncated = false
        while try statement.step() == SQLite.row {
            if rows.count >= maxRows {
                truncated = true
                break
            }
            var row: [String: AnyJSON] = [:]
            row.reserveCapacity(Int(count))
            for idx in 0..<count {
                row[columnNames[Int(idx)]] = statement.columnJSONValue(at: idx)
            }
            rows.append(row)
        }

        return StoredDatabaseQueryResult(
            sql: trimmed,
            columns: columnNames,
            rows: rows,
            rowCount: rows.count,
            truncated: truncated,
            error: nil
        )
    }

    func runExecute(sql: String, params: [AnyJSON] = []) throws -> Int {
        let trimmed = sql.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw BrowserDatabaseError.sqliteFailure("SQL statement cannot be empty.")
        }

        let writeDB = try sdkWriteConnection()
        let statement = try SQLiteStatement(db: writeDB, sql: trimmed)
        for (offset, param) in params.enumerated() {
            try statement.bind(json: param, at: Int32(offset + 1))
        }
        while try statement.step() == SQLite.row {}
        return Int(sqlite3_changes(writeDB))
    }

    func loadLoginCredentials(forOrigin origin: String) throws -> [StoredLoginCredential] {
        try withStatement(
            """
            SELECT id, origin, scheme, host, port, username, username_field_name, password_field_name, created_at, updated_at, last_used_at
            FROM login_credentials
            WHERE origin = ?
            ORDER BY COALESCE(last_used_at, updated_at) DESC, LOWER(username) ASC
            """
        ) { statement in
            try statement.bind(origin, at: 1)
            return try Self.readLoginCredentials(from: statement)
        }
    }

    func loadLoginCredentials() throws -> [StoredLoginCredential] {
        try withStatement(
            """
            SELECT id, origin, scheme, host, port, username, username_field_name, password_field_name, created_at, updated_at, last_used_at
            FROM login_credentials
            ORDER BY LOWER(host) ASC, LOWER(username) ASC, updated_at DESC
            """
        ) { statement in
            try Self.readLoginCredentials(from: statement)
        }
    }

    private static func readLoginCredentials(from statement: SQLiteStatement) throws -> [StoredLoginCredential] {
        var credentials: [StoredLoginCredential] = []
        while try statement.step() == SQLite.row {
            guard let idString = statement.text(at: 0),
                  let id = UUID(uuidString: idString),
                  let origin = statement.text(at: 1),
                  let scheme = statement.text(at: 2),
                  let host = statement.text(at: 3),
                  let username = statement.text(at: 5) else {
                continue
            }
            let port = statement.optionalInt64(at: 4).map(Int.init)
            let usernameFieldName = statement.text(at: 6)
            let passwordFieldName = statement.text(at: 7)
            let createdAt = Date(timeIntervalSince1970: statement.double(at: 8))
            let updatedAt = Date(timeIntervalSince1970: statement.double(at: 9))
            let lastUsedAt = statement.optionalDouble(at: 10).map(Date.init(timeIntervalSince1970:))
            credentials.append(StoredLoginCredential(
                id: id,
                origin: origin,
                scheme: scheme,
                host: host,
                port: port,
                username: username,
                usernameFieldName: usernameFieldName,
                passwordFieldName: passwordFieldName,
                createdAt: createdAt,
                updatedAt: updatedAt,
                lastUsedAt: lastUsedAt
            ))
        }
        return credentials
    }

    func saveLoginCredentialsBatch(_ entries: [(credential: StoredLoginCredential, sealed: Data)]) throws -> Int {
        guard !entries.isEmpty else { return 0 }
        var saved = 0
        try transaction {
            for entry in entries {
                try upsertLogin(entry.credential, sealed: entry.sealed)
                saved += 1
            }
        }
        return saved
    }

    func savePasswordSecretsBatch(_ secrets: [(id: UUID, sealed: Data)]) throws {
        guard !secrets.isEmpty else { return }
        try transaction {
            try withStatement("UPDATE login_credentials SET password_secret = ? WHERE id = ?") { statement in
                for item in secrets {
                    try statement.reset()
                    try statement.bind(item.sealed, at: 1)
                    try statement.bind(item.id.uuidString, at: 2)
                    try statement.stepDone()
                }
            }
        }
    }

    func deleteBookmarkAndReindex(id: UUID, remainingBookmarks: [StoredBrowserBookmark]) throws {
        try transaction {
            try deleteBookmark(id: id)
            for bookmark in remainingBookmarks {
                try saveBookmark(bookmark)
            }
        }
    }

    func saveDownloadsBatch(_ downloads: [BrowserDownload]) throws {
        guard !downloads.isEmpty else { return }
        try transaction {
            for download in downloads {
                try saveDownload(download)
            }
        }
    }

    /// Keep the original ID when a profile already has a login for this site and username.
    private func upsertLogin(_ credential: StoredLoginCredential, sealed: Data) throws {
        try withStatement(
            """
            INSERT INTO login_credentials (
                id, origin, scheme, host, port, username,
                username_field_name, password_field_name,
                created_at, updated_at, last_used_at, password_secret
            )
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(origin, username) DO UPDATE SET
                password_secret = excluded.password_secret,
                scheme = excluded.scheme,
                host = excluded.host,
                port = excluded.port,
                username_field_name = COALESCE(excluded.username_field_name, login_credentials.username_field_name),
                password_field_name = COALESCE(excluded.password_field_name, login_credentials.password_field_name),
                updated_at = excluded.updated_at,
                last_used_at = COALESCE(excluded.last_used_at, login_credentials.last_used_at)
            """
        ) { statement in
            try statement.bind(credential.id.uuidString, at: 1)
            try statement.bind(credential.origin, at: 2)
            try statement.bind(credential.scheme, at: 3)
            try statement.bind(credential.host, at: 4)
            try statement.bind(credential.port.map(Int64.init), at: 5)
            try statement.bind(credential.username, at: 6)
            try statement.bind(credential.usernameFieldName, at: 7)
            try statement.bind(credential.passwordFieldName, at: 8)
            try statement.bind(credential.createdAt.timeIntervalSince1970, at: 9)
            try statement.bind(credential.updatedAt.timeIntervalSince1970, at: 10)
            try statement.bind(credential.lastUsedAt?.timeIntervalSince1970, at: 11)
            try statement.bind(sealed, at: 12)
            try statement.stepDone()
            guard sqlite3_changes(db) == 1 else { throw BrowserDatabaseError.sqliteFailure("The login was not saved.") }
        }
    }

    func saveLoginCredential(_ credential: StoredLoginCredential, sealed: Data, replacing staleIDs: Set<UUID> = []) throws {
        try transaction {
            for id in staleIDs { try deleteLoginCredential(id: id) }
            try upsertLogin(credential, sealed: sealed)
        }
    }

    func migrateLegacyLogin(_ credential: StoredLoginCredential, sealed: Data, sourceKey: String) throws {
        try transaction {
            try upsertLogin(credential, sealed: sealed)
            try deleteAddonKV(namespace: "passwords", key: sourceKey)
        }
    }

    func markLoginCredentialUsed(id: UUID, at date: Date = Date()) throws {
        try withStatement(
            """
            UPDATE login_credentials
            SET last_used_at = ?
            WHERE id = ?
            """
        ) { statement in
            try statement.bind(date.timeIntervalSince1970, at: 1)
            try statement.bind(id.uuidString, at: 2)
            try statement.stepDone()
        }
    }

    func deleteLoginCredential(id: UUID) throws {
        try withStatement("DELETE FROM login_credentials WHERE id = ?") { statement in
            try statement.bind(id.uuidString, at: 1)
            try statement.stepDone()
        }
    }

    // MARK: Sealed secrets

    func passwordSecret(credentialID: UUID) throws -> Data? {
        try withStatement("SELECT password_secret FROM login_credentials WHERE id = ?") { statement in
            try statement.bind(credentialID.uuidString, at: 1)
            guard try statement.step() == SQLite.row else { return nil }
            return statement.data(at: 0)
        }
    }

    /// Logins saved before passwords moved into the database, whose password is still in the Keychain.
    func credentialIDsWithoutSecret() throws -> Set<UUID> {
        try withStatement("SELECT id FROM login_credentials WHERE password_secret IS NULL") { statement in
            var ids: Set<UUID> = []
            while try statement.step() == SQLite.row {
                if let id = statement.text(at: 0).flatMap(UUID.init(uuidString:)) { ids.insert(id) }
            }
            return ids
        }
    }

    func loadNeverSaveOrigins() throws -> [String] {
        try withStatement("SELECT origin FROM password_never_save ORDER BY origin ASC") { statement in
            var origins: [String] = []
            while try statement.step() == SQLite.row {
                if let origin = statement.text(at: 0) { origins.append(origin) }
            }
            return origins
        }
    }

    func setNeverSave(origin: String, _ isNeverSaved: Bool) throws {
        let sql = isNeverSaved
            ? "INSERT OR IGNORE INTO password_never_save (origin, created_at) VALUES (?, ?)"
            : "DELETE FROM password_never_save WHERE origin = ?"
        try withStatement(sql) { statement in
            try statement.bind(origin, at: 1)
            if isNeverSaved { try statement.bind(Date().timeIntervalSince1970, at: 2) }
            try statement.stepDone()
        }
    }

    // MARK: Passkeys

    func loadPasskeys() throws -> [StoredPasskey] {
        try withStatement(
            """
            SELECT id, rp_id, user_handle, user_name, display_name, sign_count, created_at, last_used_at
            FROM passkeys
            ORDER BY LOWER(rp_id) ASC, LOWER(user_name) ASC
            """
        ) { statement in
            var passkeys: [StoredPasskey] = []
            while try statement.step() == SQLite.row {
                guard let id = statement.text(at: 0), let rpID = statement.text(at: 1) else { continue }
                passkeys.append(StoredPasskey(
                    id: id,
                    rpID: rpID,
                    userHandle: statement.data(at: 2) ?? Data(),
                    userName: statement.text(at: 3) ?? "",
                    displayName: statement.text(at: 4) ?? "",
                    signCount: UInt32(clamping: statement.int64(at: 5)),
                    createdAt: Date(timeIntervalSince1970: statement.double(at: 6)),
                    lastUsedAt: statement.optionalDouble(at: 7).map(Date.init(timeIntervalSince1970:))
                ))
            }
            return passkeys
        }
    }

    /// Saves a passkey, replacing any this site made before for the same account, as WebAuthn asks.
    func savePasskey(_ passkey: StoredPasskey, sealedPrivateKey: Data) throws {
        try transaction { try upsertPasskey(passkey, sealedPrivateKey: sealedPrivateKey) }
    }

    private func upsertPasskey(_ passkey: StoredPasskey, sealedPrivateKey: Data) throws {
        try withStatement("DELETE FROM passkeys WHERE rp_id = ? AND user_handle = ?") { statement in
            try statement.bind(passkey.rpID, at: 1)
            try statement.bind(passkey.userHandle, at: 2)
            try statement.stepDone()
        }
        try withStatement(
            """
            INSERT OR REPLACE INTO passkeys (
                id, rp_id, user_handle, user_name, display_name, private_key, sign_count, created_at, last_used_at
            )
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
            """
        ) { statement in
            try statement.bind(passkey.id, at: 1)
            try statement.bind(passkey.rpID, at: 2)
            try statement.bind(passkey.userHandle, at: 3)
            try statement.bind(passkey.userName, at: 4)
            try statement.bind(passkey.displayName, at: 5)
            try statement.bind(sealedPrivateKey, at: 6)
            try statement.bind(Int64(passkey.signCount), at: 7)
            try statement.bind(passkey.createdAt.timeIntervalSince1970, at: 8)
            try statement.bind(passkey.lastUsedAt?.timeIntervalSince1970, at: 9)
            try statement.stepDone()
        }
    }

    func passkeyPrivateKey(id: String) throws -> Data? {
        try withStatement("SELECT private_key FROM passkeys WHERE id = ?") { statement in
            try statement.bind(id, at: 1)
            guard try statement.step() == SQLite.row else { return nil }
            return statement.data(at: 0)
        }
    }

    func markPasskeyUsed(id: String, signCount: UInt32, at date: Date = Date()) throws {
        try withStatement("UPDATE passkeys SET sign_count = ?, last_used_at = ? WHERE id = ?") { statement in
            try statement.bind(Int64(signCount), at: 1)
            try statement.bind(date.timeIntervalSince1970, at: 2)
            try statement.bind(id, at: 3)
            try statement.stepDone()
        }
    }

    func deletePasskey(id: String) throws {
        try withStatement("DELETE FROM passkeys WHERE id = ?") { statement in
            try statement.bind(id, at: 1)
            try statement.stepDone()
        }
    }

    func loadAddonKV(namespace: String) throws -> [String: AnyJSON] {
        try withStatement("SELECT key, value FROM addon_kv WHERE namespace = ? ORDER BY key ASC") { statement in
            try statement.bind(namespace, at: 1)
            var result: [String: AnyJSON] = [:]
            let decoder = JSONDecoder()
            while try statement.step() == SQLite.row {
                guard let key = statement.text(at: 0),
                      let rawValue = statement.text(at: 1) else {
                    continue
                }
                if let data = rawValue.data(using: .utf8),
                   let value = try? decoder.decode(AnyJSON.self, from: data) {
                    result[key] = value
                } else {
                    result[key] = .string(rawValue)
                }
            }
            return result
        }
    }

    func loadAddonKV() throws -> [String: [String: AnyJSON]] {
        try withStatement("SELECT namespace, key, value FROM addon_kv ORDER BY namespace ASC, key ASC") { statement in
            var result: [String: [String: AnyJSON]] = [:]
            let decoder = JSONDecoder()
            while try statement.step() == SQLite.row {
                guard let namespace = statement.text(at: 0),
                      let key = statement.text(at: 1),
                      let rawValue = statement.text(at: 2) else {
                    continue
                }
                let decoded: AnyJSON
                if let data = rawValue.data(using: .utf8),
                   let value = try? decoder.decode(AnyJSON.self, from: data) {
                    decoded = value
                } else {
                    decoded = .string(rawValue)
                }
                result[namespace, default: [:]][key] = decoded
            }
            return result
        }
    }

    func setAddonKV(namespace: String, key: String, value: AnyJSON) throws {
        let data = try JSONEncoder().encode(value)
        let encoded = String(data: data, encoding: .utf8) ?? "null"
        try withStatement(
            """
            INSERT INTO addon_kv (namespace, key, value, updated_at)
            VALUES (?, ?, ?, ?)
            ON CONFLICT(namespace, key) DO UPDATE SET
                value = excluded.value,
                updated_at = excluded.updated_at
            """
        ) { statement in
            try statement.bind(namespace, at: 1)
            try statement.bind(key, at: 2)
            try statement.bind(encoded, at: 3)
            try statement.bind(Date().timeIntervalSince1970, at: 4)
            try statement.stepDone()
        }
    }

    func deleteAddonKV(namespace: String, key: String) throws {
        try withStatement("DELETE FROM addon_kv WHERE namespace = ? AND key = ?") { statement in
            try statement.bind(namespace, at: 1)
            try statement.bind(key, at: 2)
            try statement.stepDone()
        }
    }

    func clearAddonKV(namespace: String) throws {
        try withStatement("DELETE FROM addon_kv WHERE namespace = ?") { statement in
            try statement.bind(namespace, at: 1)
            try statement.stepDone()
        }
    }

    func loadMediaPermissionDecisions() throws -> [StoredMediaPermissionDecision] {
        try withStatement(
            """
            SELECT origin, device_kind, is_allowed
            FROM media_permissions
            """
        ) { statement in
            var decisions: [StoredMediaPermissionDecision] = []
            while try statement.step() == SQLite.row {
                guard let origin = statement.text(at: 0),
                      let deviceKind = statement.text(at: 1) else {
                    continue
                }

                decisions.append(StoredMediaPermissionDecision(
                    origin: origin,
                    deviceKind: deviceKind,
                    isAllowed: statement.int64(at: 2) != 0
                ))
            }

            return decisions
        }
    }

    func saveMediaPermissionDecision(origin: String, deviceKind: String, isAllowed: Bool) throws {
        try withStatement(
            """
            INSERT INTO media_permissions (origin, device_kind, is_allowed, updated_at)
            VALUES (?, ?, ?, ?)
            ON CONFLICT(origin, device_kind) DO UPDATE SET
                is_allowed = excluded.is_allowed,
                updated_at = excluded.updated_at
            """
        ) { statement in
            try statement.bind(origin, at: 1)
            try statement.bind(deviceKind, at: 2)
            try statement.bind(isAllowed ? Int64(1) : Int64(0), at: 3)
            try statement.bind(Date().timeIntervalSince1970, at: 4)
            try statement.stepDone()
        }
    }

    func loadRecentDownloads(limit: Int) throws -> [BrowserDownload] {
        try withStatement(
            """
            SELECT id, source_url, destination_url, suggested_filename, received_bytes, expected_bytes, started_at, finished_at, status, error_message
            FROM downloads
            ORDER BY started_at DESC
            LIMIT ?
            """
        ) { statement in
            try statement.bind(Int64(limit), at: 1)

            var downloads: [BrowserDownload] = []
            while try statement.step() == SQLite.row {
                guard let rawID = statement.text(at: 0),
                      let id = UUID(uuidString: rawID) else {
                    continue
                }

                let rawSourceURL = statement.text(at: 1)
                let rawDestinationURL = statement.text(at: 2)
                let rawStatus = statement.text(at: 8) ?? BrowserDownloadStatus.failed.storageValue

                downloads.append(
                    BrowserDownload(
                        id: id,
                        sourceURL: rawSourceURL.flatMap(URL.init(string:)),
                        destinationURL: rawDestinationURL.map(URL.init(fileURLWithPath:)),
                        suggestedFilename: statement.text(at: 3) ?? "Download",
                        receivedBytes: statement.int64(at: 4),
                        expectedBytes: statement.optionalInt64(at: 5),
                        startedAt: Date(timeIntervalSince1970: statement.double(at: 6)),
                        finishedAt: statement.optionalDouble(at: 7).map(Date.init(timeIntervalSince1970:)),
                        status: BrowserDownloadStatus(storageValue: rawStatus),
                        errorMessage: statement.text(at: 9)
                    )
                )
            }

            return downloads
        }
    }

    func saveDownload(_ download: BrowserDownload) throws {
        try withStatement(
            """
            INSERT INTO downloads (
                id,
                source_url,
                destination_url,
                suggested_filename,
                received_bytes,
                expected_bytes,
                started_at,
                finished_at,
                status,
                error_message
            )
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET
                source_url = excluded.source_url,
                destination_url = excluded.destination_url,
                suggested_filename = excluded.suggested_filename,
                received_bytes = excluded.received_bytes,
                expected_bytes = excluded.expected_bytes,
                started_at = excluded.started_at,
                finished_at = excluded.finished_at,
                status = excluded.status,
                error_message = excluded.error_message
            """
        ) { statement in
            try statement.bind(download.id.uuidString, at: 1)
            try statement.bind(download.sourceURL?.absoluteString, at: 2)
            try statement.bind(download.destinationURL?.path, at: 3)
            try statement.bind(download.suggestedFilename, at: 4)
            try statement.bind(download.receivedBytes, at: 5)
            try statement.bind(download.expectedBytes, at: 6)
            try statement.bind(download.startedAt.timeIntervalSince1970, at: 7)
            try statement.bind(download.finishedAt?.timeIntervalSince1970, at: 8)
            try statement.bind(download.status.storageValue, at: 9)
            try statement.bind(download.errorMessage, at: 10)
            try statement.stepDone()
        }
    }

    private func configure() throws {
        try execute("PRAGMA foreign_keys = ON")
        try execute("PRAGMA busy_timeout = 5000")
        try execute("PRAGMA journal_mode = WAL")
        try execute("PRAGMA synchronous = NORMAL")
    }

    private func migrateIfNeeded() throws {
        let version = try userVersion()

        if version < 1 {
            try transaction {
                try execute(
                    """
                    CREATE TABLE IF NOT EXISTS sessions (
                        id TEXT PRIMARY KEY,
                        selected_tab_id TEXT,
                        updated_at REAL NOT NULL
                    )
                    """
                )

                try execute(
                    """
                    CREATE TABLE IF NOT EXISTS tabs (
                        id TEXT PRIMARY KEY,
                        session_id TEXT NOT NULL,
                        position INTEGER NOT NULL,
                        title TEXT NOT NULL,
                        url TEXT,
                        created_at REAL NOT NULL,
                        updated_at REAL NOT NULL,
                        FOREIGN KEY(session_id) REFERENCES sessions(id) ON DELETE CASCADE
                    )
                    """
                )

                try execute("CREATE INDEX IF NOT EXISTS tabs_session_position_idx ON tabs(session_id, position)")

                try execute(
                    """
                    CREATE TABLE IF NOT EXISTS history_visits (
                        id INTEGER PRIMARY KEY AUTOINCREMENT,
                        url TEXT NOT NULL,
                        title TEXT NOT NULL,
                        tab_id TEXT,
                        visited_at REAL NOT NULL
                    )
                    """
                )

                try execute("CREATE INDEX IF NOT EXISTS history_visits_visited_at_idx ON history_visits(visited_at DESC)")
                try execute("PRAGMA user_version = 1")
            }
        }

        if version < 2 {
            try transaction {
                try execute(
                    """
                    CREATE TABLE IF NOT EXISTS downloads (
                        id TEXT PRIMARY KEY,
                        source_url TEXT,
                        destination_url TEXT,
                        suggested_filename TEXT NOT NULL,
                        received_bytes INTEGER NOT NULL DEFAULT 0,
                        expected_bytes INTEGER,
                        started_at REAL NOT NULL,
                        finished_at REAL,
                        status TEXT NOT NULL,
                        error_message TEXT
                    )
                    """
                )

                try execute("CREATE INDEX IF NOT EXISTS downloads_started_at_idx ON downloads(started_at DESC)")
                try execute("PRAGMA user_version = 2")
            }
        }

        if version < 3 {
            try transaction {
                try execute(
                    """
                    CREATE TABLE IF NOT EXISTS bookmarks (
                        id TEXT PRIMARY KEY,
                        position INTEGER NOT NULL,
                        title TEXT NOT NULL,
                        url TEXT NOT NULL UNIQUE,
                        created_at REAL NOT NULL,
                        updated_at REAL NOT NULL
                    )
                    """
                )

                try execute("CREATE INDEX IF NOT EXISTS bookmarks_position_idx ON bookmarks(position)")
                try execute("PRAGMA user_version = 3")
            }
        }

        if version < 4 {
            try transaction {
                try execute(
                    """
                    CREATE TABLE IF NOT EXISTS settings (
                        key TEXT PRIMARY KEY,
                        value TEXT NOT NULL,
                        updated_at REAL NOT NULL
                    )
                    """
                )

                try execute(
                    """
                    CREATE TABLE IF NOT EXISTS media_permissions (
                        origin TEXT NOT NULL,
                        device_kind TEXT NOT NULL,
                        is_allowed INTEGER NOT NULL,
                        updated_at REAL NOT NULL,
                        PRIMARY KEY(origin, device_kind)
                    )
                    """
                )

                try execute("CREATE INDEX IF NOT EXISTS media_permissions_origin_idx ON media_permissions(origin)")
                try execute("PRAGMA user_version = 4")
            }
        }

        if version < 5 {
            try transaction {
                let historyColumns = try columns(in: "history_visits")
                if !historyColumns.contains("origin") {
                    try execute("ALTER TABLE history_visits ADD COLUMN origin TEXT")
                }

                try backfillHistoryVisitOrigins()
                try execute("CREATE INDEX IF NOT EXISTS history_visits_origin_idx ON history_visits(origin)")

                try execute(
                    """
                    CREATE TABLE IF NOT EXISTS favicons (
                        origin TEXT PRIMARY KEY,
                        page_url TEXT NOT NULL,
                        image_data BLOB NOT NULL,
                        updated_at REAL NOT NULL
                    )
                    """
                )

                try execute("PRAGMA user_version = 5")
            }
        }

        if version < 7 {
            try transaction {
                try createAutocompleteFrequencyTables()
                try backfillAutocompleteFrequencies()
                try execute("PRAGMA user_version = 7")
            }
        }

        if version < 8 {
            try transaction {
                let historyColumns = try columns(in: "history_visits")
                if !historyColumns.contains("history_journey_id") {
                    try execute("ALTER TABLE history_visits ADD COLUMN history_journey_id TEXT")
                }
                if !historyColumns.contains("history_parent_visit_id") {
                    try execute("ALTER TABLE history_visits ADD COLUMN history_parent_visit_id INTEGER")
                }

                try execute("CREATE INDEX IF NOT EXISTS history_visits_journey_idx ON history_visits(history_journey_id, visited_at DESC)")
                try execute("CREATE INDEX IF NOT EXISTS history_visits_parent_idx ON history_visits(history_parent_visit_id)")
                try execute("PRAGMA user_version = 8")
            }
        }

        if version < 9 {
            try transaction {
                try execute(
                    """
                    CREATE TABLE IF NOT EXISTS user_scripts (
                        id TEXT PRIMARY KEY,
                        position INTEGER NOT NULL,
                        name TEXT NOT NULL,
                        match_patterns TEXT NOT NULL,
                        source TEXT NOT NULL,
                        is_enabled INTEGER NOT NULL,
                        injection_time TEXT NOT NULL,
                        for_main_frame_only INTEGER NOT NULL,
                        created_at REAL NOT NULL,
                        updated_at REAL NOT NULL
                    )
                    """
                )

                try execute("CREATE INDEX IF NOT EXISTS user_scripts_position_idx ON user_scripts(position)")
                try execute("PRAGMA user_version = 9")
            }
        }

        if version < 10 {
            try transaction {
                try execute(
                    """
                    CREATE TABLE IF NOT EXISTS login_credentials (
                        id TEXT PRIMARY KEY,
                        origin TEXT NOT NULL,
                        scheme TEXT NOT NULL,
                        host TEXT NOT NULL,
                        port INTEGER,
                        username TEXT NOT NULL,
                        username_field_name TEXT,
                        password_field_name TEXT,
                        created_at REAL NOT NULL,
                        updated_at REAL NOT NULL,
                        last_used_at REAL,
                        UNIQUE(origin, username)
                    )
                    """
                )

                try execute("CREATE INDEX IF NOT EXISTS login_credentials_origin_idx ON login_credentials(origin)")
                try execute("CREATE INDEX IF NOT EXISTS login_credentials_updated_idx ON login_credentials(updated_at DESC)")
                try execute("PRAGMA user_version = 10")
            }
        }

        if version < 11 {
            try transaction {
                let bookmarkColumns = try columns(in: "bookmarks")
                if bookmarkColumns.contains("profile_id") {
                    try execute(
                        """
                        CREATE TABLE bookmarks_v11 (
                            id TEXT PRIMARY KEY,
                            position INTEGER NOT NULL,
                            title TEXT NOT NULL,
                            url TEXT NOT NULL UNIQUE,
                            created_at REAL NOT NULL,
                            updated_at REAL NOT NULL
                        )
                        """
                    )

                    try execute(
                        """
                        INSERT OR IGNORE INTO bookmarks_v11 (id, position, title, url, created_at, updated_at)
                        SELECT id, position, title, url, created_at, updated_at
                        FROM bookmarks
                        ORDER BY updated_at DESC
                        """
                    )

                    try execute("DROP TABLE bookmarks")
                    try execute("ALTER TABLE bookmarks_v11 RENAME TO bookmarks")
                }

                try execute("CREATE INDEX IF NOT EXISTS bookmarks_position_idx ON bookmarks(position)")
                try execute("PRAGMA user_version = 11")
            }
        }

        if version < 12 {
            try transaction {
                try execute(
                    """
                    CREATE TABLE IF NOT EXISTS addon_kv (
                        namespace TEXT NOT NULL,
                        key TEXT NOT NULL,
                        value TEXT NOT NULL,
                        updated_at REAL NOT NULL,
                        PRIMARY KEY (namespace, key)
                    )
                    """
                )
                try execute("CREATE INDEX IF NOT EXISTS addon_kv_namespace_idx ON addon_kv(namespace)")
                try execute("PRAGMA user_version = 12")
            }
        }

        if version < 13 {
            try transaction {
                // Passwords move out of the macOS Keychain into this database, sealed with the profile's key.
                if !(try columns(in: "login_credentials")).contains("password_secret") {
                    try execute("ALTER TABLE login_credentials ADD COLUMN password_secret BLOB")
                }
                try execute(
                    """
                    CREATE TABLE IF NOT EXISTS passkeys (
                        id TEXT PRIMARY KEY,
                        rp_id TEXT NOT NULL,
                        user_handle BLOB NOT NULL,
                        user_name TEXT NOT NULL,
                        display_name TEXT NOT NULL,
                        private_key BLOB NOT NULL,
                        sign_count INTEGER NOT NULL DEFAULT 0,
                        created_at REAL NOT NULL,
                        last_used_at REAL
                    )
                    """
                )
                try execute("CREATE INDEX IF NOT EXISTS passkeys_rp_idx ON passkeys(rp_id)")
                try execute(
                    """
                    CREATE TABLE IF NOT EXISTS password_never_save (
                        origin TEXT PRIMARY KEY,
                        created_at REAL NOT NULL
                    )
                    """
                )
                try execute("PRAGMA user_version = 13")
            }
        }

        if version < 14 {
            try transaction {
                try execute("CREATE INDEX IF NOT EXISTS history_visits_visited_at_id_idx ON history_visits(visited_at DESC, id DESC)")
                try execute("CREATE INDEX IF NOT EXISTS history_visits_journey_tab_visited_idx ON history_visits(history_journey_id, tab_id, visited_at DESC, id DESC)")
                try execute("PRAGMA user_version = 14")
            }
        }
        if version < 15 {
            try transaction {
                guard try userVersion() < 15 else { return }
                try execute("ALTER TABLE sessions ADD COLUMN presentation TEXT")
                try execute("UPDATE sessions SET presentation = (SELECT value FROM addon_kv WHERE namespace = '$aria.pages' AND key = sessions.id)")
                try execute("DELETE FROM addon_kv WHERE namespace = '$aria.pages'")
                try execute("CREATE TABLE credential_import (id INTEGER PRIMARY KEY, collection TEXT, payload TEXT)")
                try execute("PRAGMA user_version = 15")
            }
        }
        // An add-on's data cannot be a prerequisite for opening the native profile.
        if version < 15 { stagePreviousVault() }
    }

    func loadPresentation(sessionID: String) throws -> AnyJSON? {
        try withStatement("SELECT presentation FROM sessions WHERE id = ?") { stmt in
            try stmt.bind(sessionID, at: 1)
            guard try stmt.step() == SQLite.row, let json = stmt.text(at: 0) else { return nil }
            return try? JSONDecoder().decode(AnyJSON.self, from: Data(json.utf8))
        }
    }

    /// Only quarantine old local documents. Their contents and migration flags are untrusted.
    /// No legacy row can automatically delete, replace or enter the native vault.
    private func stagePreviousVault() {
        do {
            try transaction {
                guard try withStatement("SELECT 1 FROM sqlite_master WHERE type='table' AND name='addon_documents'",
                                        { try $0.step() == SQLite.row }) else { return }
                let filter = "collection IN ('sealed_logins','sealed_passkeys','password_never_save')"
                try execute("INSERT INTO credential_import (collection, payload) SELECT collection, data FROM addon_documents WHERE " + filter)
                try execute("DELETE FROM addon_documents WHERE " + filter)
            }
        } catch {
            NSLog("Previous password data could not be staged. Original records retained.")
        }
    }

    func pendingImports() throws -> [CredentialImport] {
        try withStatement("SELECT id, collection, payload FROM credential_import") { statement in
            var result: [CredentialImport] = []
            while try statement.step() == SQLite.row {
                let json = Data((statement.text(at: 2) ?? "").utf8)
                let row = try? JSONDecoder().decode(AnyJSON.self, from: json)
                result.append(CredentialImport(id: statement.int64(at: 0), collection: statement.text(at: 1) ?? "", row: row))
            }
            return result
        }
    }

    /// Only the authenticated native review UI calls this. Read the row again and
    /// reject identity changes and conflicts rather than replacing live credentials.
    func reviewImport(_ item: CredentialImport, include: Bool) throws {
        let invalid = BrowserDatabaseError.sqliteFailure("This record is invalid or conflicts with a saved credential.")
        try transaction {
            guard let entry = try pendingImports().first(where: { $0.id == item.id }), item == entry else { throw invalid }
            if include {
                guard let row = item.row, let site = item.site else { throw invalid }
                let created = Date(timeIntervalSince1970: row["createdAt"]?.number ?? 0)
                let used = row["lastUsedAt"]?.number.map(Date.init(timeIntervalSince1970:))
                switch item.collection {
                case "sealed_logins":
                    guard let origin = URL(string: site), let host = origin.host, let scheme = origin.scheme,
                          let sealed = row["sealedPassword"]?.string.flatMap({ Data(base64Encoded: $0) }), !sealed.isEmpty,
                          try !loadLoginCredentials(forOrigin: site).contains(where: { $0.username == item.account }) else { throw invalid }
                    let login = StoredLoginCredential(id: UUID(), origin: site, scheme: scheme, host: host, port: origin.port,
                        username: item.account, usernameFieldName: row["usernameFieldName"]?.string,
                        passwordFieldName: row["passwordFieldName"]?.string,
                        createdAt: created, updatedAt: Date(timeIntervalSince1970: row["updatedAt"]?.number ?? 0), lastUsedAt: used)
                    try upsertLogin(login, sealed: sealed)
                case "sealed_passkeys":
                    guard let id = row["id"]?.string, !id.isEmpty,
                          let handle = row["userHandleBase64"]?.string.flatMap({ Data(base64Encoded: $0) }),
                          let sealed = row["sealedPrivateKey"]?.string.flatMap({ Data(base64Encoded: $0) }), !sealed.isEmpty,
                          try !loadPasskeys().contains(where: { $0.id == id || ($0.rpID == site && $0.userHandle == handle) }) else { throw invalid }
                    let key = StoredPasskey(id: id, rpID: site, userHandle: handle, userName: item.account,
                        displayName: row["displayName"]?.string ?? "", signCount: row["signCount"]?.number.flatMap(UInt32.init(exactly:)) ?? 0,
                        createdAt: created, lastUsedAt: used)
                    try upsertPasskey(key, sealedPrivateKey: sealed)
                case "password_never_save": try setNeverSave(origin: site, true)
                default: throw invalid
                }
            }
            try withStatement("DELETE FROM credential_import WHERE id = ?") {
                try $0.bind(item.id, at: 1)
                try $0.stepDone()
            }
        }
    }

    private func createAutocompleteFrequencyTables() throws {
        try execute(
            """
            CREATE TABLE IF NOT EXISTS site_visit_frequencies (
                host TEXT PRIMARY KEY,
                registrable_domain TEXT NOT NULL,
                subdomain TEXT,
                title TEXT NOT NULL,
                url TEXT NOT NULL,
                visit_count INTEGER NOT NULL,
                last_visited_at REAL NOT NULL
            )
            """
        )
        try execute("CREATE INDEX IF NOT EXISTS site_visit_frequencies_registrable_idx ON site_visit_frequencies(registrable_domain)")
        try execute("CREATE INDEX IF NOT EXISTS site_visit_frequencies_subdomain_idx ON site_visit_frequencies(subdomain)")
        try execute("CREATE INDEX IF NOT EXISTS site_visit_frequencies_count_idx ON site_visit_frequencies(visit_count DESC, last_visited_at DESC)")

        try execute(
            """
            CREATE TABLE IF NOT EXISTS page_visit_frequencies (
                url TEXT PRIMARY KEY,
                title TEXT NOT NULL,
                host TEXT NOT NULL,
                registrable_domain TEXT NOT NULL,
                subdomain TEXT,
                visit_count INTEGER NOT NULL,
                last_visited_at REAL NOT NULL
            )
            """
        )
        try execute("CREATE INDEX IF NOT EXISTS page_visit_frequencies_host_idx ON page_visit_frequencies(host)")
        try execute("CREATE INDEX IF NOT EXISTS page_visit_frequencies_registrable_idx ON page_visit_frequencies(registrable_domain)")
        try execute("CREATE INDEX IF NOT EXISTS page_visit_frequencies_count_idx ON page_visit_frequencies(visit_count DESC, last_visited_at DESC)")
    }

    private func recordAutocompleteVisit(url: URL, title: String, visitedAt: Double) throws {
        guard let parts = Self.autocompleteHostParts(for: url) else {
            return
        }

        try withStatement(
            """
            INSERT INTO site_visit_frequencies (
                host,
                registrable_domain,
                subdomain,
                title,
                url,
                visit_count,
                last_visited_at
            )
            VALUES (?, ?, ?, ?, ?, 1, ?)
            ON CONFLICT(host) DO UPDATE SET
                registrable_domain = excluded.registrable_domain,
                subdomain = excluded.subdomain,
                title = excluded.title,
                url = excluded.url,
                visit_count = site_visit_frequencies.visit_count + 1,
                last_visited_at = excluded.last_visited_at
            """
        ) { statement in
            try statement.bind(parts.host, at: 1)
            try statement.bind(parts.registrableDomain, at: 2)
            try statement.bind(parts.subdomain, at: 3)
            try statement.bind(title, at: 4)
            try statement.bind(Self.siteURLString(for: url, host: parts.host), at: 5)
            try statement.bind(visitedAt, at: 6)
            try statement.stepDone()
        }

        try withStatement(
            """
            INSERT INTO page_visit_frequencies (
                url,
                title,
                host,
                registrable_domain,
                subdomain,
                visit_count,
                last_visited_at
            )
            VALUES (?, ?, ?, ?, ?, 1, ?)
            ON CONFLICT(url) DO UPDATE SET
                title = excluded.title,
                host = excluded.host,
                registrable_domain = excluded.registrable_domain,
                subdomain = excluded.subdomain,
                visit_count = page_visit_frequencies.visit_count + 1,
                last_visited_at = excluded.last_visited_at
            """
        ) { statement in
            try statement.bind(url.absoluteString, at: 1)
            try statement.bind(title, at: 2)
            try statement.bind(parts.host, at: 3)
            try statement.bind(parts.registrableDomain, at: 4)
            try statement.bind(parts.subdomain, at: 5)
            try statement.bind(visitedAt, at: 6)
            try statement.stepDone()
        }
    }

    private func backfillAutocompleteFrequencies() throws {
        try withStatement(
            """
            SELECT url, title, visited_at
            FROM history_visits
            ORDER BY visited_at ASC
            """
        ) { statement in
            while try statement.step() == SQLite.row {
                guard let rawURL = statement.text(at: 0),
                      let url = URL(string: rawURL) else {
                    continue
                }

                try recordAutocompleteVisit(
                    url: url,
                    title: statement.text(at: 1) ?? url.host() ?? rawURL,
                    visitedAt: statement.double(at: 2)
                )
            }
        }
    }

    private func backfillHistoryVisitOrigins() throws {
        let visits = try withStatement("SELECT id, url FROM history_visits WHERE origin IS NULL") { statement in
            var visits: [(id: Int64, origin: String)] = []
            while try statement.step() == SQLite.row {
                guard let rawURL = statement.text(at: 1),
                      let url = URL(string: rawURL),
                      let origin = BrowserNavigation.originKey(for: url) else {
                    continue
                }

                visits.append((id: statement.int64(at: 0), origin: origin))
            }
            return visits
        }

        for visit in visits {
            try withStatement("UPDATE history_visits SET origin = ? WHERE id = ?") { statement in
                try statement.bind(visit.origin, at: 1)
                try statement.bind(visit.id, at: 2)
                try statement.stepDone()
            }
        }
    }

    private func columns(in tableName: String) throws -> Set<String> {
        try withStatement("PRAGMA table_info(\(tableName))") { statement in
            var columns = Set<String>()
            while try statement.step() == SQLite.row {
                if let name = statement.text(at: 1) {
                    columns.insert(name)
                }
            }
            return columns
        }
    }

    /// Removes a window session and its tabs.
    private func removeSessionRows(_ id: String) throws {
        for query in ["DELETE FROM tabs WHERE session_id = ?", "DELETE FROM sessions WHERE id = ?"] {
            try withStatement(query) { statement in
                try statement.bind(id, at: 1)
                try statement.stepDone()
            }
        }
    }

    func deleteSession(sessionID: String) throws {
        try transaction { try removeSessionRows(sessionID) }
    }

    /// Removes every session not in `keeping`, such as rows left by secondary windows after a crash.
    func pruneSessions(keeping liveSessionIDs: Set<String>) throws {
        let storedIDs: [String] = try withStatement("SELECT id FROM sessions") { statement in
            var ids: [String] = []
            while try statement.step() == SQLite.row {
                if let id = statement.text(at: 0) {
                    ids.append(id)
                }
            }
            return ids
        }
        let staleIDs = storedIDs.filter { !liveSessionIDs.contains($0) }
        guard !staleIDs.isEmpty else { return }
        try transaction {
            for id in staleIDs {
                try removeSessionRows(id)
            }
        }
    }

    private func loadSelectedPageID(sessionID: String) throws -> UUID? {
        try withStatement("SELECT selected_tab_id FROM sessions WHERE id = ?") { statement in
            try statement.bind(sessionID, at: 1)

            guard try statement.step() == SQLite.row else {
                return nil
            }

            guard let rawID = statement.text(at: 0) else {
                return nil
            }

            return UUID(uuidString: rawID)
        }
    }

    private func loadPages(sessionID: String) throws -> [StoredBrowserPage] {
        let tabRows = try withStatement(
            """
            SELECT id, position, title, url
            FROM tabs
            WHERE session_id = ?
            ORDER BY position ASC
            """
        ) { statement in
            try statement.bind(sessionID, at: 1)

            var tabs: [(id: UUID, position: Int, title: String, url: URL?)] = []
            while try statement.step() == SQLite.row {
                guard let rawID = statement.text(at: 0),
                      let id = UUID(uuidString: rawID) else {
                    continue
                }

                let rawURL = statement.text(at: 3)
                tabs.append((
                    id: id,
                    position: Int(statement.int64(at: 1)),
                    title: statement.text(at: 2) ?? "New Tab",
                    url: rawURL.flatMap(URL.init(string:))
                ))
            }

            return tabs
        }

        let origins = Set(tabRows.compactMap { $0.url.flatMap(BrowserNavigation.originKey(for:)) })
        let faviconsByOrigin = try loadFavicons(forOrigins: origins)

        var pages: [StoredBrowserPage] = []
        pages.reserveCapacity(tabRows.count)
        for row in tabRows {
            let origin = row.url.flatMap(BrowserNavigation.originKey(for:))
            pages.append(
                StoredBrowserPage(
                    id: row.id,
                    position: row.position,
                    title: row.title,
                    url: row.url,
                    faviconData: origin.flatMap { faviconsByOrigin[$0] }
                )
            )
        }

        return pages
    }

    private func faviconData(for url: URL?) throws -> Data? {
        guard let url,
              let origin = BrowserNavigation.originKey(for: url) else {
            return nil
        }

        return try withStatement("SELECT image_data FROM favicons WHERE origin = ?") { statement in
            try statement.bind(origin, at: 1)
            guard try statement.step() == SQLite.row else {
                return nil
            }

            return statement.data(at: 0)
        }
    }

    private func userVersion() throws -> Int {
        try withStatement("PRAGMA user_version") { statement in
            guard try statement.step() == SQLite.row else {
                return 0
            }

            return Int(statement.int64(at: 0))
        }
    }

    private func transaction(_ operation: () throws -> Void) throws {
        try execute("BEGIN IMMEDIATE TRANSACTION")

        do {
            try operation()
            try execute("COMMIT")
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }

    private func execute(_ sql: String) throws {
        var errorMessage: UnsafeMutablePointer<CChar>?
        let result = sql.withCString { sqlite3_exec(db, $0, nil, nil, &errorMessage) }

        guard result == SQLite.ok else {
            let message: String
            if let errorMessage {
                message = String(cString: errorMessage)
                sqlite3_free(errorMessage)
            } else {
                message = db.map(SQLite.message(for:)) ?? "SQLite command failed."
            }
            throw BrowserDatabaseError.sqliteFailure(message)
        }
    }

    private func withStatement<T>(_ sql: String, _ operation: (SQLiteStatement) throws -> T) throws -> T {
        try operation(SQLiteStatement(db: db, sql: sql))
    }
}
