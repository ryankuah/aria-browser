import AppKit
import CoreServices
import WebKit

/// Watches a directory recursively using macOS FSEvents so files added, edited,
/// renamed, or deleted by external editors are detected live.
private final class DirectoryEventWatcher {
    private var stream: FSEventStreamRef?
    private let queue = DispatchQueue(label: "com.aria.browser.components-watcher", qos: .utility)
    private let onChange: @Sendable () -> Void

    init(path: String, onChange: @escaping @Sendable () -> Void) {
        self.onChange = onChange
        start(path: path)
    }

    private func start(path: String) {
        let pathsToWatch = [path] as CFArray
        var context = FSEventStreamContext(
            version: 0,
            info: Unmanaged.passUnretained(self).toOpaque(),
            retain: nil,
            release: nil,
            copyDescription: nil
        )
        let flags = FSEventStreamCreateFlags(
            kFSEventStreamCreateFlagUseCFTypes
                | kFSEventStreamCreateFlagFileEvents
                | kFSEventStreamCreateFlagNoDefer
        )
        guard let stream = FSEventStreamCreate(
            kCFAllocatorDefault,
            { _, info, _, _, _, _ in
                guard let info else { return }
                let watcher = Unmanaged<DirectoryEventWatcher>.fromOpaque(info).takeUnretainedValue()
                watcher.onChange()
            },
            &context,
            pathsToWatch,
            FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
            0.12,
            flags
        ) else {
            return
        }
        FSEventStreamSetDispatchQueue(stream, queue)
        if FSEventStreamStart(stream) {
            self.stream = stream
        } else {
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
        }
    }

    func stop() {
        guard let stream else { return }
        self.stream = nil
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
    }

    deinit {
        stop()
    }
}

/// Reads and writes the layout file and the component files.
@MainActor
final class LayoutStore: ObservableObject {
    static let shared = LayoutStore()
    @Published private(set) var document = LayoutDocument(root: []) {
        didSet {
            documentRevision &+= 1
            invalidateCaches()
        }
    }
    @Published private(set) var userComponents: [ComponentDefinition] = [] {
        didSet {
            sourcesRevision &+= 1
            invalidateCaches()
        }
    }
    /// Each loaded component's source, by component name.
    @Published private(set) var sources: [String: String] = [:] {
        didSet {
            sourcesRevision &+= 1
        }
    }
    @Published private(set) var componentErrors: [String: String] = [:]
    @Published private(set) var fileError: String?
    @Published var migrationNotice: String?
    @Published private(set) var hasConfigReadError = false
    @Published private(set) var hasLoadedComponents = false
    @Published private(set) var directory: URL
    @Published private(set) var isWatchingComponents = false
    /// A new profile shows the feature setup screen until a choice is made there.
    @Published private(set) var needsFeatureSetup = false
    private(set) var documentRevision: UInt64 = 0
    private(set) var sourcesRevision: UInt64 = 0
    private var cachedDefinitionsByName: [String: ComponentDefinition?] = [:]
    private var cachedActiveComponents: [ComponentDefinition]?
    private var cachedActiveDefinitions: [ComponentDefinition]?

    private func invalidateCaches() {
        cachedDefinitionsByName.removeAll(keepingCapacity: true)
        cachedActiveComponents = nil
        cachedActiveDefinitions = nil
    }

    /// Starting layouts setup offers, from `PanelDefaults/Styles/styles.json`.
    let styles: [LayoutStyle]
    private let defaults: URL?
    var configURL: URL { directory.appendingPathComponent("ui-config.json") }
    private var legacyPageContentURL: URL { directory.appendingPathComponent(PageContentLayout.legacyFileName) }
    /// Unified per-profile directory holding both UI component files (`defineComponent`) and service add-ons (`defineAddon`).
    var addonsURL: URL { directory.appendingPathComponent("Addons", isDirectory: true) }
    /// Legacy alias for `addonsURL`.
    var componentsURL: URL { addonsURL }
    private var legacyComponentsURL: URL { directory.appendingPathComponent("Components", isDirectory: true) }
    private var diskWriteTask: Task<Void, Never>?
    private var fileSources: [String: String] = [:]
    private var unreadableFiles: [String] = []
    private var componentTask: Task<Void, Never>?
    private var componentsWatcher: DirectoryEventWatcher?
    private var watcherDebounceTask: Task<Void, Never>?

    init(directory: URL? = nil, defaults: URL? = Bundle.main.url(forResource: "PanelDefaults", withExtension: nil)) {
        self.defaults = defaults
        styles = defaults
            .flatMap { try? Data(contentsOf: $0.appendingPathComponent("Styles/styles.json")) }
            .flatMap { try? JSONDecoder().decode(LayoutStyleManifest.self, from: $0) }?.styles ?? []
        self.directory = directory ?? ProfileStore.shared.activeDirectory
        loadCurrentDirectory()
    }

    func switchDirectory(to newDirectory: URL) {
        guard newDirectory != directory else { return }
        flushPendingSave()
        stopWatchingComponents()
        componentTask?.cancel()
        componentTask = nil
        fileSources = [:]
        unreadableFiles = []
        userComponents = []
        sources = [:]
        componentErrors = [:]
        fileError = nil
        migrationNotice = nil
        hasConfigReadError = false
        hasLoadedComponents = false
        directory = newDirectory
        loadCurrentDirectory()
    }

    private func startWatchingComponents() {
        stopWatchingComponents()
        try? FileManager.default.createDirectory(at: componentsURL, withIntermediateDirectories: true)
        let path = componentsURL.path
        componentsWatcher = DirectoryEventWatcher(path: path) { [weak self] in
            Task { @MainActor [weak self] in
                self?.scheduleWatchedReload()
            }
        }
        isWatchingComponents = componentsWatcher != nil
    }

    private func stopWatchingComponents() {
        watcherDebounceTask?.cancel()
        watcherDebounceTask = nil
        componentsWatcher?.stop()
        componentsWatcher = nil
        isWatchingComponents = false
    }

