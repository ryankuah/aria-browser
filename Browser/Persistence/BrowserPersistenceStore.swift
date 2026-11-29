import Foundation

struct BrowserStartupData: Sendable {
    var settings: [String: String] = [:]
    var mediaPermissionDecisions: [StoredMediaPermissionDecision] = []
    var bookmarks: [StoredBrowserBookmark] = []
    var downloads: [BrowserDownload] = []
    var loginCredentials: [StoredLoginCredential] = []
    var session: StoredBrowserSession?
    var databaseOverview: StoredDatabaseOverview?
}

@MainActor
final class BrowserPersistenceStoreRegistry {
    static let shared = BrowserPersistenceStoreRegistry()

    private var stores: [String: BrowserPersistenceStore] = [:]

    func store(for profile: BrowserProfile) -> BrowserPersistenceStore {
        if let existing = stores[profile.id] {
            return existing
        }
        let created = BrowserPersistenceStore(
            profileID: profile.id,
            databaseURL: ProfileStore.shared.databaseURL(for: profile)
        )
        stores[profile.id] = created
        return created
    }

    func closeAndEvict(profileID: String) async {
        guard let existing = stores.removeValue(forKey: profileID) else { return }
        await existing.close()
    }
}

actor BrowserPersistenceStore {
    private let profileID: String
    private let databaseURL: URL?
    private var database: BrowserDatabase?
    private var didAttemptOpen = false
    private var didRunDownloadRecovery = false
    private var didPruneSessions = false
    private var didMigratePlaintextPasswords = false

    init(profileID: String = BrowserProfile.defaultID, databaseURL: URL? = nil) {
        self.profileID = profileID
        self.databaseURL = databaseURL
    }

    func close() {
        database?.close()
        database = nil
        didAttemptOpen = false
        didRunDownloadRecovery = false
    }

    func loadStartupData(
        sessionID: String = BrowserDatabase.defaultSessionID,
        liveDownloadIDs: Set<UUID> = [],
        liveSessionIDs: Set<String> = []
    ) -> BrowserStartupData {
        var data = BrowserStartupData()
        if !didPruneSessions {
            didPruneSessions = true
            save("Browser session cleanup failed") {
                try $0.pruneSessions(keeping: liveSessionIDs.union([BrowserDatabase.defaultSessionID, sessionID]))
            }
        }
        data.settings = load(default: [:]) { try $0.loadSettings() }
        data.mediaPermissionDecisions = load(default: []) { try $0.loadMediaPermissionDecisions() }
        data.downloads = load(default: []) { database in
            let recent = try database.loadRecentDownloads(limit: 50)
            if !didRunDownloadRecovery {
                didRunDownloadRecovery = true
                return try Self.interruptActiveDownloads(recent, excluding: liveDownloadIDs, database: database)
            }
            return recent
        }
        data.bookmarks = load(default: []) { try $0.loadBookmarks() }
        data.loginCredentials = load(default: []) { database in
            migratePlaintextPasswordsIfNeeded(database: database)
            return try database.loadLoginCredentials()
        }
        data.session = load(default: StoredBrowserSession?.none) { try $0.loadSession(sessionID: sessionID) }
        data.databaseOverview = load(default: StoredDatabaseOverview?.none) { database in
            StoredDatabaseOverview(
                path: database.url.path,
                tables: try database.listTables(),
                kv: try database.loadAddonKV(),
                settings: data.settings
            )
        }
        return data
    }

    func saveSession(
        sessionID: String = BrowserDatabase.defaultSessionID,
        tabs: [BrowserTabSnapshot],
        selectedTabID: UUID?
    ) {
        save("Browser session save failed") {
            try $0.saveSession(sessionID: sessionID, tabs: tabs, selectedTabID: selectedTabID)
        }
    }

    func deleteSession(sessionID: String) {
        guard sessionID != BrowserDatabase.defaultSessionID else { return }
        save("Browser session delete failed") {
            try $0.deleteSession(sessionID: sessionID)
        }
    }

    func saveSetting(key: String, value: String) {
        save("Browser setting save failed") {
            try $0.saveSetting(key: key, value: value)
        }
    }

    func saveMediaPermissionDecision(origin: String, deviceKind: String, isAllowed: Bool) {
        save("Browser media permission decision save failed") {
            try $0.saveMediaPermissionDecision(origin: origin, deviceKind: deviceKind, isAllowed: isAllowed)
        }
    }

    func loadLoginCredentials() -> [StoredLoginCredential] {
        load(default: []) { database in
            migratePlaintextPasswordsIfNeeded(database: database)
            return try database.loadLoginCredentials()
        }
    }

    func saveLoginCredential(_ credential: StoredLoginCredential) -> Bool {
        saveReturningBool("Browser login credential save failed") {
            try $0.saveLoginCredential(credential)
        }
    }

    func markLoginCredentialUsed(id: UUID) {
        save("Browser login credential usage update failed") {
            try $0.markLoginCredentialUsed(id: id)
        }
    }

    func deleteLoginCredential(id: UUID) -> Bool {
        saveReturningBool("Browser login credential delete failed") {
            try $0.deleteLoginCredential(id: id)
        }
    }

    func loadDatabaseOverview() -> StoredDatabaseOverview {
        load(default: StoredDatabaseOverview(path: "", tables: [], kv: [:], settings: [:])) { database in
            StoredDatabaseOverview(
                path: database.url.path,
                tables: try database.listTables(),
                kv: try database.loadAddonKV(),
                settings: try database.loadSettings()
            )
        }
    }

    func queryDatabase(sql: String, params: [AnyJSON] = [], limit: Int = 500) -> StoredDatabaseQueryResult {
        guard let database = databaseIfAvailable() else {
            return StoredDatabaseQueryResult(
                sql: sql,
                columns: [],
                rows: [],
                rowCount: 0,
                truncated: false,
                error: "Browser database is unavailable."
            )
        }

        do {
            return try database.runQuery(sql: sql, params: params, limit: limit)
        } catch {
            return StoredDatabaseQueryResult(
                sql: sql,
                columns: [],
                rows: [],
                rowCount: 0,
                truncated: false,
                error: error.localizedDescription
            )
        }
    }

    func executeDatabase(sql: String, params: [AnyJSON] = []) -> (changes: Int, error: String?) {
        guard let database = databaseIfAvailable() else {
            return (0, "Browser database is unavailable.")
        }

        do {
            let changes = try database.runExecute(sql: sql, params: params)
            return (changes, nil)
        } catch {
            return (0, error.localizedDescription)
        }
    }

    @discardableResult
    func setAddonKV(namespace: String, key: String, value: AnyJSON) -> Bool {
        saveReturningBool("Browser addon KV save failed") {
            try $0.setAddonKV(namespace: namespace, key: key, value: value)
        }
    }

    @discardableResult
    func deleteAddonKV(namespace: String, key: String) -> Bool {
        saveReturningBool("Browser addon KV delete failed") {
            try $0.deleteAddonKV(namespace: namespace, key: key)
        }
    }

    @discardableResult
    func clearAddonKV(namespace: String) -> Bool {
        saveReturningBool("Browser addon KV clear failed") {
            try $0.clearAddonKV(namespace: namespace)
        }
    }

    func loadBookmarks() -> [StoredBrowserBookmark] {
        load(default: []) { try $0.loadBookmarks() }
    }

    func saveDownload(_ download: BrowserDownload) {
        save("Browser download save failed") {
            try $0.saveDownload(download)
        }
    }

    func saveBookmark(_ bookmark: StoredBrowserBookmark) {
        save("Browser bookmark save failed") {
            try $0.saveBookmark(bookmark)
        }
    }

    func deleteBookmarkAndReindex(id: UUID, remainingBookmarks: [StoredBrowserBookmark]) {
        save("Browser bookmark delete failed") { database in
            try database.deleteBookmark(id: id)
            for bookmark in remainingBookmarks {
                try database.saveBookmark(bookmark)
            }
        }
    }

    func recordHistoryVisit(
        url: URL,
        title: String,
        tabID: UUID?,
        journeyID: UUID?,
        parentVisitID: Int64?
    ) -> Int64? {
        load(default: Int64?.none) { database in
            try database.recordHistoryVisit(
                url: url,
                title: title,
                tabID: tabID,
                journeyID: journeyID,
                parentVisitID: parentVisitID
            )
        }
    }

    func saveFavicon(origin: String, pageURL: URL, imageData: Data) {
        save("Browser favicon save failed") {
            try $0.saveFavicon(origin: origin, pageURL: pageURL, imageData: imageData)
        }
    }

    func loadHistoryVisits(limit: Int) -> [StoredHistoryVisit] {
        load(default: []) { try $0.loadRecentHistoryVisits(limit: limit) }
    }

    func loadHistoryTreeNodes(limit: Int) -> [StoredHistoryTreeNode] {
        load(default: []) { try $0.loadRecentHistoryTreeNodes(limit: limit) }
    }

    /// Migrates any plaintext logins previously written to `addon_kv["passwords"]` into
    /// `login_credentials` + macOS Keychain, and scrubs the plaintext rows from SQLite.
    private func migratePlaintextPasswordsIfNeeded(database: BrowserDatabase) {
        guard !didMigratePlaintextPasswords else { return }
        didMigratePlaintextPasswords = true

        guard let allKV = try? database.loadAddonKV(),
              let legacyBucket = allKV["passwords"],
              !legacyBucket.isEmpty else {
            return
        }

        var migratedAny = false
        var allSucceeded = true
        for (key, raw) in legacyBucket {
            guard let password = raw["password"]?.string, !password.isEmpty else {
                try? database.deleteAddonKV(namespace: "passwords", key: key)
                continue
            }
            let rawOrigin = raw["origin"]?.string ?? raw["host"]?.string ?? ""
            guard let parsed = StoredLoginCredential.parseOrigin(from: rawOrigin) else {
                continue
            }
            let username = (raw["username"]?.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let updatedAt: Date = {
                if let ms = raw["updatedAt"]?.number, ms > 0 {
                    return Date(timeIntervalSince1970: ms > 1_000_000_000_000 ? ms / 1000 : ms)
                }
                return Date()
            }()
            let credential = StoredLoginCredential(
                id: UUID(),
                origin: parsed.origin,
                scheme: parsed.scheme,
                host: parsed.host,
                port: parsed.port,
                username: username,
                usernameFieldName: nil,
                passwordFieldName: nil,
                createdAt: updatedAt,
                updatedAt: updatedAt,
                lastUsedAt: nil
            )
            do {
                try BrowserCredentialKeychain.savePassword(password, for: credential, profileID: profileID)
                try database.saveLoginCredential(credential)
                try database.deleteAddonKV(namespace: "passwords", key: key)
                migratedAny = true
            } catch {
                allSucceeded = false
                NSLog("Failed to migrate legacy password entry \(key): \(error.localizedDescription)")
            }
        }
        if migratedAny && allSucceeded {
            try? database.clearAddonKV(namespace: "passwords")
        }
    }

    private func databaseIfAvailable() -> BrowserDatabase? {
        if didAttemptOpen {
            return database
        }

        didAttemptOpen = true
        do {
            if let databaseURL {
                database = try BrowserDatabase.open(at: databaseURL)
            } else {
                database = try BrowserDatabase.openDefault()
            }
        } catch {
            NSLog("Browser persistence disabled: \(error.localizedDescription)")
        }

        return database
    }

    private func load<T>(default defaultValue: T, _ operation: (BrowserDatabase) throws -> T) -> T {
        guard let database = databaseIfAvailable() else {
            return defaultValue
        }

        do {
            return try operation(database)
        } catch {
            NSLog("Browser persistence load failed: \(error.localizedDescription)")
            return defaultValue
        }
    }

    private func save(_ failureMessage: String, operation: (BrowserDatabase) throws -> Void) {
        guard let database = databaseIfAvailable() else {
            return
        }

        do {
            try operation(database)
        } catch {
            NSLog("\(failureMessage): \(error.localizedDescription)")
        }
    }

    private func saveReturningBool(_ failureMessage: String, operation: (BrowserDatabase) throws -> Void) -> Bool {
        guard let database = databaseIfAvailable() else {
            return false
        }

        do {
            try operation(database)
            return true
        } catch {
            NSLog("\(failureMessage): \(error.localizedDescription)")
            return false
        }
    }

    private static func interruptActiveDownloads(
        _ downloads: [BrowserDownload],
        excluding liveDownloadIDs: Set<UUID>,
        database: BrowserDatabase
    ) throws -> [BrowserDownload] {
        try downloads.map { download in
            guard download.status == .inProgress,
                  !liveDownloadIDs.contains(download.id) else {
                return download
            }

            var interruptedDownload = download
            interruptedDownload.status = .failed
            interruptedDownload.finishedAt = Date()
            interruptedDownload.errorMessage = "Interrupted. Start the download again from the website."
            try database.saveDownload(interruptedDownload)
            return interruptedDownload
        }
    }
}
