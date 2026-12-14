import Foundation
import SwiftUI
import WebKit

struct BrowserProfile: Codable, Equatable, Identifiable, Sendable {
    static let defaultID = "default"

    let id: String
    var name: String
    var icon: String
    var accentHex: String
    var websiteDataStoreUUID: UUID?
    var createdAt: Date
    var skipEmptyOnboarding: Bool

    var isDefault: Bool { id == Self.defaultID }

    init(
        id: String,
        name: String,
        icon: String,
        accentHex: String,
        websiteDataStoreUUID: UUID?,
        createdAt: Date,
        skipEmptyOnboarding: Bool = false
    ) {
        self.id = id
        self.name = name
        self.icon = icon
        self.accentHex = accentHex
        self.websiteDataStoreUUID = websiteDataStoreUUID
        self.createdAt = createdAt
        self.skipEmptyOnboarding = skipEmptyOnboarding
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, icon, accentHex, websiteDataStoreUUID, createdAt, skipEmptyOnboarding
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        icon = try c.decode(String.self, forKey: .icon)
        accentHex = try c.decode(String.self, forKey: .accentHex)
        websiteDataStoreUUID = try c.decodeIfPresent(UUID.self, forKey: .websiteDataStoreUUID)
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
        skipEmptyOnboarding = try c.decodeIfPresent(Bool.self, forKey: .skipEmptyOnboarding) ?? false
    }

    static let presetIcons: [String] = [
        "person.crop.circle",
        "briefcase",
        "sparkles",
        "graduationcap",
        "hammer",
        "globe",
        "gamecontroller",
        "leaf",
        "flame",
        "bolt",
        "moon.stars",
        "heart",
    ]

    static let presetAccentHexes: [String] = [
        "#3B82F6", // Blue
        "#8B5CF6", // Purple
        "#EC4899", // Pink
        "#F97316", // Orange
        "#10B981", // Emerald
        "#06B6D4", // Cyan
        "#EAB308", // Amber
        "#EF4444", // Red
    ]

    static func makeDefault() -> BrowserProfile {
        BrowserProfile(
            id: defaultID,
            name: "Personal",
            icon: "person.crop.circle",
            accentHex: "#3B82F6",
            websiteDataStoreUUID: UUID(),
            createdAt: Date(),
            skipEmptyOnboarding: false
        )
    }
}

/// Coordinates live browser windows so multi-window sessions, download crash recovery,
/// and profile switches/deletions stay consistent without racing or clobbering state.
@MainActor
final class BrowserWindowCoordinator {
    static let shared = BrowserWindowCoordinator()

    private struct WindowEntry {
        let id: UUID
        let sessionID: String
        weak var browser: BrowserState?
    }

    private var entries: [WindowEntry] = []

    func register(_ browser: BrowserState) -> (registrationID: UUID, sessionID: String) {
        pruneDeadEntries()
        let registrationID = UUID()
        let primaryTaken = entries.contains { $0.sessionID == BrowserDatabase.defaultSessionID }
        let sessionID = primaryTaken
            ? "window-\(UUID().uuidString.lowercased())"
            : BrowserDatabase.defaultSessionID
        entries.append(WindowEntry(id: registrationID, sessionID: sessionID, browser: browser))
        return (registrationID, sessionID)
    }

    /// Removes a closed window. When the primary window closes while others stay open, the oldest
    /// surviving window takes over the primary session so a relaunch restores tabs that were still open.
    @discardableResult
    func unregister(id: UUID) -> BrowserState? {
        let removed = entries.first { $0.id == id }
        entries.removeAll { $0.id == id || $0.browser == nil }
        guard removed?.sessionID == BrowserDatabase.defaultSessionID,
              let index = entries.firstIndex(where: { $0.browser != nil }) else {
            return nil
        }
        let successor = entries[index]
        entries[index] = WindowEntry(id: successor.id, sessionID: BrowserDatabase.defaultSessionID, browser: successor.browser)
        return successor.browser
    }

    /// Every open window's browser.
    var browsers: [BrowserState] {
        entries.compactMap(\.browser)
    }