    private func scheduleWatchedReload() {
        watcherDebounceTask?.cancel()
        watcherDebounceTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(160))
            guard !Task.isCancelled, let self else { return }
            self.reloadComponents()
        }
    }

    /// One-time non-destructive migration of legacy `Components/` into the unified `Addons/` folder.
    /// Existing files are never overwritten.
    private func migrateComponentsFolderIfNeeded() throws {
        let fm = FileManager.default
        let legacyExists = fm.fileExists(atPath: legacyComponentsURL.path)
        let addonsExists = fm.fileExists(atPath: addonsURL.path)
        if legacyExists && !addonsExists {
            try fm.moveItem(at: legacyComponentsURL, to: addonsURL)
        } else if legacyExists && addonsExists {
            let items = (try? fm.contentsOfDirectory(at: legacyComponentsURL, includingPropertiesForKeys: nil)) ?? []
            for item in items {
                let dst = addonsURL.appendingPathComponent(item.lastPathComponent)
                if !fm.fileExists(atPath: dst.path) {
                    try? fm.copyItem(at: item, to: dst)
                }
            }
        }
        try fm.createDirectory(at: addonsURL, withIntermediateDirectories: true)
    }

    /// Once per profile, for one upgraded from a version that shipped the basic controls and the core
    /// components as files: unedited copies of Button, Text, Field, Picker and Divider move to a backup
    /// folder so the native controls draw instead, as does PageAccent (Aria now follows the system's
    /// appearance), and unedited copies of files that are now in the catalog are recorded as installed
    /// from it, so updates show for them. Edited files stay as they are.
    private func adoptPreviouslyBundledFiles() {
        guard !AddonRuntime.shared.stateFile.adoptedBundledFiles else { return }
        let fm = FileManager.default
        let retire = Set(NativeControls.definitions.map { "\($0.type).js" }).union(["PageAccent.js"])
        var retired: [String] = []
        var adopted: [String: AddonCatalogInstall] = [:]
        for (file, known) in AddonCatalogStore.previouslyBundled {
            let url = addonsURL.appendingPathComponent(file)
            guard let data = try? Data(contentsOf: url) else { continue }
            let hash = AddonCatalogStore.sha256(data)
            guard known.contains(hash) else { continue }
            if retire.contains(file) {
                retired.append(file)
            } else if AddonRuntime.shared.stateFile.catalogInstalls[file] == nil {
                adopted[file] = AddonCatalogInstall(sha256: hash, version: "1.0.0", installedAt: Date())
            }
        }
        if !retired.isEmpty {
            let backup = directory.appendingPathComponent("Addons.backup.\(Int(Date().timeIntervalSince1970))", isDirectory: true)
            try? fm.createDirectory(at: backup, withIntermediateDirectories: true)
            for file in retired.sorted() {
                try? fm.moveItem(at: addonsURL.appendingPathComponent(file), to: backup.appendingPathComponent(file))
            }
            migrationNotice = "Aria no longer needs \(retired.sorted().joined(separator: ", ")): it draws the basic controls itself and follows the system’s appearance. The unedited copies were moved to \(backup.lastPathComponent)."
        }
        AddonRuntime.shared.updateState { state in
            state.catalogInstalls.merge(adopted) { current, _ in current }
            state.adoptedBundledFiles = true
        }
    }

    /// Reads the profile's layout. A new profile, or one whose layout is from another version,
    /// starts from the standard layout; saving backs up the file it replaces.
    private func loadCurrentDirectory() {
        do {
            guard let defaults else { throw CocoaError(.fileNoSuchFile) }
            guard let style = styles.first else { throw CocoaError(.fileNoSuchFile) }
            document = try template(for: style)
            try migrateComponentsFolderIfNeeded()
            if let types = try? Data(contentsOf: defaults.appendingPathComponent("aria.d.ts")) {
                try? types.write(to: directory.appendingPathComponent("aria.d.ts"), options: .atomic)
            }
            switch Self.storedConfig(at: configURL) {
            case .version(LayoutDocument.currentVersion):
                document = try LayoutDocument.read(from: configURL)
            case .version(let stored) where LayoutDocument.migratableVersions.contains(stored):
                try migrate(from: stored)
            case .version(let stored):
                // A layout from another version of Aria: start over, keeping the old files as backups.
                let fm = FileManager.default
                let stamp = Int(Date().timeIntervalSince1970)
                let backup = directory.appendingPathComponent("Addons.backup.\(stamp)")
                if !fm.fileExists(atPath: backup.path) { try fm.moveItem(at: addonsURL, to: backup) }
                try fm.createDirectory(at: addonsURL, withIntermediateDirectories: true)
                // Its add-ons went with the backup, so setup asks for features again.
                AddonRuntime.shared.updateState { $0.featureSetupPending = true; $0.selectedFeatures = nil }
                try save(try fallbackLayout(), allowOverwriteAfterBackup: true)
                migrationNotice = "Layout v\(stored) wasn’t compatible with v\(LayoutDocument.currentVersion). Your previous layout and Addons were backed up to \(backup.lastPathComponent)."
            case .missing:
                // A new profile: the native controls draw its layout until setup asks which features it should have.
                AddonRuntime.shared.updateState { $0.featureSetupPending = true; $0.adoptedBundledFiles = true }
                try save(try fallbackLayout(), allowOverwriteAfterBackup: true)
            case .unreadable(let message):
                fileError = message
                hasConfigReadError = true
            }
            adoptPreviouslyBundledFiles()
        } catch {
            fileError = error.localizedDescription
            hasConfigReadError = true
        }
        needsFeatureSetup = AddonRuntime.shared.stateFile.featureSetupPending
        reloadComponents()
        startWatchingComponents()
        retryPendingCatalogFiles()
    }

    /// Brings a layout from an earlier version forward without ever overwriting existing user add-on files.
    /// Legacy `page-content.json` panels are folded directly into `WebView.children` in `ui-config.json`.
    private func migrate(from storedVersion: Int) throws {
        let fm = FileManager.default
        let stamp = Int(Date().timeIntervalSince1970)
        let legacyPage = Self.readLegacyPageContent(at: legacyPageContentURL)
        guard let old = try? JSONDecoder().decode(LayoutDocument.self, from: Data(contentsOf: configURL)),
              let migrated = old.migrated(pageContent: legacyPage), (try? migrated.validate()) != nil else {
            // Couldn't be brought forward: start over, keeping the old files as backups.
            let backup = directory.appendingPathComponent("Addons.backup.\(stamp)")
            if !fm.fileExists(atPath: backup.path) { try fm.moveItem(at: addonsURL, to: backup) }
            try fm.createDirectory(at: addonsURL, withIntermediateDirectories: true)
            AddonRuntime.shared.updateState { $0.featureSetupPending = true; $0.selectedFeatures = nil }
            try save(try fallbackLayout(), allowOverwriteAfterBackup: true)
            migrationNotice = "Layout v\(storedVersion) couldn’t be migrated automatically and was reset to the default layout. Backups were saved in \(backup.lastPathComponent)."
            return
        }
        try save(migrated, allowOverwriteAfterBackup: true)
    }

    /// Reads a legacy `page-content.json` once during migration to v16.
    private static func readLegacyPageContent(at url: URL) -> LayoutDocument? {
        guard let data = try? Data(contentsOf: url),
              let document = try? JSONDecoder().decode(LayoutDocument.self, from: data),
              !document.root.isEmpty else { return nil }
        return document
    }

    /// A style's template, with every feature it can place.
    func template(for style: LayoutStyle) throws -> LayoutDocument {
        guard let defaults else { throw CocoaError(.fileNoSuchFile) }
        return try LayoutDocument.read(from: defaults.appendingPathComponent("Styles").appendingPathComponent(style.layout))
    }

    /// A style's layout with only `features` placed.
    func layout(style: LayoutStyle, features: Set<String>) throws -> LayoutDocument {
        let composed = LayoutComposer.compose(try template(for: style), style: style, features: features)
        try composed.validate()
        return composed
    }

    /// The layout used when there's nothing to keep: the profile's style and features.
    func fallbackLayout() throws -> LayoutDocument {
        guard let style = styles.first(where: { $0.id == currentStyleID }) ?? styles.first else {
            throw CocoaError(.fileNoSuchFile)
        }
        return try layout(style: style, features: Set(currentFeatures))
    }

    /// The features the profile has: what setup recorded or, for a profile set up before features
    /// existed, the ones whose files are installed or whose controls its layout places.
    var currentFeatures: [String] {
        if let selected = AddonRuntime.shared.stateFile.selectedFeatures { return selected }
        let installed = Set(AddonCatalogStore.shared.installedFeatureIDs(in: addonsURL))
        let placed = Set(styles.flatMap { style in
            style.features.filter { $0.value.contains { document.node($0) != nil } }.map(\.key)
        })
        let ids = AddonCatalogStore.shared.catalog?.features.map(\.id) ?? Array(installed.union(placed)).sorted()
        return ids.filter { installed.contains($0) || placed.contains($0) }
    }

    /// The profile's layout style: what setup recorded, or the style whose template shares the most
    /// node ids with the current layout.
    var currentStyleID: String? {
        if let recorded = AddonRuntime.shared.stateFile.layoutStyle, styles.contains(where: { $0.id == recorded }) {
            return recorded
        }
        let ids = Set(document.allNodes.map(\.id))
        let scored = styles.map { style in
            (style.id, (try? template(for: style)).map { Set($0.allNodes.map(\.id)).intersection(ids).count } ?? 0)
        }
        return scored.max { $0.1 < $1.1 }.map(\.0) ?? styles.first?.id
    }

    /// Creates a timestamped backup of `ui-config.json` if it exists on disk.
    @discardableResult
    func backupConfigIfPresent() -> URL? {
        let fm = FileManager.default
        guard fm.fileExists(atPath: configURL.path) else { return nil }
        let backup = directory.appendingPathComponent("ui-config.backup.\(Int(Date().timeIntervalSince1970)).json")
        let target = fm.fileExists(atPath: backup.path) ? backup.appendingPathExtension(UUID().uuidString) : backup
        do {
            try fm.copyItem(at: configURL, to: target)
            return target
        } catch {
            return nil
        }
    }

    /// Sets the profile up with `features` in `styleID`'s layout and saves it, backing up the old one.
    /// Returns the files that couldn't be downloaded; the layout is applied either way.
    @discardableResult
    func applyFeatureSetup(features: [String], styleID: String) async throws -> [String: String] {
        let (layout, failures) = try await prepareFeatureSetup(features: features, styleID: styleID)
        if document != layout { backupConfigIfPresent() }
        try save(layout, allowOverwriteAfterBackup: true)
        reloadComponents()
        return failures
    }

    /// Downloads the features' add-ons from the catalog, records the choice, and returns `styleID`'s
    /// layout with those features placed, for the caller to save. Page overlays in `keepingPagePanelsFrom`
    /// are kept unless they belong to a feature that wasn't chosen. Files that couldn't be downloaded
    /// are remembered and retried later.
    func prepareFeatureSetup(features: [String], styleID: String, keepingPagePanelsFrom current: LayoutDocument? = nil)
        async throws -> (layout: LayoutDocument, failures: [String: String]) {
        guard let style = styles.first(where: { $0.id == styleID }) else { throw CocoaError(.fileNoSuchFile) }
        let chosen = Set(features)
        var layout = try layout(style: style, features: chosen)
        if let current, let web = layout.webView, !current.pagePanels.isEmpty {
            // Keep the current overlays (they may be customized), minus unchosen features' ones, and add
            // the template's overlays for newly chosen features unless one showing the same thing is kept.
            let dropped = Set(style.features.filter { !chosen.contains($0.key) }.flatMap(\.value))
            var panels = current.pagePanels.filter { !dropped.contains($0.id) }
            func sources(_ panel: LayoutNode) -> Set<ListSource> {
                Set(panel.flattened.filter(\.isList).map(\.listSettings.source).filter(\.isPageContent))
            }
            for panel in layout.pagePanels where !panels.contains(where: { $0.id == panel.id }) {
                let kept = panels.reduce(into: Set<ListSource>()) { $0.formUnion(sources($1)) }
                if sources(panel).isDisjoint(with: kept) { panels.append(panel) }
            }
            var candidate = layout
            candidate.update(web.id) { $0.children = panels }
            if (try? candidate.validate()) != nil { layout = candidate }
        }

        let directory = directory
        let catalog = AddonCatalogStore.shared
        await catalog.refreshIfStale()
        let failures = await catalog.install(catalog.files(for: features), into: addonsURL)
        // The profile may have changed while downloading; don't record the choice on another one.
        guard self.directory == directory else { throw CancellationError() }

        AddonRuntime.shared.updateState { state in
            state.selectedFeatures = features
            state.layoutStyle = style.id
            state.featureSetupPending = false
            state.pendingCatalogFiles = Array(Set(state.pendingCatalogFiles).union(failures.keys)).sorted()
        }
        needsFeatureSetup = false
        if !failures.isEmpty {
            migrationNotice = "Aria couldn’t download \(failures.keys.sorted().joined(separator: ", ")). The layout is ready; retry from Settings → Add-ons. (\(failures.values.first ?? ""))"
        }
        return (layout, failures)
    }

    /// Closes the setup screen without choosing features, keeping the layout as it is.
    func skipFeatureSetup() {
        AddonRuntime.shared.updateState { state in
            state.featureSetupPending = false
            if state.selectedFeatures == nil { state.selectedFeatures = [] }
        }
        needsFeatureSetup = false
    }

    /// Retries catalog files a previous setup couldn't download.
    func retryPendingCatalogFiles() {
        guard !AddonRuntime.shared.stateFile.pendingCatalogFiles.isEmpty else { return }
        let directory = directory
        let addonsURL = addonsURL
        Task { [weak self] in
            // The profile may switch before this runs; its pending files belong to this one.
            guard let self, self.directory == directory else { return }
            let failures = await AddonCatalogStore.shared.installPending(into: addonsURL)
            guard self.directory == directory else { return }
            self.reloadComponents()
            if failures.isEmpty, self.migrationNotice?.hasPrefix("Aria couldn’t download") == true { self.migrationNotice = nil }
        }
    }

    /// Recovery path: backs up the current config and restores the profile's default layout.
    func resetToDefaultLayout() throws {
        let layout = try fallbackLayout()
        if document != layout { backupConfigIfPresent() }
        try save(layout, allowOverwriteAfterBackup: true)
        reloadComponents()
    }

    /// Moves a component file to the Trash and reloads the component catalog.
    func removeComponentFile(named fileName: String) throws {
        let target = componentsURL.appendingPathComponent(fileName)
        guard FileManager.default.fileExists(atPath: target.path) else { return }
        try FileManager.default.trashItem(at: target, resultingItemURL: nil)
        reloadComponents()
    }

    private enum StoredConfig {
        case missing
        case version(Int)
        case unreadable(String)

        /// Unreadable or from another version, so saving mustn't overwrite it.
        var isProtected: Bool {
            switch self {
            case .missing: false
            case .unreadable: true
            case .version(let version): version != LayoutDocument.currentVersion
            }
        }
    }

    private static func storedConfig(at url: URL) -> StoredConfig {
        guard FileManager.default.fileExists(atPath: url.path) else { return .missing }
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            return .unreadable(error.localizedDescription)
        }
        struct VersionProbe: Decodable { var version: Int }
        do {
            return .version(try JSONDecoder().decode(VersionProbe.self, from: data).version)
        } catch {
            return .unreadable("Couldn’t read ui-config.json (\(error.localizedDescription)).")
        }
    }

    /// Retries reading `ui-config.json` after a previous read error, without overwriting or migrating.
    func reloadConfigIfErrored() {
        guard fileError != nil || hasConfigReadError else { return }
        switch Self.storedConfig(at: configURL) {
        case .missing:
            fileError = nil
            hasConfigReadError = false
        case .unreadable(let message):
            fileError = message
            hasConfigReadError = true
        case .version(let stored) where stored != LayoutDocument.currentVersion:
            fileError = "ui-config.json is from another version of Aria (v\(stored)). Relaunch Aria to replace it."
            hasConfigReadError = true
        case .version:
            do {
                document = try LayoutDocument.read(from: configURL)
                fileError = nil
                hasConfigReadError = false
            } catch {
                fileError = error.localizedDescription
                hasConfigReadError = true
            }
        }
    }

    private static let protectedConfigMessage = "ui-config.json couldn’t be read or uses a different version, so Aria didn’t overwrite it. Fix the file or choose Back Up & Replace."

    func save(_ edited: LayoutDocument, allowOverwriteAfterBackup: Bool = false, debounceDisk: Bool = false) throws {
        try edited.validate()
        let needsImmediateDiskCheck = !debounceDisk || hasConfigReadError || allowOverwriteAfterBackup
        if needsImmediateDiskCheck {
            if hasConfigReadError || Self.storedConfig(at: configURL).isProtected {
                guard allowOverwriteAfterBackup else {
                    fileError = Self.protectedConfigMessage
                    hasConfigReadError = true
                    throw NSError(domain: "Aria.LayoutStore", code: 10, userInfo: [NSLocalizedDescriptionKey: Self.protectedConfigMessage])
                }
                guard backupConfigIfPresent() != nil || !FileManager.default.fileExists(atPath: configURL.path) else {
                    throw CocoaError(.fileWriteUnknown)
                }
            }
        }
        diskWriteTask?.cancel()
        diskWriteTask = nil
        document = edited
        fileError = nil
        hasConfigReadError = false
        if debounceDisk {
            let targetURL = configURL
            diskWriteTask = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(250))
                guard !Task.isCancelled, let self, self.configURL == targetURL else { return }
                guard !Self.storedConfig(at: targetURL).isProtected else {
                    self.fileError = Self.protectedConfigMessage
                    self.hasConfigReadError = true
                    return
                }
                do {
                    try self.writeDocumentToDisk(self.document, at: targetURL)
                } catch {
                    self.fileError = error.localizedDescription
                }
            }
        } else {
            try writeDocumentToDisk(edited, at: configURL)
        }
    }

    func flushPendingSave() {
        guard diskWriteTask != nil else { return }
        diskWriteTask?.cancel()
        diskWriteTask = nil
        guard !hasConfigReadError else { return }
        try? writeDocumentToDisk(document, at: configURL)
    }

    private func writeDocumentToDisk(_ edited: LayoutDocument, at url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(edited).write(to: url, options: .atomic)
    }

    /// What a name opens: a component, something built in, or a panel ("panel:<id>") placed in the layout.
    func definition(for name: String) -> ComponentDefinition? {
        if let cached = cachedDefinitionsByName[name] {
            return cached
        }
        let resolved = Self.definition(for: name, in: document, components: userComponents)
        cachedDefinitionsByName[name] = resolved
        return resolved
    }

    /// Looks a name up in `document`, so the editor can find the panels in its draft.
    nonisolated static func definition(for name: String, in document: LayoutDocument,
                           components: [ComponentDefinition]) -> ComponentDefinition? {
        // A row's copy of a component inside a list item is that component.
        if name.contains("@") { return definition(for: LayoutDocument.rowBase(name), in: document, components: components) }
        switch name {
        case LayoutDocument.webViewType: return ComponentCatalog.webView
        case LayoutDocument.trafficLightsType: return ComponentCatalog.trafficLights
        case LayoutDocument.panelType: return ComponentCatalog.panelTemplate
        case LayoutDocument.listType: return ComponentCatalog.listTemplate
        case LayoutDocument.itemType: return ComponentCatalog.item
        case LayoutDocument.sectionType: return ComponentCatalog.section
        default:
            if let part = ComponentCatalog.itemParts[name] { return part }
            if name.hasPrefix(LayoutDocument.listPrefix) {
                let rest = String(name.dropFirst(LayoutDocument.listPrefix.count))
                if let source = ListSource(rawValue: rest), source != .component { return ComponentCatalog.list(source) }
                return components.first { $0.type == rest && $0.provider != nil }.map { ComponentCatalog.list(provider: $0) }
            }
            if let id = LayoutDocument.panelID(name) {
                guard let owner = document.node(id), owner.isPanel else { return nil }
                return ComponentCatalog.panel(owner)
            }
            if let instance = LayoutDocument.instance(name) {
                guard let node = document.node(instance.id),
                      let base = components.first(where: { $0.type == instance.type }) else { return nil }
                // A provider runs once for each list showing it, as "<Provider>#<list id>".
                if node.isList, node.listSettings.provider == instance.type, base.provider != nil {
                    var definition = base
                    definition.type = name
                    definition.baseType = base.type
                    return definition
                }
                guard node.isInstance, node.type == instance.type else { return nil }
                return ComponentCatalog.instance(base, node: node)
            }
            return components.first { $0.type == name }
        }
    }

    /// Each placement of an instanced component, as something with its own name.
    nonisolated static func instances(in document: LayoutDocument, components: [ComponentDefinition]) -> [ComponentDefinition] {
        document.allNodes.filter(\.isInstance).compactMap { definition(for: $0.name, in: document, components: components) }
    }

    /// Sources to render, by name: each component file, and each instance under its own name.
    /// An instanced component renders only as its instances, and a provider only for each list showing it.
    nonisolated static func renderSources(_ sources: [String: String], in document: LayoutDocument,
                                          components: [ComponentDefinition]) -> [String: String] {
        let instanced = Set(components.filter { $0.instanced || $0.provider != nil }.map(\.type))
        var result = sources.filter { !instanced.contains($0.key) }
        let inRows = rowComponentIDs(in: document)
        for node in document.allNodes where node.isInstance && !inRows.contains(node.id) {
            if let source = sources[node.type] { result[node.name] = source }
        }
        for (list, provider) in providedLists(in: document, components: components) {
            if let source = sources[provider.type] { result[providerName(of: list)] = source }
        }
        return result
    }

    /// Lists placed showing what a component provides, with that component.
    nonisolated static func providedLists(in document: LayoutDocument,
                                          components: [ComponentDefinition]) -> [(list: LayoutNode, provider: ComponentDefinition)] {
        document.allNodes.compactMap { node in
            guard node.isList, node.listSettings.source == .component, let name = node.listSettings.provider,
                  let provider = components.first(where: { $0.type == name && $0.provider != nil }) else { return nil }
            return (node, provider)
        }
    }

    /// The name a list's provider runs under for that list: "<Provider>#<list id>".
    nonisolated static func providerName(of list: LayoutNode) -> String {
        LayoutDocument.instanceName(list.listSettings.provider ?? "", list.id)
    }

    /// Components placed inside list items. They render only as each row's copy.
    nonisolated static func rowComponentIDs(in document: LayoutDocument) -> Set<String> {
        Set(document.allNodes.filter(\.isItem).flatMap(\.children).filter { !$0.isItemPart }.map(\.id))
    }

    /// Adds a copy of each component inside a list item for every row the list shows, named
    /// "<name>@<row id>", with the row as `state.item`. `rows` gives what a list shows.
    nonisolated static func addRows(to input: inout RenderInput, sources: [String: String], in document: LayoutDocument,
                                    components: [ComponentDefinition], rows: (LayoutNode) -> [AnyJSON]) {
        let byType = Dictionary(components.map { ($0.type, $0) }) { first, _ in first }
        for list in document.allNodes where list.isList {
            let items = list.children.filter(\.isItem)
            guard items.contains(where: { $0.children.contains { !$0.isItemPart } }) else { continue }
            for data in rows(list) {
                guard let id = data["id"]?.string, let item = list.item(for: data) else { continue }
                for child in item.children where !child.isItemPart {
                    guard let source = sources[child.type], let base = byType[child.type] else { continue }
                    let name = LayoutDocument.rowName(child.name, id)
                    input.sources[name] = source
                    input.props[name] = base.resolved(child.isInstance ? child.props ?? [:] : document.props(of: child.type))
                    input.rows[name] = data
                }
            }
        }
    }

    /// Prop values with defaults filled in, by name, for everything `renderSources` renders.
    nonisolated static func renderProps(in document: LayoutDocument, components: [ComponentDefinition]) -> [String: [String: JSONValue]] {
        var result: [String: [String: JSONValue]] = [:]
        for definition in components where !definition.instanced {
            result[definition.type] = definition.resolved(document.props(of: definition.type))
        }
        let byType = Dictionary(components.map { ($0.type, $0) }) { first, _ in first }
        let inRows = rowComponentIDs(in: document)
        for node in document.allNodes where node.isInstance && !inRows.contains(node.id) {
            if let base = byType[node.type] { result[node.name] = base.resolved(node.props ?? [:]) }
        }
        // A provider's settings for one list sit on that list.
        for (list, provider) in providedLists(in: document, components: components) {
            result[providerName(of: list)] = provider.resolved(list.props ?? [:])
        }
        return result
    }

    /// What each provided list's provider reads from the inputs, by its name for them, by the name it runs under.
    nonisolated static func providerInputs(in document: LayoutDocument, components: [ComponentDefinition],
                                           value: (String) -> String) -> [String: [String: AnyJSON]] {
        var result: [String: [String: AnyJSON]] = [:]
        for (list, provider) in providedLists(in: document, components: components) {
            guard let spec = provider.provider else { continue }
            result[providerName(of: list)] = Dictionary(uniqueKeysWithValues: spec.inputs.map { input in
                (input.name, AnyJSON(value(spec.input(input.name, in: list.listSettings))))
            })
        }
        return result
    }

    /// The size a node takes when nothing pins two opposite edges.
    func natural(_ node: LayoutNode) -> CGSize {
        definition(for: node.name)?.natural(node.role) ?? CGSize(width: 240, height: 200)
    }

    /// Whether a component is currently active in the browser. Placed components are only active
    /// while placed as a view in the layout; overlays, pages, and headless components are active
    /// whenever installed.
    func isActive(_ definition: ComponentDefinition) -> Bool {
        switch definition.opensAs {
        case .placed:
            document.allNodes.contains { $0.role == .view && $0.name == definition.type }
        case .overlay, .page, .nowhere:
            true
        }
    }

    /// Installed component files that are active, and each placed instance.
    var activeComponents: [ComponentDefinition] {
        if let cachedActiveComponents { return cachedActiveComponents }
        let computed = userComponents.filter { !$0.instanced && isActive($0) } + instanceDefinitions
        cachedActiveComponents = computed
        return computed
    }

    /// Each placement of an instanced component.
    var instanceDefinitions: [ComponentDefinition] {
        Self.instances(in: document, components: userComponents)
    }

    /// Placed panels, as things that open and close.
    var panelDefinitions: [ComponentDefinition] {
        document.panels.compactMap { definition(for: $0.panelKey) }
    }

    /// Everything that can open, close or take keys right now: active components and placed panels.
    var activeDefinitions: [ComponentDefinition] {
        if let cachedActiveDefinitions { return cachedActiveDefinitions }
        let computed = activeComponents + panelDefinitions
        cachedActiveDefinitions = computed
        return computed
    }

    /// Placed components that declare `role` (e.g. `"address"`, `"find"`, `"input"`, `"downloads"`),
    /// evaluated via their component definition's `roles` rules rather than hardcoded component names.
    func nodes(withRole role: String) -> [LayoutNode] {
        document.allNodes.filter { node in
            guard node.role == .view, !LayoutDocument.builtInTypes.contains(node.type),
                  let def = userComponents.first(where: { $0.type == node.type }) else { return false }
            let props = node.props ?? document.props(of: node.type)
            return def.hasRole(role, props: props)
        }
    }

    /// Lists placed showing `source`.
    func lists(of source: ListSource) -> [LayoutNode] {
        document.allNodes.filter { $0.isList && $0.listSettings.source == source }
    }

    /// Lists placed that go by `name`, like "list:Suggestions".
    func lists(named name: String) -> [LayoutNode] {
        document.allNodes.filter { $0.isList && $0.listSettings.name == name }
    }

    /// Whether something in the layout answers a command that only components answer: a component
    /// that handles it, or a field or list Aria opens for it.
    func canAnswer(_ command: String) -> Bool {
        if activeComponents.contains(where: { $0.handles[command] != nil }) { return true }
        switch command {
        case "editAddress": return !nodes(withRole: "address").isEmpty
        case "find": return !nodes(withRole: "find").isEmpty
        case "downloads": return !nodes(withRole: "downloads").isEmpty || !lists(of: .downloads).isEmpty
        default: return false
        }
    }

    var activePageScripts: [ComponentPageScript] {
        activeComponents.flatMap(\.pageScripts).filter(\.isRunnable)
    }

    /// Rereads all add-on files (UI components and service add-ons) from the unified `Addons/` folder.
    func reloadComponents() {
        let loaded: (files: [String: String], unreadable: [String])
        do {
            loaded = try Self.readFiles(in: addonsURL)
        } catch {
            componentErrors = ["Addons": error.localizedDescription]
            hasLoadedComponents = true
            return
        }
        guard loaded.files != fileSources || loaded.unreadable != unreadableFiles || componentTask == nil else {
            hasLoadedComponents = true
            return
        }
        fileSources = loaded.files
        unreadableFiles = loaded.unreadable

        // Partition `defineAddon(...)` service add-ons from `defineComponent(...)` UI components.
        var serviceSources: [AddonSourceFile] = []
        var componentFiles: [String: String] = [:]
        for (fileName, source) in loaded.files.sorted(by: { $0.key < $1.key }) {
            let url = addonsURL.appendingPathComponent(fileName)
            switch AddonRuntime.classifyFile(source: source, fileName: fileName, sourceURL: url, isBundled: false) {
            case .addon, .addonError:
                serviceSources.append(AddonSourceFile(fileName: fileName, source: source, sourceURL: url, isBundled: false))
            case .component:
                componentFiles[fileName] = source
            }
        }
        AddonRuntime.shared.reload(with: serviceSources)

        componentTask?.cancel()
        if componentFiles.isEmpty {
            (userComponents, sources) = Self.addingNativeControls(to: [], sources: [:])
            componentErrors = Dictionary(uniqueKeysWithValues: loaded.unreadable.map { ($0, "Can’t be read as UTF-8 text.") })
            BrowserInternalPage.registerComponentPages([])
            hasLoadedComponents = true
            return
        }
        componentTask = Task { [weak self, files = componentFiles, unreadable = loaded.unreadable, directory = addonsURL] in
            let results = await ScriptSandbox.shared.describeComponents(files)
            guard !Task.isCancelled, let self else { return }
            var definitions: [ComponentDefinition] = []
            var sources: [String: String] = [:]
            var errors = Dictionary(uniqueKeysWithValues: unreadable.map { ($0, "Can’t be read as UTF-8 text.") })
            for (file, result) in results.sorted(by: { $0.key < $1.key }) {
                do {
                    let spec = try JSONDecoder().decode(ComponentCatalog.UserSpec.self, from: Data(try result.get().utf8))
                    let definition = try ComponentCatalog.definition(from: spec, source: directory.appendingPathComponent(file))
                    if definitions.contains(where: { $0.type == definition.type }) {
                        throw NSError(domain: "Aria.Components", code: 2,
                                      userInfo: [NSLocalizedDescriptionKey: "Another file already defines \(definition.type)."])
                    }
                    if definition.opensAs == .page,
                       definitions.contains(where: { $0.opensAs == .page && $0.pageRoute == definition.pageRoute }) {
                        throw NSError(domain: "Aria.Components", code: 4,
                                      userInfo: [NSLocalizedDescriptionKey: "Another page component already uses browser://\(definition.pageRoute)."])
                    }
                    definitions.append(definition)
                    sources[definition.type] = files[file]
                } catch let error as DecodingError {
                    errors[file] = "The file describes something Aria doesn’t understand (\(Self.describe(error)))."
                } catch {
                    errors[file] = error.localizedDescription
                }
            }
            (self.userComponents, self.sources) = Self.addingNativeControls(to: definitions, sources: sources)
            self.componentErrors = errors
            BrowserInternalPage.registerComponentPages(definitions)
            self.hasLoadedComponents = true
        }
    }

    /// The native controls a component file doesn't replace, added to the loaded components. A file
    /// defining a component with a native control's name draws it instead.
    static func addingNativeControls(to definitions: [ComponentDefinition], sources: [String: String])
        -> ([ComponentDefinition], [String: String]) {
        var definitions = definitions
        var sources = sources
        for native in NativeControls.definitions where !definitions.contains(where: { $0.type == native.type }) {
            definitions.append(native)
            sources[native.type] = NativeControls.source(for: native.type)
        }
        return (definitions, sources)
    }

    private static func describe(_ error: DecodingError) -> String {
        switch error {
        case .keyNotFound(let key, let context): "missing \((context.codingPath + [key]).map(\.stringValue).joined(separator: "."))"
        case .typeMismatch(_, let context), .valueNotFound(_, let context), .dataCorrupted(let context):
            "wrong value at \(context.codingPath.map(\.stringValue).joined(separator: "."))"
        @unknown default: "invalid"
        }
    }

    static func readFiles(in folder: URL) throws -> (files: [String: String], unreadable: [String]) {
        guard FileManager.default.fileExists(atPath: folder.path) else { return ([:], []) }
        let urls = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isRegularFileKey],
                                                               options: [.skipsHiddenFiles])
        var files: [String: String] = [:]
        var unreadable: [String] = []
        for url in urls where url.pathExtension == "js" {
            do {
                guard try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else { continue }
                files[url.lastPathComponent] = try String(contentsOf: url, encoding: .utf8)
            } catch {
                unreadable.append(url.lastPathComponent)
            }
        }
        return (files, unreadable)
    }
}

