import Foundation

struct BrowserStartupData: Sendable {
    var settings: [String: String] = [:]
    var mediaPermissionDecisions: [StoredMediaPermissionDecision] = []
    var bookmarks: [StoredBrowserBookmark] = []
    var downloads: [BrowserDownload] = []
    var loginCredentials: [StoredLoginCredential] = []
    var neverSaveOrigins: [String] = []
    var passkeys: [StoredPasskey] = []
    var session: StoredBrowserSession?
    var presentation: AnyJSON?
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
    private var didMigrateKeychainPasswords = false

    init(profileID: String = BrowserProfile.defaultID, databaseURL: URL? = nil) {
        self.profileID = profileID
        self.databaseURL = databaseURL
    }

    func close() {
        database?.close()
        database = nil
        didAttemptOpen = false
        didRunDownloadRecovery = false
        didMigratePlaintextPasswords = false
        didMigrateKeychainPasswords = false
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
            let credentials = try database.loadLoginCredentials()
            migrateKeychainPasswordsIfNeeded(credentials, database: database)
            return credentials
        }
        data.neverSaveOrigins = load(default: []) { try $0.loadNeverSaveOrigins() }
        data.passkeys = load(default: []) { try $0.loadPasskeys() }
        data.presentation = load(default: AnyJSON?.none) { try $0.loadPresentation(sessionID: sessionID) }
        data.session = load(default: StoredBrowserSession?.none) { try $0.loadSession(sessionID: sessionID) }
        // Import the pre-page-registry selection encoding once. New snapshots only contain page IDs.
        if let session = data.session, let selected = session.focusedPageID,
           !session.pages.contains(where: { $0.id == selected }),
           let saved = data.bookmarks.first(where: { $0.id == selected }) {
            let page = StoredBrowserPage(id: UUID(), position: session.pages.count, title: saved.title,
                                        url: saved.url, faviconData: nil)
            data.session = StoredBrowserSession(focusedPageID: page.id, pages: session.pages + [page])
        }
        return data
    }

    func saveSession(_ snapshot: WindowSnapshot, sessionID: String, replacing previous: String? = nil) {
        save("Window snapshot save failed") {
            try $0.saveSession(sessionID: sessionID, tabs: snapshot.pages, focusedPageID: snapshot.focused,
                               presentation: snapshot.presentation, replacing: previous)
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

    func pendingImports() -> [CredentialImport] { load(default: []) { try $0.pendingImports() } }

    func reviewImport(_ item: CredentialImport, include: Bool) -> String? {
        save("Could not import credential") { db in
            if include, item.collection != "password_never_save" {
                let key = item.collection == "sealed_logins" ? "sealedPassword" : "sealedPrivateKey"
                guard let data = item.row?[key]?.string.flatMap({ Data(base64Encoded: $0) }) else {
                    throw BrowserSecretBox.Failure.unreadable
                }
                _ = try BrowserSecretBox.open(data, profileID: profileID)
            }
            try db.reviewImport(item, include: include)
        }
    }

    func loadLoginCredentials() -> [StoredLoginCredential] {
        load(default: []) { database in
            migratePlaintextPasswordsIfNeeded(database: database)
            let credentials = try database.loadLoginCredentials()
            migrateKeychainPasswordsIfNeeded(credentials, database: database)
            return credentials
        }
    }

    func loadLoginCredentials(forOrigin origin: String) -> [StoredLoginCredential] {
        load(default: []) { database in
            migratePlaintextPasswordsIfNeeded(database: database)
            let credentials = try database.loadLoginCredentials(forOrigin: origin)
            if !didMigrateKeychainPasswords {
                let all = try database.loadLoginCredentials()
                migrateKeychainPasswordsIfNeeded(all, database: database)
            }
            return credentials
        }
    }

    func saveLoginCredentialsBatch(_ entries: [(credential: StoredLoginCredential, password: String)]) -> Int {
        guard !entries.isEmpty, let database = databaseIfAvailable() else { return 0 }
        do {
            var sealedEntries: [(credential: StoredLoginCredential, sealed: Data)] = []
            sealedEntries.reserveCapacity(entries.count)
            for entry in entries {
                let sealed = try BrowserSecretBox.seal(entry.password, profileID: profileID)
                sealedEntries.append((entry.credential, sealed))
            }
            return try database.saveLoginCredentialsBatch(sealedEntries)
        } catch {
            NSLog("Browser login credential batch save failed: \(error.localizedDescription)")
            return 0
        }
    }

    /// Saves a login and its sealed password. Returns why it failed, or nil.
    func saveLoginCredential(_ credential: StoredLoginCredential, password: String, replacing staleIDs: Set<UUID> = []) -> String? {
        save("Browser login credential save failed") {
            try $0.saveLoginCredential(credential, sealed: try BrowserSecretBox.seal(password, profileID: profileID),
                                       replacing: staleIDs)
        }
    }

    func loginPassword(id: UUID) -> String? {
        load(default: nil) { database in
            guard let sealed = try database.passwordSecret(credentialID: id) else { return nil }
            return try BrowserSecretBox.openString(sealed, profileID: profileID)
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

    func loadNeverSaveOrigins() -> [String] {
        load(default: []) { try $0.loadNeverSaveOrigins() }
    }

    func setNeverSave(origin: String, _ isNeverSaved: Bool) {
        save("Browser never-save update failed") { try $0.setNeverSave(origin: origin, isNeverSaved) }
    }

    func loadPasskeys() -> [StoredPasskey] {
        load(default: []) { try $0.loadPasskeys() }
    }

    /// Saves a passkey with its sealed private key. Returns why it failed, or nil.
    func savePasskey(_ passkey: StoredPasskey, privateKey: Data) -> String? {
        save("Browser passkey save failed") {
            try $0.savePasskey(passkey, sealedPrivateKey: try BrowserSecretBox.seal(privateKey, profileID: profileID))
        }
    }

    func passkeyPrivateKey(id: String) -> Data? {
        load(default: nil) { database in
            guard let sealed = try database.passkeyPrivateKey(id: id) else { return nil }
            return try BrowserSecretBox.open(sealed, profileID: profileID)
        }
    }

    func markPasskeyUsed(id: String, signCount: UInt32) {
        save("Browser passkey usage update failed") { try $0.markPasskeyUsed(id: id, signCount: signCount) }
    }

    func deletePasskey(id: String) {
        save("Browser passkey delete failed") { try $0.deletePasskey(id: id) }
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
        func failed(_ error: String) -> StoredDatabaseQueryResult {
            StoredDatabaseQueryResult(sql: sql, columns: [], rows: [], rowCount: 0, truncated: false, error: error)
        }
        guard let database = databaseIfAvailable() else { return failed("Browser database is unavailable.") }
        do {
            return try database.runQuery(sql: sql, params: params, limit: limit)
        } catch {
            return failed(error.localizedDescription)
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
            try database.deleteBookmarkAndReindex(id: id, remainingBookmarks: remainingBookmarks)
        }
    }

    func recordHistoryVisit(
        url: URL,
        title: String,
        pageID: UUID?,
        journeyID: UUID?,
        parentVisitID: Int64?
    ) -> Int64? {
        load(default: Int64?.none) { database in
            try database.recordHistoryVisit(
                url: url,
                title: title,
                pageID: pageID,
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

    func loadHistorySnapshot(limit: Int) -> StoredHistorySnapshot {
        load(default: StoredHistorySnapshot(visits: [], treeNodes: [], faviconsByOrigin: [:])) {
            try $0.loadRecentHistorySnapshot(limit: limit)
        }
    }

    /// Copy older Keychain credentials. Keep the originals for people returning to 1.5.4.
    private func migrateKeychainPasswordsIfNeeded(_ credentials: [StoredLoginCredential], database: BrowserDatabase) {
        guard !didMigrateKeychainPasswords else { return }
        didMigrateKeychainPasswords = true
        guard let missing = try? database.credentialIDsWithoutSecret(), !missing.isEmpty else { return }
        var secretsToSave: [(id: UUID, sealed: Data)] = []
        for credential in credentials where missing.contains(credential.id) {
            guard let password = try? BrowserCredentialKeychain.password(for: credential, profileID: profileID) else {
                continue
            }
            do {
                secretsToSave.append((credential.id, try BrowserSecretBox.seal(password, profileID: profileID)))
            } catch {
                NSLog("Failed to move a Keychain password into the database: \(error.localizedDescription)")
            }
        }
        if !secretsToSave.isEmpty {
            do {
                try database.savePasswordSecretsBatch(secretsToSave)
            } catch {
                NSLog("Failed to save migrated Keychain passwords: \(error.localizedDescription)")
            }
        }
    }

    /// Migrates any plaintext logins previously written to `addon_kv["passwords"]` into
    /// `login_credentials`, sealed, and scrubs the plaintext rows from SQLite.
    private func migratePlaintextPasswordsIfNeeded(database: BrowserDatabase) {
        guard !didMigratePlaintextPasswords else { return }
        didMigratePlaintextPasswords = true
        guard let legacyBucket = try? database.loadAddonKV(namespace: "passwords"), !legacyBucket.isEmpty else { return }

        for (key, raw) in legacyBucket {
            guard let password = raw["password"]?.string, !password.isEmpty else {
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
                let sealed = try BrowserSecretBox.seal(password, profileID: profileID)
                try database.migrateLegacyLogin(credential, sealed: sealed, sourceKey: key)
            } catch {
                NSLog("Failed to migrate a legacy password: \(error.localizedDescription)")
            }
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

    /// Runs a write, logging it if it fails. Returns why it failed, or nil.
    @discardableResult
    private func save(_ failureMessage: String, operation: (BrowserDatabase) throws -> Void) -> String? {
        guard let database = databaseIfAvailable() else { return "The profile's database isn't available." }
        do {
            try operation(database)
            return nil
        } catch {
            NSLog("\(failureMessage): \(error.localizedDescription)")
            return error.localizedDescription
        }
    }

    private func saveReturningBool(_ failureMessage: String, operation: (BrowserDatabase) throws -> Void) -> Bool {
        save(failureMessage, operation: operation) == nil
    }

    private static func interruptActiveDownloads(
        _ downloads: [BrowserDownload],
        excluding liveDownloadIDs: Set<UUID>,
        database: BrowserDatabase
    ) throws -> [BrowserDownload] {
        var interruptedToSave: [BrowserDownload] = []
        let updated = downloads.map { download -> BrowserDownload in
            guard download.status == .inProgress,
                  !liveDownloadIDs.contains(download.id) else {
                return download
            }

            var interruptedDownload = download
            interruptedDownload.status = .failed
            interruptedDownload.finishedAt = Date()
            interruptedDownload.errorMessage = "Interrupted. Start the download again from the website."
            interruptedToSave.append(interruptedDownload)
            return interruptedDownload
        }
        if !interruptedToSave.isEmpty {
            try database.saveDownloadsBatch(interruptedToSave)
        }
        return updated
    }
}