    var liveSessionIDs: Set<String> {
        pruneDeadEntries()
        return Set(entries.map(\.sessionID))
    }

    func liveDownloadIDs(for profileID: String) -> Set<UUID> {
        pruneDeadEntries()
        var ids = Set<UUID>()
        for entry in entries {
            guard let browser = entry.browser, browser.activeProfileID == profileID else { continue }
            ids.formUnion(browser.activeDownloadIDs)
        }
        return ids
    }

    func hasActiveDownloads(in profileID: String) -> Bool {
        !liveDownloadIDs(for: profileID).isEmpty
    }

    func switchAllWindows(from outgoingProfileID: String, to fallback: BrowserProfile) async {
        pruneDeadEntries()
        let liveBrowsers = entries.compactMap(\.browser).filter { $0.activeProfileID == outgoingProfileID }
        for browser in liveBrowsers {
            await browser.switchProfileAndAwaitFlush(to: fallback)
        }
    }

    private func pruneDeadEntries() {
        entries.removeAll { $0.browser == nil }
    }
}

enum ProfileStoreError: LocalizedError {
    case cannotDeleteDefault
    case profileNotFound
    case manifestReadOnly(String)
    case cleanupFailed(String)

    var errorDescription: String? {
        switch self {
        case .cannotDeleteDefault:
            return "The default Personal profile cannot be deleted."
        case .profileNotFound:
            return "That profile could not be found."
        case .manifestReadOnly(let detail):
            return "profiles.json could not be read safely (\(detail)). Resolve the file before modifying profiles."
        case .cleanupFailed(let detail):
            return detail
        }
    }
}

/// Manages browser profiles with isolated layouts, add-ons, keybinds, SQLite databases,
/// Keychain credentials, and WebKit website data stores (cookies, localStorage, IndexedDB, caches).
///
/// Every profile has an isolated website data store, including the initial profile.
@MainActor
final class ProfileStore: ObservableObject {
    static let shared = ProfileStore()

    @Published private(set) var profiles: [BrowserProfile] = []
    @Published private(set) var activeProfileID: String = BrowserProfile.defaultID
    @Published private(set) var manifestError: String?
    @Published private(set) var isManifestReadOnly = false

    let rootDirectory: URL
    var profilesFileURL: URL { rootDirectory.appendingPathComponent("profiles.json") }
    private var backupFileURL: URL { rootDirectory.appendingPathComponent("profiles.json.bak") }

    private struct PendingDeletion: Codable, Equatable {
        let profileID: String
        let directoryPath: String
        let websiteDataStoreUUID: UUID?
    }

    private struct Manifest: Codable {
        var activeProfileID: String
        var profiles: [BrowserProfile]
        var pendingDeletions: [PendingDeletion]?
    }

    private var pendingDeletions: [PendingDeletion] = []

    init(rootDirectory: URL? = nil) {
        self.rootDirectory = rootDirectory ?? URL.applicationSupportDirectory
            .appendingPathComponent(Bundle.main.bundleIdentifier ?? "com.ryankuah.browser", isDirectory: true)
            .appendingPathComponent("Aria3", isDirectory: true)
        loadOrInitialize()
        if !pendingDeletions.isEmpty {
            Task { [weak self] in
                await self?.retryPendingDeletions()
            }
        }
    }

    var activeProfile: BrowserProfile {
        profiles.first { $0.id == activeProfileID }
            ?? profiles.first
            ?? BrowserProfile.makeDefault()
    }

    var activeDirectory: URL {
        directory(for: activeProfile)
    }

    func directory(for profile: BrowserProfile) -> URL {
        if profile.isDefault {
            return rootDirectory
        }
        return rootDirectory
            .appendingPathComponent("Profiles", isDirectory: true)
            .appendingPathComponent(profile.id, isDirectory: true)
    }

    func databaseURL(for profile: BrowserProfile) -> URL {
        directory(for: profile).appendingPathComponent("browser.sqlite")
    }

    func websiteDataStore(for profile: BrowserProfile) -> WKWebsiteDataStore {
        if let identifier = profile.websiteDataStoreUUID {
            return WKWebsiteDataStore(forIdentifier: identifier)
        }
        return .default()
    }