/// Runs component files away from both the UI thread and the browsing session.
/// Each job gets its own disposable worker, including when it never returns.
@MainActor
final class ScriptSandbox {
    static let shared = ScriptSandbox()
    private let engine: WKWebView
    private let ready: Task<Void, Error>
    private var didSendWorkerCode = false

    init() {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let view = WKWebView(frame: .zero, configuration: config)
        engine = view
        ready = Task {
            let html = """
            <meta http-equiv="Content-Security-Policy" content="default-src 'none'; worker-src blob:; script-src 'unsafe-eval'">
            """
            guard view.loadHTMLString(html, baseURL: nil) != nil else { throw URLError(.cannotLoadFromNetwork) }
            while view.isLoading { try await Task.sleep(for: .milliseconds(10)) }
        }
    }

    /// Runs each job and returns its rows: `{id, value}` or `{id, error}`.
    func run(_ jobs: [[String: Any]]) async throws -> [[String: String]] {
        try await ready.value
        guard !jobs.isEmpty else { return [] }

        // Deduplicate component source strings across jobs in this batch (e.g. 20 Button instances share 1 string).
        var sourceIndexByText: [String: Int] = [:]
        var uniqueSources: [String] = []
        var packedJobs: [[String: Any]] = []
        packedJobs.reserveCapacity(jobs.count)
        for var job in jobs {
            if let source = job["source"] as? String {
                let index: Int
                if let existing = sourceIndexByText[source] {
                    index = existing
                } else {
                    index = uniqueSources.count
                    uniqueSources.append(source)
                    sourceIndexByText[source] = index
                }
                job.removeValue(forKey: "source")
                job["sourceIndex"] = index
            }
            packedJobs.append(job)
        }

        let codeArg = didSendWorkerCode ? "" : Self.workerCode
        let result = try await engine.callAsyncJavaScript(
            Self.evaluate,
            arguments: ["jobs": packedJobs, "sources": uniqueSources, "workerCode": codeArg],
            in: nil,
            contentWorld: .defaultClient
        )
        didSendWorkerCode = true
        guard let rows = result as? [[String: String]] else { throw CocoaError(.coderInvalidValue) }
        return rows
    }

    /// Evaluates component files and returns each one's description as JSON.
    func describeComponents(_ sources: [String: String]) async -> [String: Result<String, Error>] {
        let jobs: [[String: Any]] = sources.map { ["id": $0.key, "source": $0.value, "mode": "describe"] }
        do {
            var results: [String: Result<String, Error>] = [:]
            for row in try await run(jobs) {
                guard let id = row["id"] else { continue }
                if let value = row["value"] { results[id] = .success(value) }
                else { results[id] = .failure(NSError(domain: "Aria.Components", code: 3,
                                                       userInfo: [NSLocalizedDescriptionKey: row["error"] ?? "Failed."])) }
            }
            return results
        } catch {
            return sources.mapValues { _ in .failure(error) }
        }
    }

    /// Loaded once from `PanelDefaults/sandbox-prelude.js` so the worker SDK lives in a real, syntax-checked JS file.
    private static let workerCode: String = {
        guard let url = Bundle.main.url(forResource: "PanelDefaults", withExtension: nil)?
            .appendingPathComponent("sandbox-prelude.js"),
              let source = try? String(contentsOf: url, encoding: .utf8) else {
            return ""
        }
        return source
    }()

    private static let evaluate = #"""
    if (!globalThis.__ariaSandbox && !workerCode) throw Error("Missing sandbox-prelude.js resource.");
    // Workers stay warm between runs: starting one and loading the SDK costs more than most renders.
    // Each component instance (with its row copies) gets its own worker, so components never share globals.
    const pool = globalThis.__ariaSandbox ??= {
      url: URL.createObjectURL(new Blob([workerCode], {type: "text/javascript"})), workers: new Map(), seq: 0,
    };
    const LIMIT = 64;
    function retire(key, entry, error) {
      if (entry.dead) return;
      entry.dead = true;
      clearTimeout(entry.timer);
      entry.worker.terminate();
      if (pool.workers.get(key) === entry) pool.workers.delete(key);
      // The job that broke the worker fails; jobs waiting behind it get a fresh one.
      if (entry.current) entry.current.resolve({ error });
      const waiting = entry.queue;
      entry.current = null;
      entry.queue = [];
      for (const task of waiting) enqueue(key, task);
    }
    function pump(key, entry) {
      if (entry.dead || !entry.ready || entry.current || entry.queue.length === 0) return;
      const task = entry.current = entry.queue.shift();
      task.seq = ++pool.seq;
      entry.timer = setTimeout(() => retire(key, entry, "Script timed out."), 1000);
      entry.worker.postMessage({ ...task.job, seq: task.seq });
    }
    function workerFor(key) {
      const existing = pool.workers.get(key);
      if (existing) {
        // Most recently used last, for eviction.
        pool.workers.delete(key);
        pool.workers.set(key, existing);
        return existing;
      }
      const entry = { worker: new Worker(pool.url), ready: false, queue: [], current: null, timer: null, dead: false };
      // Cold WebKit startup can exceed the execution budget before the add-on runs.
      entry.timer = setTimeout(() => retire(key, entry, "Component worker failed to start."), 10000);
      entry.worker.onmessage = ({ data }) => {
        if (!entry.ready) {
          if (data && data.ready) { entry.ready = true; clearTimeout(entry.timer); pump(key, entry); }
          return;
        }
        const task = entry.current;
        if (!task || !data || data.seq !== task.seq) return;
        clearTimeout(entry.timer);
        entry.current = null;
        const { seq, ...result } = data;
        task.resolve(result);
        pump(key, entry);
      };
      entry.worker.onerror = event => {
        event.preventDefault();
        retire(key, entry, event.message || "Script failed.");
      };
      pool.workers.set(key, entry);
      for (const [other, idle] of pool.workers) {
        if (pool.workers.size <= LIMIT) break;
        if (idle !== entry && !idle.current && idle.queue.length === 0) retire(other, idle, "");
      }
      return entry;
    }
    function enqueue(key, task) {
      const entry = workerFor(key);
      entry.queue.push(task);
      pump(key, entry);
    }
    return await Promise.all(jobs.map(job => new Promise(resolve => {
      const source = job.sourceIndex != null ? String(sources[job.sourceIndex] ?? "") : String(job.source ?? "");
      const payload = { ...job, source };
      delete payload.sourceIndex;
      const key = job.mode === "describe"
        ? "__describe__"
        : String(job.id).split("@")[0] + "\u0000" + source;
      enqueue(key, { job: payload, resolve: result => resolve({ id: job.id, ...result }) });
    })));
    """#
}

/// The browser state component files can read.
struct RuntimeState: Equatable, Sendable {
    /// Given to every component: the window and the active page, in brief.
    var base: [String: AnyJSON] = [:]
    /// Given to components that name them in `uses`: lists of tabs, downloads and so on.
    var sections: [String: AnyJSON] = [:]

    /// What a component that uses `sections` sees.
    /// Scopes `db.kv` to the requesting component's exact base-type namespace so add-ons cannot read each other's KV data.
    func slice(_ uses: Set<String>, componentName: String? = nil) -> [String: AnyJSON] {
        var filtered = sections.filter { uses.contains($0.key) }
        if let componentName,
           case .object(var dbObj) = filtered["db"],
           case .object(let allKV) = dbObj["kv"] {
            let baseName = LayoutDocument.baseType(componentName)
            let scoped = allKV.filter { ns, _ in ns == baseName }
            dbObj["kv"] = .object(scoped)
            filtered["db"] = .object(dbObj)
        }
        return base.merging(filtered) { first, _ in first }
    }
}

struct RenderInput: Equatable {
    /// Sources by name: a component's, or an instance's ("<type>#<id>").
    var sources: [String: String]
    /// Prop values with defaults filled in, by component name.
    var props: [String: [String: JSONValue]]
    var state: RuntimeState
    /// The row each copy of a component inside a list item shows, by the copy's name.
    var rows: [String: AnyJSON] = [:]
    /// What each list's provider reads from the inputs, by the name it runs under for that list.
    var inputs: [String: [String: AnyJSON]] = [:]
}

/// Renders component files, keeps each one's own state, and tracks which are open.
@MainActor
final class ComponentRuntime: ObservableObject {
    @Published private(set) var trees: [String: Piece] = [:]
    /// Whether any of a component's when() activators currently returns true.
    @Published private(set) var conditions: [String: Bool] = [:]
    @Published private(set) var errors: [String: String] = [:]
    /// What components' `items` functions return, by name, for the lists that show them.
    @Published private(set) var items: [String: [AnyJSON]] = [:]
    /// Components opened by a button, shortcut or action, until closed again.
    @Published private(set) var toggled: Set<String> = []
    /// The component holding the button that opened another. It stays open meanwhile.
    @Published private(set) var parents: [String: String] = [:]
    /// Components kept open by a popover showing from one of their buttons, by button.
    @Published private(set) var holds: [String: String] = [:]
    /// Values components set with `set`, by component name. Defaults come from their files.
    @Published private(set) var local: [String: [String: AnyJSON]] = [:]
    /// False until the first render, so components that open on a condition don't flash.
    @Published private(set) var settled = false

    /// Looks up a component's definition, for what it uses and its starting state.
    var definition: (String) -> ComponentDefinition? = { LayoutStore.shared.definition(for: $0) }

    private var latest: RenderInput?
    /// What each component last rendered from. It renders again only when this changes.
    private var rendered: [String: Inputs] = [:]
    private var loop: Task<Void, Never>?
    private var dirty = false
    private let decoder = JSONDecoder()

    private struct Inputs: Equatable {
        var source: String
        var props: [String: JSONValue]
        var local: [String: AnyJSON]
        var state: [String: AnyJSON]
        var input: [String: AnyJSON] = [:]
    }

    private struct Rendered: Decodable {
        var tree: Piece?
        var conditions: [Bool]
        var items: [AnyJSON]?
    }

    /// Renders whatever the new input changes. Updates arriving meanwhile are coalesced.
    func update(_ input: RenderInput) async {
        latest = input
        schedule()
    }

    private func schedule() {
        dirty = true
        guard loop == nil else { return }
        // Unstructured, so a caller's cancelled task doesn't cut a render short.
        loop = Task { [weak self] in
            while let self, self.dirty {
                self.dirty = false
                guard let input = self.latest else { break }
                await self.renderChanged(input)
            }
            self?.loop = nil
        }
    }

    /// A component's own state: its file's starting values, with what it has set since.
    /// An instance starts from its component's values.
    func localState(_ name: String) -> [String: AnyJSON] {
        (definition(LayoutDocument.baseType(name))?.local ?? [:]).merging(local[name] ?? [:]) { _, set in set }
    }

    /// Sets one key of a component's own state, or removes it when `value` is nil.
    func setLocal(_ name: String, _ key: String, _ value: AnyJSON?) {
        var state = localState(name)
        state[key] = value
        guard local[name] != state else { return }
        local[name] = state
        schedule()
    }

    /// Back to the starting values, as when the component closes.
    func resetLocal(_ name: String) {
        guard local[name] != nil else { return }
        local[name] = nil
        schedule()
    }

    private func inputs(_ name: String, _ input: RenderInput) -> Inputs? {
        guard let source = input.sources[name] else { return nil }
        var state = input.state.slice(definition(LayoutDocument.baseType(name))?.uses ?? [],
                                      componentName: LayoutDocument.baseType(name))
        if let row = input.rows[name] { state["item"] = row }
        return Inputs(source: source, props: input.props[name] ?? [:], local: localState(name), state: state,
                      input: input.inputs[name] ?? [:])
    }

    private func job(_ name: String, _ inputs: Inputs, mode: String) -> [String: Any] {
        ["id": name, "source": inputs.source, "mode": mode,
         "state": inputs.state.mapValues(\.foundation),
         "props": inputs.props.mapValues(\.foundation),
         "local": inputs.local.mapValues(\.foundation),
         "input": inputs.input.mapValues(\.foundation)]
    }

    private func renderChanged(_ input: RenderInput) async {
        var changed: [String: Inputs] = [:]
        for name in input.sources.keys {
            if let next = inputs(name, input), rendered[name] != next { changed[name] = next }
        }
        let gone = Set(rendered.keys).subtracting(input.sources.keys)
        guard !changed.isEmpty || !gone.isEmpty else { settled = true; return }
        var trees = self.trees, conditions = self.conditions, errors = self.errors, items = self.items
        for name in gone {
            close(name)
            resetLocal(name)
            holds = holds.filter { $0.value != name }
            trees[name] = nil; conditions[name] = nil; errors[name] = nil; rendered[name] = nil; items[name] = nil
        }
        // Native controls draw in Swift; only component files go to the sandbox.
        for (name, next) in changed where NativeControls.isNativeSource(next.source) {
            let type = String(next.source.dropFirst(NativeControls.sourcePrefix.count))
            rendered[name] = next
            trees[name] = NativeControls.render(type, props: next.props, state: next.state)
            conditions[name] = false
            errors[name] = nil
            items[name] = nil
        }
        let scripted = changed.filter { !NativeControls.isNativeSource($0.value.source) }
        do {
            let rows = scripted.isEmpty ? [] : try await ScriptSandbox.shared.run(scripted.map { job($0.key, $0.value, mode: "render") })
            errors["engine"] = nil
            for row in rows {
                guard let name = row["id"] else { continue }
                rendered[name] = changed[name]
                trees[name] = nil
                conditions[name] = nil
                errors[name] = nil
                items[name] = nil
                if let value = row["value"] {
                    do {
                        let result = try decoder.decode(Rendered.self, from: Data(value.utf8))
                        trees[name] = result.tree ?? Piece(kind: "column")
                        conditions[name] = result.conditions.contains(true)
                        items[name] = result.items
                    } catch {
                        errors[name] = "render returned pieces Aria doesn’t understand."
                    }
                } else {
                    errors[name] = row["error"] ?? "Failed."
                }
            }
        } catch {
            errors["engine"] = error.localizedDescription
        }
        if self.trees != trees { self.trees = trees }
        if self.conditions != conditions { self.conditions = conditions }
        if self.errors != errors { self.errors = errors }
        if self.items != items { self.items = items }
        settled = true
    }

    /// Runs a function from a component file and returns what it asked for. `action` is the
    /// fn action: a button's (by index) or one the spec keeps (by path). `event` is what
    /// happened, like the text typed or what was dropped.
    func call(_ name: String, _ action: PieceAction, event: AnyJSON? = nil) async -> [PieceAction] {
        guard let input = latest, let inputs = inputs(name, input) else { return [] }
        var job = job(name, inputs, mode: "action")
        if let index = action.index {
            guard let displayed = rendered[name], displayed.source == inputs.source else { return [] }
            job["index"] = index
            var snapshot = self.job(name, displayed, mode: "render")
            snapshot.removeValue(forKey: "source")
            job["snapshot"] = snapshot
        } else {
            job["path"] = action.target
        }
        if let event { job["event"] = event.foundation }
        do {
            guard let row = try await ScriptSandbox.shared.run([job]).first else { return [] }
            if let error = row["error"] { report(name, error); return [] }
            return try JSONDecoder().decode([PieceAction].self, from: Data((row["value"] ?? "[]").utf8))
        } catch {
            report(name, error.localizedDescription)
            return []
        }
    }

    func report(_ name: String, _ message: String) {
        errors[name] = message
    }

    func open(_ name: String, in parent: String? = nil) {
        toggled.insert(name)
        parents[name] = parent
    }

    /// Keeps `host` open while a button inside it shows a popover. Nil lets it go.
    func hold(_ button: String, host: String?) {
        if holds[button] != host { holds[button] = host }
    }

    func close(_ name: String) {
        toggled.remove(name)
        parents[name] = nil
        // Whatever it opened closes with it.
        for (child, owner) in parents where owner == name { close(child) }
    }

    func toggle(_ name: String, in parent: String? = nil) {
        if toggled.contains(name) { close(name) } else { open(name, in: parent) }
    }

    func closeAll() {
        for name in toggled { close(name) }
    }
}