    func profile(withID id: String) -> BrowserProfile? {
        profiles.first { $0.id == id }
    }

    private func loadOrInitialize() {
        let fm = FileManager.default
        try? fm.createDirectory(at: rootDirectory, withIntermediateDirectories: true)

        guard fm.fileExists(atPath: profilesFileURL.path) else {
            let initial = BrowserProfile.makeDefault()
            profiles = [initial]
            activeProfileID = initial.id
            pendingDeletions = []
            try? persistManifest()
            return
        }

        do {
            let data = try Data(contentsOf: profilesFileURL)
            let manifest = try JSONDecoder().decode(Manifest.self, from: data)
            guard !manifest.profiles.isEmpty else {
                throw NSError(domain: "Aria.ProfileStore", code: 1, userInfo: [
                    NSLocalizedDescriptionKey: "profiles.json contains an empty profile list."
                ])
            }
            applyLoadedManifest(manifest)
            return
        } catch let primaryError {
            // Preserve the unreadable manifest so user data and WebKit UUIDs are never silently destroyed.
            let timestamp = Int(Date().timeIntervalSince1970)
            let corruptCopy = rootDirectory.appendingPathComponent("profiles.corrupt.\(timestamp).json")
            if !fm.fileExists(atPath: corruptCopy.path) {
                try? fm.copyItem(at: profilesFileURL, to: corruptCopy)
            }

            // Attempt automatic recovery from the last-known-good backup.
            if let backupData = try? Data(contentsOf: backupFileURL),
               let recovered = try? JSONDecoder().decode(Manifest.self, from: backupData),
               !recovered.profiles.isEmpty {
                applyLoadedManifest(recovered)
                try? persistManifest()
                manifestError = "profiles.json was unreadable and was recovered from your last backup (corrupt copy preserved at \(corruptCopy.lastPathComponent))."
                isManifestReadOnly = false
                return
            }

            // No valid backup exists: load default in memory without overwriting the unreadable file.
            let initial = BrowserProfile.makeDefault()
            profiles = [initial]
            activeProfileID = initial.id
            pendingDeletions = []
            isManifestReadOnly = true
            manifestError = "profiles.json could not be read (\(primaryError.localizedDescription)). A copy was saved to \(corruptCopy.lastPathComponent). Fix or reset it to manage profiles."
        }
    }

    private func applyLoadedManifest(_ manifest: Manifest) {
        var loaded = manifest.profiles
        if !loaded.contains(where: { $0.isDefault }) {
            loaded.insert(BrowserProfile.makeDefault(), at: 0)
        }
        profiles = loaded
        if loaded.contains(where: { $0.id == manifest.activeProfileID }) {
            activeProfileID = manifest.activeProfileID
        } else {
            activeProfileID = loaded[0].id
        }
        pendingDeletions = manifest.pendingDeletions ?? []
        manifestError = nil
        isManifestReadOnly = false
    }

    /// Explicitly resets an unreadable `profiles.json` after preserving a backup copy.
    func resetCorruptManifest() throws {
        let initial = BrowserProfile.makeDefault()
        profiles = [initial]
        activeProfileID = initial.id
        pendingDeletions = []
        isManifestReadOnly = false
        manifestError = nil
        try persistManifest()
    }

    private func persistManifest() throws {
        if isManifestReadOnly {
            throw ProfileStoreError.manifestReadOnly(manifestError ?? "unreadable manifest")
        }
        let manifest = Manifest(
            activeProfileID: activeProfileID,
            profiles: profiles,
            pendingDeletions: pendingDeletions.isEmpty ? nil : pendingDeletions
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(manifest)
        let fm = FileManager.default
        try fm.createDirectory(at: rootDirectory, withIntermediateDirectories: true)
        try data.write(to: profilesFileURL, options: .atomic)
        // Update last-known-good backup after a successful primary write.
        try? data.write(to: backupFileURL, options: .atomic)
    }

    /// Switches to profile `id` from a menu or a component, first asking whether to cancel the
    /// downloads still running in this one.
    func switchProfileConfirmingDownloads(to id: String) {
        guard !id.isEmpty, id != activeProfileID else { return }
        if BrowserWindowCoordinator.shared.hasActiveDownloads(in: activeProfileID) {
            let alert = NSAlert()
            alert.messageText = "Active Downloads in Progress"
            alert.informativeText = "Switching profiles will cancel in-progress downloads in the current profile."
            alert.alertStyle = .warning
            alert.addButton(withTitle: "Switch Anyway")
            alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        switchProfile(to: id)
    }

    func switchProfile(to id: String) {
        guard id != activeProfileID,
              let target = profiles.first(where: { $0.id == id }) else {
            return
        }
        let targetDir = directory(for: target)
        try? FileManager.default.createDirectory(at: targetDir, withIntermediateDirectories: true)

        for browser in BrowserWindowCoordinator.shared.browsers where browser.activeProfileID == activeProfileID {
            browser.prepareForProfileChange()
        }
        activeProfileID = target.id
        try? persistManifest()

        AddonRuntime.shared.switchProfile(profileID: target.id, directory: targetDir)
        LayoutStore.shared.switchDirectory(to: targetDir)
        KeybindStore.shared.switchDirectory(to: targetDir)
    }

    func setSkipEmptyOnboarding(_ skip: Bool, for profileID: String) {
        guard let index = profiles.firstIndex(where: { $0.id == profileID }),
              profiles[index].skipEmptyOnboarding != skip else {
            return
        }
        profiles[index].skipEmptyOnboarding = skip
        try? persistManifest()
    }

    @discardableResult
    func createProfile(
        name: String,
        icon: String = "person.crop.circle",
        accentHex: String = "#3B82F6",
        copyConfigurationFrom sourceProfile: BrowserProfile? = nil,
        switchToNew: Bool = true,
        prepare: ((URL) throws -> Void)? = nil
    ) throws -> BrowserProfile {
        if isManifestReadOnly {
            throw ProfileStoreError.manifestReadOnly(manifestError ?? "unreadable manifest")
        }

        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedName = trimmed.isEmpty ? "Profile \(profiles.count + 1)" : trimmed
        let profile = BrowserProfile(
            id: UUID().uuidString.lowercased(),
            name: resolvedName,
            icon: icon,
            accentHex: accentHex,
            websiteDataStoreUUID: UUID(),
            createdAt: Date(),
            skipEmptyOnboarding: sourceProfile?.skipEmptyOnboarding ?? false
        )

        let fm = FileManager.default
        let profilesParent = rootDirectory.appendingPathComponent("Profiles", isDirectory: true)
        try fm.createDirectory(at: profilesParent, withIntermediateDirectories: true)

        let stagingDir = profilesParent.appendingPathComponent(".staging-\(profile.id)", isDirectory: true)
        let targetDir = directory(for: profile)
        if fm.fileExists(atPath: stagingDir.path) {
            try? fm.removeItem(at: stagingDir)
        }

        do {
            try fm.createDirectory(at: stagingDir, withIntermediateDirectories: true)
            if let sourceProfile {
                let sourceDir = directory(for: sourceProfile)
                for item in ["ui-config.json", "Addons", "keybinds.json"] {
                    let src = sourceDir.appendingPathComponent(item)
                    let dst = stagingDir.appendingPathComponent(item)
                    if fm.fileExists(atPath: src.path) {
                        try fm.copyItem(at: src, to: dst)
                    }
                }
            }
            if let sourceProfile {
                var settings = AddonStateFile.load(from: directory(for: sourceProfile))
                settings.approvals.removeAll()
                settings.catalogInstalls.removeAll()
                let files = stagingDir.appendingPathComponent("Addons")
                for entry in AddonCatalogStore.shared.catalog?.files ?? [] {
                    guard let data = try? Data(contentsOf: files.appendingPathComponent(entry.name)),
                          data.count == entry.size, AddonCatalogStore.sha256(data) == entry.sha256 else { continue }
                    settings.catalogInstalls[entry.name] = .init(entry)
                }
                try JSONEncoder().encode(settings).write(to: stagingDir.appendingPathComponent(AddonStateFile.fileName))
            }
            try prepare?(stagingDir)
            try fm.moveItem(at: stagingDir, to: targetDir)
        } catch {
            try? fm.removeItem(at: stagingDir)
            try? fm.removeItem(at: targetDir)
            throw error
        }

        profiles.append(profile)
        do {
            try persistManifest()
        } catch {
            profiles.removeAll { $0.id == profile.id }
            try? fm.removeItem(at: targetDir)
            throw error
        }

        if switchToNew {
            switchProfile(to: profile.id)
        }
        return profile
    }

    func updateProfile(id: String, name: String, icon: String, accentHex: String) {
        guard let index = profiles.firstIndex(where: { $0.id == id }) else { return }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            profiles[index].name = trimmed
        }
        profiles[index].icon = icon
        profiles[index].accentHex = accentHex
        try? persistManifest()
    }

    func deleteProfile(id: String) async throws {
        if isManifestReadOnly {
            throw ProfileStoreError.manifestReadOnly(manifestError ?? "unreadable manifest")
        }
        guard let index = profiles.firstIndex(where: { $0.id == id }) else {
            throw ProfileStoreError.profileNotFound
        }
        guard !profiles[index].isDefault, profiles.count > 1 else {
            throw ProfileStoreError.cannotDeleteDefault
        }

        let target = profiles[index]
        let targetDir = directory(for: target)

        let fallback = profiles.first(where: { $0.isDefault })
            ?? profiles.first(where: { $0.id != id })
            ?? BrowserProfile.makeDefault()

        // 1. Switch active profile & await all windows tearing down outgoing tabs/WebViews.
        if activeProfileID == id {
            switchProfile(to: fallback.id)
        }
        await BrowserWindowCoordinator.shared.switchAllWindows(from: id, to: fallback)

        // 2. Close and evict the shared SQLite persistence store for this profile.
        await BrowserPersistenceStoreRegistry.shared.closeAndEvict(profileID: id)

        // 3. Record a retryable pending deletion before removing the profile from the manifest.
        let deletionRecord = PendingDeletion(
            profileID: target.id,
            directoryPath: targetDir.path,
            websiteDataStoreUUID: target.websiteDataStoreUUID
        )
        pendingDeletions.append(deletionRecord)
        profiles.removeAll { $0.id == id }
        try persistManifest()

        // 4. Perform Keychain, filesystem, and WebKit data store cleanup.
        let errors = await executeDeletion(deletionRecord)
        if errors.isEmpty {
            pendingDeletions.removeAll { $0.profileID == target.id }
            try? persistManifest()
        } else {
            throw ProfileStoreError.cleanupFailed(
                "Profile removed from list, but some data could not be deleted yet (will retry automatically on next launch): \(errors.joined(separator: "; "))"
            )
        }
    }

    private func retryPendingDeletions() async {
        guard !pendingDeletions.isEmpty else { return }
        var remaining: [PendingDeletion] = []
        for record in pendingDeletions {
            let errors = await executeDeletion(record)
            if !errors.isEmpty {
                remaining.append(record)
            }
        }
        if remaining != pendingDeletions {
            pendingDeletions = remaining
            try? persistManifest()
        }
    }

    private func executeDeletion(_ record: PendingDeletion) async -> [String] {
        var errors = await Task.detached(priority: .utility) { () -> [String] in
            var backgroundErrors: [String] = []
            BrowserSecretBox.deleteKey(for: record.profileID)

            let fm = FileManager.default
            if fm.fileExists(atPath: record.directoryPath) {
                do {
                    try fm.removeItem(atPath: record.directoryPath)
                } catch {
                    backgroundErrors.append("Files: \(error.localizedDescription)")
                }
            }
            return backgroundErrors
        }.value

        if let storeUUID = record.websiteDataStoreUUID {
            do {
                try await WKWebsiteDataStore.remove(forIdentifier: storeUUID)
            } catch {
                errors.append("Site data: \(error.localizedDescription)")
            }
        }
        return errors
    }
}
