import AppKit
import CoreServices
import WebKit

/// Watches a directory recursively using macOS FSEvents so files added, edited,
/// renamed, or deleted by external editors are detected live.
private final class DirectoryEventWatcher {
    private var stream: FSEventStreamRef?
    private let queue = DispatchQueue(label: "com.aria.browser.components-watcher", qos: .utility)
    private let onChange: @Sendable () -> Void

    private let file: String?

    init(path: String, file: String? = nil, onChange: @escaping @Sendable () -> Void) {
        self.file = file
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
            { _, info, _, paths, _, _ in
                guard let info else { return }
                let watcher = Unmanaged<DirectoryEventWatcher>.fromOpaque(info).takeUnretainedValue()
                if let target = watcher.file {
                    let names = unsafeBitCast(paths, to: NSArray.self) as? [String] ?? []
                    guard names.contains(where: { $0.hasSuffix("/" + target) }) else { return }
                }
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
            if oldValue.routing != document.routing && hasLoadedComponents { exportCapabilities() }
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
    @Published var layoutNotice: String?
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

    /// Remote shells are discoverable before installation. A local JS file is sufficient too.
    var styles: [LayoutStyle] {
        var styles = AddonCatalogStore.shared.catalog?.styles ?? []
        for component in userComponents {
            guard let shell = component.shell, let file = component.source?.lastPathComponent else { continue }
            if let index = styles.firstIndex(where: { $0.id == shell.id }) {
                guard styles[index].layout == file else { continue }
                styles[index].features = shell.features ?? [:]
                styles[index].rules = shell.rules
            } else {
                styles.append(LayoutStyle(id: shell.id, title: component.title, summary: component.summary,
                                          icon: component.icon, layout: file, highlights: [],
                                          features: shell.features ?? [:], rules: shell.rules))
            }
        }
        return [.recovery] + styles
    }
    private let defaults: URL?
    var configURL: URL { directory.appendingPathComponent("ui-config.json") }
    /// Unified per-profile directory holding both UI component files (`defineComponent`) and service add-ons (`defineAddon`).
    var addonsURL: URL { directory.appendingPathComponent("Addons", isDirectory: true) }
    private var diskWriteTask: Task<Void, Never>?
    @Published var pendingApprovals: [PackageApproval] = []
    var packageOwners: [String: PackageIdentity] = [:]
    private var lastRead: PackageSource?

    private var componentTask: Task<Void, Never>?
    private var observedConfig: Data?
    /// Recovery is transient. A file watcher or editor must never persist it over a user's shell.
    private var suspendedLayout: LayoutDocument?
    private(set) var externalRevision: UInt64 = 0
    private var layoutWatcher: DirectoryEventWatcher?
    private var componentsWatcher: DirectoryEventWatcher?
    private var watcherDebounceTask: Task<Void, Never>?

    init(directory: URL? = nil, defaults: URL? = Bundle.main.url(forResource: "PanelDefaults", withExtension: nil)) {
        self.defaults = defaults
        self.directory = directory ?? ProfileStore.shared.activeDirectory
        loadCurrentDirectory()
    }

    func switchDirectory(to newDirectory: URL) {
        guard newDirectory != directory else { return }
        flushPendingSave()
        stopWatchingComponents()
        componentTask?.cancel()
        componentTask = nil
        lastRead = nil
        packageOwners = [:]
        pendingApprovals = []
        userComponents = []
        sources = [:]
        componentErrors = [:]
        fileError = nil
        layoutNotice = nil
        hasConfigReadError = false
        hasLoadedComponents = false
        directory = newDirectory
        loadCurrentDirectory()
    }

    private func startWatchingComponents() {
        stopWatchingComponents()
        try? FileManager.default.createDirectory(at: addonsURL, withIntermediateDirectories: true)
        let path = addonsURL.path
        componentsWatcher = DirectoryEventWatcher(path: path) { [weak self] in
            Task { @MainActor [weak self] in
                self?.scheduleWatchedReload()
            }
        }
        let watched = configURL
        layoutWatcher = DirectoryEventWatcher(path: directory.path, file: watched.lastPathComponent) { [weak self] in
            Task { @MainActor in
                guard let self, self.configURL == watched else { return }
                self.acceptExternalEdit()
            }
        }
        isWatchingComponents = componentsWatcher != nil
    }

    /// A pending drag and an external save must never silently clobber one another.
    func preserveConflict(_ draft: LayoutDocument) throws {
        let conflict = directory.appendingPathComponent("ui-config.local-\(UUID().uuidString).json")
        try JSONEncoder().encode(draft).write(to: conflict, options: .atomic)
        layoutNotice = "Layout changed outside Aria. Your unsaved layout is in \(conflict.lastPathComponent)."
    }

    func acceptExternalEdit(pending: LayoutDocument? = nil) {
        guard suspendedLayout == nil, let data = try? Data(contentsOf: configURL), data != observedConfig else { return }
        do {
            let incoming = try JSONDecoder().decode(LayoutDocument.self, from: data)
            guard incoming.version == LayoutDocument.currentVersion else { throw CocoaError(.fileReadCorruptFile) }
            try incoming.validate()
            if let local = pending ?? (diskWriteTask != nil ? document : nil), local != incoming {
                try preserveConflict(local)
            }
            externalRevision &+= 1
            diskWriteTask?.cancel()
            diskWriteTask = nil
            observedConfig = data
            document = incoming
            fileError = nil
            hasConfigReadError = false
        } catch {
            fileError = "External layout rejected. \(error.localizedDescription)"
            hasConfigReadError = true
        }
    }

    private func stopWatchingComponents() {
        layoutWatcher?.stop()
        layoutWatcher = nil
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

    private func loadCurrentDirectory() {
        suspendedLayout = nil
        observedConfig = try? Data(contentsOf: configURL)
        do {
            guard let defaults else { throw CocoaError(.fileNoSuchFile) }
            document = .recovery
            try FileManager.default.createDirectory(at: addonsURL, withIntermediateDirectories: true)
            if let types = try? Data(contentsOf: defaults.appendingPathComponent("aria.d.ts")) {
                try? types.write(to: directory.appendingPathComponent("aria.d.ts"), options: .atomic)
            }
            switch Self.storedConfig(at: configURL) {
            case .version(LayoutDocument.currentVersion):
                document = try LayoutDocument.read(from: configURL)
            case .version:
                throw NSError(domain: "Aria.Layout", code: 19, userInfo: [NSLocalizedDescriptionKey: "Only layout v19 is supported. The file was left untouched."])
            case .missing:
                // A new profile: the native controls draw its layout until setup asks which features it should have.
                AddonRuntime.shared.updateState { $0.featureSetupPending = true }
                try save(try fallbackLayout(), allowOverwriteAfterBackup: true)
            case .unreadable(let message):
                fileError = message
                hasConfigReadError = true
            }
        } catch {
            fileError = error.localizedDescription
            hasConfigReadError = true
        }
        needsFeatureSetup = AddonRuntime.shared.stateFile.featureSetupPending
        reloadComponents()
        startWatchingComponents()
    }

    /// A style's template, with every feature it can place.
    func template(for style: LayoutStyle, components: [ComponentDefinition]? = nil) throws -> LayoutDocument {
        guard style.id != LayoutStyle.recovery.id else { return .recovery }
        guard let shell = (components ?? userComponents).first(where: {
            $0.shell?.id == style.id && $0.source?.lastPathComponent == style.layout
        })?.shell else { throw CocoaError(.fileNoSuchFile) }
        return shell.document
    }

    /// Apply the same required packages to previews, resets and installation.
    func layout(style: LayoutStyle, features selection: Set<String>, components: [ComponentDefinition]? = nil) throws -> LayoutDocument {
        let userComponents = components ?? self.userComponents
        var base = try template(for: style, components: userComponents)
        let catalog = AddonCatalogStore.shared
        let features = selection.union(catalog.catalog?.requiredFeatureIDs(for: style.id) ?? [])
        let files = Set(catalog.files(for: features.sorted()).map(\.name)).union([style.layout])
        let chosen = userComponents.filter { component in
            guard let name = component.source?.lastPathComponent else { return false }
            return files.contains(name) || (catalog.catalog?.file(named: name) == nil && component.shell == nil)
        }
        // The shell chooses a location. The package supplies the recursive
        // template. Resolve only installed, selected exports.
        for stub in base.allNodes {
            guard let source = chosen.first(where: { $0.type == stub.type }), let template = source.blueprint else { continue }
            base.update(stub.id) { node in
                var expanded = template.instantiated(as: stub.id, keepingSlots: true)
                expanded.layout = stub.layout
                expanded.slot = stub.slot ?? template.slot
                expanded.componentRef = source.type
                node = expanded
            }
        }
        if style.id == LayoutStyle.recovery.id, !chosen.isEmpty, let web = base.webView {
            base.update(web.id) { $0.slot = "page.overlays" }
        }
        let rejected = base.place(chosen, style: style.id)
        if !rejected.isEmpty { layoutNotice = "Skipped invalid layout defaults for " + rejected.joined(separator: ", ") }
        var composed = LayoutComposer.compose(base, style: style, features: features)
        composed.installTemplates(userComponents)
        try composed.validate()
        return composed
    }

    /// The layout used when there's nothing to keep: the profile's style and features.
    func fallbackLayout() throws -> LayoutDocument {
        guard let style = styles.first(where: { $0.id == currentStyleID }),
              (try? template(for: style)) != nil else { return .recovery }
        return try layout(style: style, features: Set(currentFeatures))
    }

    var currentFeatures: [String] { AddonRuntime.shared.stateFile.selectedFeatures ?? [] }
    var currentStyleID: String? { AddonRuntime.shared.stateFile.layoutStyle }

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
    /// Failed downloads abort setup before it changes the live layout.
    @discardableResult
    func applyFeatureSetup(features: [String], styleID: String, providers: [String: String] = [:], keepingPagePanelsFrom current: LayoutDocument? = nil)
        async throws -> [String: String] {
        guard !AddonRuntime.shared.safeMode else { throw CocoaError(.fileWriteNoPermission) }
        guard let requested = styles.first(where: { $0.id == styleID }) else { throw CocoaError(.fileNoSuchFile) }
        let previousFeatures = Set(currentFeatures)
        let sameStyle = (currentStyleID ?? LayoutStyle.recovery.id) == styleID
        let previous = sameStyle ? try? layout(style: requested, features: previousFeatures) : nil
        let directory = directory
        let catalog = AddonCatalogStore.shared
        if styleID != LayoutStyle.recovery.id || !features.isEmpty { await catalog.refreshIfStale() }
        guard self.directory == directory else { throw CancellationError() }
        var files = try catalog.catalog.map { try catalog.resolvedFiles(for: features, in: $0, styleID: styleID) } ?? []
        let chosen = Set(catalog.catalog?.features.filter { package in
            files.contains { package.files.contains($0.name) }
        }.map(\.id) ?? features)
        // An installed older parent can still implement the option the user just
        // turned off. Never replace that file or silently ignore their choice.
        if let inventory = catalog.catalog {
            for part in inventory.features where !chosen.contains(part.id) {
                guard let splitAt = part.splitAt.flatMap(AddonSemver.init),
                      let parentID = part.splitFrom, chosen.contains(parentID),
                      let parent = inventory.feature(parentID) else { continue }
                for file in parent.files.compactMap(inventory.file(named:)) {
                    guard let old = AddonRuntime.shared.stateFile.catalogInstalls[file.name],
                          let previous = AddonSemver(old.version), previous < splitAt, FileManager.default.fileExists(atPath: addonsURL.appendingPathComponent(file.name).path)
                    else { continue }
                    throw NSError(domain: "Aria.Install", code: 3, userInfo: [NSLocalizedDescriptionKey:
                        "Update \(parent.title) in Settings → Add-ons before turning off \(part.title) separately."])
                }
            }
        }
        if let shell = catalog.catalog?.file(named: requested.layout), !files.contains(shell) { files.append(shell) }
        let failures = await catalog.install(files, into: addonsURL)
        guard self.directory == directory else { throw CancellationError() }
        if !failures.isEmpty {
            throw NSError(domain: "Aria.Install", code: 1, userInfo: [NSLocalizedDescriptionKey:
                failures.sorted { $0.key < $1.key }.map { "\($0.key) — \($0.value)" }.joined(separator: "\n")])
        }
        // Inspect only approved code. The candidate has no live service VMs,
        // shortcuts or registered page handlers until its layout validates.
        let loaded = try Self.readFiles(in: addonsURL)
        let candidate = approvedEntries(loaded, selecting: chosen, style: requested.id)
        let parsed = await Self.describePackage(candidate, unreadable: loaded.unreadable, directory: addonsURL)
        try Task.checkCancellation()
        guard self.directory == directory, !AddonRuntime.shared.safeMode,
              try Self.readFiles(in: addonsURL) == loaded else { throw CancellationError() }
        for file in files {
            guard (candidate.components[file.name] != nil || candidate.services.contains(where: { $0.fileName == file.name })),
                  parsed.errors[file.name] == nil else {
                throw NSError(domain: "Aria.Install", code: 2, userInfo: [NSLocalizedDescriptionKey:
                    parsed.errors[file.name] ?? "Review \(file.name) in Add-ons before enabling this package."])
            }
        }
        let definitions = parsed.definitions
        var style = requested
        if let shell = definitions.first(where: { $0.shell?.id == styleID && $0.source?.lastPathComponent == style.layout })?.shell {
            style.features = shell.features ?? [:]
            style.rules = shell.rules
        }
        var layout = try layout(style: style, features: chosen, components: definitions)
        if let previous = previous ?? (sameStyle && document != .recovery && needsFeatureSetup ? layout : nil) {
            var edited = current ?? document
            edited.reconcile(from: previous, to: layout)
            edited.installTemplates(definitions)
            try edited.validate()
            layout = edited
        } else if styleID != LayoutStyle.recovery.id, let current, let web = layout.webView, !current.pagePanels.isEmpty {
            // Keep the current overlays (they may be customized), minus unchosen features' ones, and add
            // the template's overlays for newly chosen features unless one showing the same thing is kept.
            let inactive = Set(current.placements.compactMap { key, id in layout.placements[key] == nil ? id : nil })
            var panels = current.pagePanels.filter { !inactive.contains($0.id) }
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

        if document != layout { backupConfigIfPresent() }
        try save(layout, allowOverwriteAfterBackup: true)
        AddonRuntime.shared.updateState { state in
            state.selectedFeatures = chosen.sorted()
            state.hasSeparateChoices = true
            state.preferredProviders.merge(providers) { _, new in new }
            state.layoutStyle = style.id
            state.featureSetupPending = false
        }
        needsFeatureSetup = false
        componentTask?.cancel()
        lastRead = loaded
        publish(candidate, parsed: parsed)
        return failures
    }

    /// Closes the setup screen without choosing features, keeping the layout as it is.
    func skipFeatureSetup() {
        AddonRuntime.shared.updateState { state in
            state.featureSetupPending = false
            if state.selectedFeatures == nil { state.selectedFeatures = [] }
        }
        needsFeatureSetup = false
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
        let target = addonsURL.appendingPathComponent(fileName)
        guard FileManager.default.fileExists(atPath: target.path) else { return }
        let owners = Set(userComponents.filter { $0.source?.lastPathComponent == fileName }.map(\.type))
        var changed = document
        changed.removePlacements(ownedBy: owners)
        if changed != document {
            guard backupConfigIfPresent() != nil else { throw CocoaError(.fileWriteUnknown) }
            try save(changed)
        }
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

    /// Retries reading `ui-config.json` after a previous read error, without overwriting.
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
            fileError = "ui-config.json is from another version of Aria (v\(stored)). Load a current document or reset the layout."
            hasConfigReadError = true
        case .version:
            do {
                document = try LayoutDocument.read(from: configURL)
                observedConfig = try? Data(contentsOf: configURL)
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
        guard suspendedLayout == nil else {
            throw NSError(domain: "Aria.LayoutStore", code: 12, userInfo: [NSLocalizedDescriptionKey:
                "Exit Safe Mode to edit your saved layout."])
        }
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
                observedConfig = try? Data(contentsOf: configURL)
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
            try writeDocumentToDisk(document, at: configURL)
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
        guard (try? Data(contentsOf: url)) == observedConfig else {
            acceptExternalEdit(pending: edited)
            throw NSError(domain: "Aria.LayoutStore", code: 11, userInfo: [NSLocalizedDescriptionKey:
                "The layout changed outside Aria. Check the reloaded layout before applying your edit."])
        }
        let data = try encoder.encode(edited)
        try data.write(to: url, options: .atomic)
        observedConfig = data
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
                if node.isList, base.provider != nil,
                   let owner = components.first(where: { $0.type == node.listSettings.provider }),
                   Contributions.sources(for: owner, in: components).contains(where: { $0.type == base.type }) {
                    var definition = base
                    definition.type = name
                    definition.baseType = base.type
                    return definition
                }
                guard node.isInstance, node.type == instance.type else { return nil }
                return ComponentCatalog.instance(base, node: node, props: document.values(for: node))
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
            for source in Contributions.sources(for: provider, in: components)
            where !list.listSettings.disabledProviders.contains(source.type) {
                result[LayoutDocument.instanceName(source.type, list.id)] = sources[source.type]
            }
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
                    input.props[name] = base.resolved(document.values(for: child))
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
            if let base = byType[node.type] {
                result[node.name] = base.resolved(document.values(for: node))
                if let link = document.linkedList(for: node) { result[node.name]?["linked"] = .string(link.id) }
            }
        }
        // A provider's settings for one list sit on that list.
        for (list, provider) in providedLists(in: document, components: components) {
            for source in Contributions.sources(for: provider, in: components) {
                result[LayoutDocument.instanceName(source.type, list.id)] = source.resolved(document.values(for: list, type: source.type))
            }
        }
        return result
    }

    /// What each provided list's provider reads from the inputs, by its name for them, by the name it runs under.
    nonisolated static func providerInputs(in document: LayoutDocument, components: [ComponentDefinition],
                                           addressList: String? = nil, value: (String) -> String) -> [String: [String: AnyJSON]] {
        var result: [String: [String: AnyJSON]] = [:]
        for (list, provider) in providedLists(in: document, components: components) {
            let values = boundInputs(for: list, provider: provider, addressList: addressList, value: value)
            for source in Contributions.sources(for: provider, in: components) {
                result[LayoutDocument.instanceName(source.type, list.id)] = values
            }
        }
        return result
    }

    /// The host owns the bindings. Contributors see only the inputs it exposes.
    nonisolated static func boundInputs(for list: LayoutNode, provider: ComponentDefinition, addressList: String?,
                                       value: (String) -> String) -> [String: AnyJSON] {
        guard let spec = provider.provider else { return [:] }
        return Dictionary(uniqueKeysWithValues: spec.inputs.map { input in
            let binding = spec.input(input.name, in: list.listSettings)
            let inactive = binding == "address" && addressList != nil && list.id != addressList
            return (input.name, AnyJSON(inactive ? "" : value(binding)))
        })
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
    var modifierRules: [String: LinkDestination] {
        let graph = behavior
        let modifiers = Set(graph.components.flatMap { $0.linkRules.keys })
        var rules: [String: LinkDestination] = [:]
        for key in modifiers {
            rules[key] = graph.provider("link." + key) { !$0.isWorkspace && $0.linkRules[key] != nil }?.linkRules[key]
        }
        return rules
    }

    func waitForDefinitions() async { await componentTask?.value }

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
            let props = document.values(for: node)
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
    var recoveryBindings: [KeybindEntry] {
        guard AddonRuntime.shared.safeMode || document == .recovery || currentStyleID == LayoutStyle.recovery.id else { return [] }
        return [KeybindEntry(keys: "cmd+l", command: "editAddress"), KeybindEntry(keys: "cmd+w", command: "closePage"),
                KeybindEntry(keys: "cmd+t", command: "newPage"), KeybindEntry(keys: "cmd+r", command: "reload")]
    }

    func canAnswer(_ command: String) -> Bool {
        if activeComponents.contains(where: { $0.handles[command] != nil }) { return true }
        switch command {
        case "editAddress": return !nodes(withRole: "address").isEmpty
        case "find": return !nodes(withRole: "find").isEmpty
        default: return false
        }
    }

    var activePageScripts: [ComponentPageScript] {
        activeComponents.flatMap(\.pageScripts).filter(\.isRunnable)
    }

    /// Rereads all add-on files (UI components and service add-ons) from the unified `Addons/` folder.
    func reloadComponents(force: Bool = false) {
        let loaded: PackageSource
        let safe = AddonRuntime.shared.safeMode
        if safe && suspendedLayout == nil {
            flushPendingSave()
            suspendedLayout = document
            document = .recovery
        } else if !safe, let saved = suspendedLayout {
            suspendedLayout = nil
            document = saved
            acceptExternalEdit()
        }
        do {
            // Recovery must still start when the package directory cannot be read.
            loaded = safe ? PackageSource() : try Self.readFiles(in: addonsURL)
        } catch {
            componentErrors = ["Addons": error.localizedDescription]
            hasLoadedComponents = true
            return
        }
        guard force || loaded != lastRead || componentTask == nil else {
            hasLoadedComponents = true
            return
        }
        lastRead = loaded
        let input = approvedEntries(loaded)
        componentTask?.cancel()
        // Stop revoked VM code before awaiting the new worker descriptions.
        packageOwners = input.owners
        pendingApprovals = input.approvals
        AddonRuntime.shared.reload(with: input.services)
        if input.components.isEmpty {
            let errors = Dictionary(uniqueKeysWithValues: loaded.unreadable.map { ($0, "Cannot read package.") })
            let (definitions, sources) = Self.addingNativeControls(to: [], sources: [:])
            publish(input, parsed: (definitions, sources, errors))
            return
        }
        componentTask = Task { [weak self, directory = addonsURL] in
            let parsed = await Self.describePackage(input, unreadable: loaded.unreadable, directory: directory)
            guard !Task.isCancelled, let self, directory == self.addonsURL else { return }
            self.publish(input, parsed: parsed)
        }
    }

    private typealias ParsedPackage = (definitions: [ComponentDefinition], sources: [String: String], errors: [String: String])

    private static func describePackage(_ input: PackageInputs, unreadable: [String], directory: URL) async -> ParsedPackage {
        let files = input.components
        let results = await ScriptSandbox.shared.describeComponents(files)
        var definitions: [ComponentDefinition] = []
        var sources: [String: String] = [:]
        var errors = Dictionary(uniqueKeysWithValues: unreadable.map { ($0, "Can’t be read as UTF-8 text.") })
        for (file, result) in results.sorted(by: { $0.key < $1.key }) {
            do {
                let spec = try JSONDecoder().decode(ComponentCatalog.UserSpec.self, from: Data(try result.get().utf8))
                var definition = try ComponentCatalog.definition(from: spec, source: directory.appendingPathComponent(file))
                definition.package = input.owners[file]?.title
                definition.identity = input.owners[file]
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
        let compiled = Self.addingNativeControls(to: Contributions.compose(definitions), sources: sources)
        return (compiled.0, compiled.1, errors)
    }

    private func publish(_ input: PackageInputs, parsed: ParsedPackage) {
        packageOwners = input.owners
        pendingApprovals = input.approvals
        (userComponents, sources, componentErrors) = parsed
        AddonRuntime.shared.reload(with: input.services)
        var updated = document
        if let style = AddonRuntime.shared.stateFile.layoutStyle {
            let rejected = updated.place(userComponents.filter { $0.shell == nil || $0.shell?.id == style }, style: style)
            if !rejected.isEmpty { layoutNotice = "Skipped invalid placements for " + rejected.joined(separator: ", ") }
        }
        updated.installTemplates(userComponents)
        if updated != document && !hasConfigReadError && !AddonRuntime.shared.safeMode {
            do { try save(updated) }
            catch { fileError = error.localizedDescription }
        }
        exportCapabilities()
        BrowserInternalPage.registerComponentPages(userComponents)
        hasLoadedComponents = true
    }

    /// The native controls a component file doesn't replace, added to the loaded components. A file
    /// defining a component with a native control's name draws it instead.
    static func addingNativeControls(to definitions: [ComponentDefinition], sources: [String: String])
        -> ([ComponentDefinition], [String: String]) {
        var definitions = definitions
        var sources = sources
        for native in NativeControls.definitions where !definitions.contains(where: { $0.type == native.type }) {
            var control = native
            if native.type == "Button", let index = native.props.firstIndex(where: { $0.name == "action" }),
               case .choice(let builtIns) = native.props[index].kind {
                let available = Set(definitions.flatMap { $0.handles.keys })
                    .subtracting(AriaSDK.Policy.protectedHostCommands).sorted().map { "command." + $0 }
                let old = native.props[index]
                control.props[index] = PropSpec(name: old.name, label: old.label, kind: .choice(builtIns + available),
                                               defaultValue: old.defaultValue)
            }
            definitions.append(control)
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

    static func readFiles(in folder: URL) throws -> PackageSource {
        try PackageSource.read(folder)
    }
}

/// Runs component files away from both the UI thread and the browsing session.
/// Each job gets its own disposable worker, including when it never returns.
@MainActor
final class ScriptSandbox: NSObject, WKNavigationDelegate {
    static let shared = ScriptSandbox()
    private static let sandboxHTML = """
    <meta http-equiv="Content-Security-Policy" content="default-src 'none'; worker-src blob:; script-src 'unsafe-eval'">
    """

    let engine: WKWebView
    private var engineEpoch = 0
    private var loadTask: Task<Void, Error>?
    private var loadContinuation: CheckedContinuation<Void, Error>?
    private var didSendWorkerCode = false

    override init() {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let view = WKWebView(frame: .zero, configuration: config)
        engine = view
        super.init()
        view.navigationDelegate = self
        resetEngine()
    }

    /// Reloads the sandbox host document and forces `workerCode` to be re-sent on the next call.
    /// When `ifEpoch` is given, skips reloading if another caller or WebKit already reset the engine.
    func resetEngine(ifEpoch expected: Int? = nil) {
        if let expected, expected != engineEpoch { return }
        engineEpoch &+= 1
        didSendWorkerCode = false
        let existing = loadContinuation
        loadContinuation = nil
        existing?.resume(throwing: CancellationError())
        loadTask?.cancel()
        loadTask = Task { [weak self] in
            guard let self else { throw CancellationError() }
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                self.loadContinuation = continuation
                if self.engine.loadHTMLString(Self.sandboxHTML, baseURL: nil) == nil {
                    self.loadContinuation = nil
                    continuation.resume(throwing: URLError(.cannotLoadFromNetwork))
                }
            }
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard let continuation = loadContinuation else { return }
        loadContinuation = nil
        continuation.resume()
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        guard let continuation = loadContinuation else { return }
        loadContinuation = nil
        continuation.resume(throwing: error)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        guard let continuation = loadContinuation else { return }
        loadContinuation = nil
        continuation.resume(throwing: error)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        resetEngine()
    }

    private func execute(packedJobs: [[String: Any]], uniqueSources: [String]) async throws -> [[String: String]] {
        let epoch = engineEpoch
        if let loadTask { try await loadTask.value }
        guard engineEpoch == epoch else { throw CancellationError() }

        let codeArg = didSendWorkerCode ? "" : Self.workerCode
        let result = try await engine.callAsyncJavaScript(
            Self.evaluate,
            arguments: ["jobs": packedJobs, "sources": uniqueSources, "workerCode": codeArg],
            in: nil,
            contentWorld: .defaultClient
        )
        if engineEpoch == epoch { didSendWorkerCode = true }
        guard let rows = result as? [[String: String]] else { throw CocoaError(.coderInvalidValue) }
        return rows
    }

    /// Runs each job and returns its rows: `{id, value}` or `{id, error}`.
    func run(_ jobs: [[String: Any]]) async throws -> [[String: String]] {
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

        let epoch = engineEpoch
        do {
            return try await execute(packedJobs: packedJobs, uniqueSources: uniqueSources)
        } catch {
            // WebKit can terminate or reset an offscreen WebContent process under memory
            // pressure or sleep/wake. Reload the sandbox host once and retry the batch.
            resetEngine(ifEpoch: epoch)
            return try await execute(packedJobs: packedJobs, uniqueSources: uniqueSources)
        }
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
      const waiting = entry.queue;
      entry.queue = [];
      if (entry.current) {
        // The job that broke the worker fails; jobs waiting behind it get a fresh one.
        const current = entry.current;
        entry.current = null;
        current.resolve({ error });
        for (const task of waiting) enqueue(key, task);
      } else {
        // The worker failed before becoming ready; never loop forever re-enqueuing.
        for (const task of waiting) task.resolve({ error: error || "Component worker failed to start." });
      }
    }
    function pump(key, entry) {
      if (entry.dead || !entry.ready || entry.current || entry.queue.length === 0) return;
      const task = entry.current = entry.queue.shift();
      task.seq = ++pool.seq;
      entry.timer = setTimeout(() => retire(key, entry, "Script timed out."), 3000);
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
        if case .object(var pages)? = filtered["pages"] {
            let byOwner = pages.removeValue(forKey: "annotations")
            pages["metadata"] = componentName.flatMap { byOwner?[LayoutDocument.baseType($0)] } ?? [:]
            filtered["pages"] = .object(pages)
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
    /// Declared handlers can run even when the component has no visible rendering.
    var actionSources: [String: String] = [:]
    var inactiveAddressClients: Set<String> = []
    /// The row each copy of a component inside a list item shows, by the copy's name.
    var rows: [String: AnyJSON] = [:]
    /// What each list's provider reads from the inputs, by the name it runs under for that list.
    var inputs: [String: [String: AnyJSON]] = [:]
}

/// Renders component files, keeps each one's own state, and tracks which are open.
@MainActor
final class ComponentRuntime: ObservableObject {
    @Published private(set) var arrangements: Arrangements = [:]
    @Published private(set) var workspaces: [String: WorkspacePlan] = [:]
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

    private var requests: [String: [String: UUID]] = [:]

    func beginRequest(_ component: String, key: String) -> UUID {
        let id = UUID()
        requests[component, default: [:]][key] = id
        return id
    }

    func finishRequest(_ component: String, key: String, ticket: UUID) -> Bool {
        guard requests[component]?[key] == ticket else { return false }
        requests[component]?[key] = nil
        return true
    }

    // Keep the order of arrow, completion and submit while the workers render
    // a new field value. Never apply those keys to the previous set of rows.
    private struct ListKey {
        var provider: String
        var inputs: [String: AnyJSON]
        var perform: () -> Void
    }
    private var listKeys: [ListKey] = []

    func cancelListKeys() { listKeys.removeAll() }

    func enqueueIfRendering(_ provider: String, inputs: [String: AnyJSON], needsRows: Bool,
                            perform: @escaping () -> Void) -> Bool {
        guard !inputs.isEmpty, rendered[provider]?.input != inputs,
              needsRows || listKeys.contains(where: { $0.provider == provider && $0.inputs == inputs }) else { return false }
        listKeys.append(ListKey(provider: provider, inputs: inputs, perform: perform))
        return true
    }

    private func deliverListKeys() {
        guard !listKeys.isEmpty else { return }
        let ready = listKeys.filter { rendered[$0.provider]?.input == $0.inputs }
        listKeys.removeAll { rendered[$0.provider]?.input == $0.inputs }
        for key in ready { key.perform() }
    }

    @Published private(set) var generation = 0
    func reset() {
        generation &+= 1
        cancelListKeys()
        requests.removeAll()
        retryTask?.cancel()
        retryTask = nil
        retried.removeAll()
        engineRetries = 0
        latest = nil
        errors = [:]
        settled = false
        rendered = [:]
        trees = [:]
        items = [:]
        conditions = [:]
        arrangements = [:]
        workspaces = [:]
        local = [:]
        holds = [:]
        closeAll()
    }

    private var latest: RenderInput?
    /// What each component last rendered from. It renders again only when this changes.
    private var rendered: [String: Inputs] = [:]
    /// Inputs already retried once after a transient worker timeout or startup failure.
    private var retried: [String: Inputs] = [:]
    private var engineRetries = 0
    private var retryTask: Task<Void, Never>?
    private var loop: Task<Void, Never>?
    private var dirty = false
    private let decoder = JSONDecoder()

    private static func isTransientWorkerError(_ message: String) -> Bool {
        message == "Script timed out." || message == "Component worker failed to start."
    }

    private func scheduleRetry(after delay: Duration) {
        retryTask?.cancel()
        let started = generation
        retryTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self, self.generation == started else { return }
            self.retryTask = nil
            self.schedule()
        }
    }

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
        var workspace: WorkspacePlan?
        var arrangements: Arrangements?
        var items: [AnyJSON]?
    }

    /// Renders whatever the new input changes. Updates arriving meanwhile are coalesced.
    func update(_ input: RenderInput) async {
        latest = input
        engineRetries = 0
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
                self.deliverListKeys()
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
        requests[name] = nil
        guard local[name] != nil else { return }
        local[name] = nil
        schedule()
    }

    private func inputs(_ name: String, _ input: RenderInput) -> Inputs? {
        guard let source = input.sources[name] else { return nil }
        var state = input.state.slice(definition(LayoutDocument.baseType(name))?.uses ?? [],
                                      componentName: LayoutDocument.baseType(name))
        if input.inactiveAddressClients.contains(name), state["address"] != nil {
            state["address"] = ["editing": false, "mode": "navigate", "text": "", "query": "", "focus": 0, "pageId": .null]
        }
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
        let started = generation
        var changed: [String: Inputs] = [:]
        for name in input.sources.keys {
            if let next = inputs(name, input), rendered[name] != next { changed[name] = next }
        }
        let gone = Set(rendered.keys).subtracting(input.sources.keys)
        guard !changed.isEmpty || !gone.isEmpty else { settled = true; return }
        var workspaces = self.workspaces
        var nextLayouts = self.arrangements
        var trees = self.trees, conditions = self.conditions, errors = self.errors, items = self.items
        for (owner, old) in rendered where gone.contains(owner) {
            for panel in old.input["$containers"]?.array ?? [] {
                if let id = panel["id"]?.string { nextLayouts[id] = nil }
            }
        }
        for name in gone {
            workspaces[name] = nil
            close(name)
            resetLocal(name)
            holds = holds.filter { $0.value != name }
            retried[name] = nil
            trees[name] = nil; conditions[name] = nil; errors[name] = nil; rendered[name] = nil; items[name] = nil
        }
        // Native controls draw in Swift; only component files go to the sandbox.
        for (name, next) in changed where NativeControls.isNativeSource(next.source) {
            let type = String(next.source.dropFirst(NativeControls.sourcePrefix.count))
            rendered[name] = next
            retried[name] = nil
            trees[name] = NativeControls.render(type, props: next.props, state: next.state)
            conditions[name] = false
            errors[name] = nil
            items[name] = nil
        }
        let scripted = changed.filter { !NativeControls.isNativeSource($0.value.source) }
        var retryDelay: Duration?
        do {
            let rows = scripted.isEmpty ? [] : try await ScriptSandbox.shared.run(scripted.map { job($0.key, $0.value, mode: "render") })
            guard started == generation else { return }
            errors["engine"] = nil
            engineRetries = 0
            for row in rows {
                guard let name = row["id"] else { continue }
                let clearContainers = {
                    for panel in self.rendered[name]?.input["$containers"]?.array ?? [] {
                        if let id = panel["id"]?.string { nextLayouts[id] = nil }
                    }
                }
                if let value = row["value"] {
                    clearContainers()
                    workspaces[name] = nil
                    rendered[name] = changed[name]
                    retried[name] = nil
                    trees[name] = nil
                    conditions[name] = nil
                    errors[name] = nil
                    items[name] = nil
                    do {
                        let result = try decoder.decode(Rendered.self, from: Data(value.utf8))
                        trees[name] = result.tree ?? Piece(kind: "column")
                        conditions[name] = result.conditions.contains(true)
                        items[name] = result.items
                        workspaces[name] = result.workspace
                        if let layouts = result.arrangements {
                            for container in changed[name]?.input["$containers"]?.array ?? [] {
                                if let id = container["id"]?.string { nextLayouts[id] = layouts[id] }
                            }
                        }
                    } catch {
                        errors[name] = "render returned pieces Aria doesn’t understand."
                    }
                } else {
                    let message = row["error"] ?? "Failed."
                    // Keep the previous items visible and retry once on transient worker timeouts or startup glitches.
                    if Self.isTransientWorkerError(message), let next = changed[name], retried[name] != next {
                        retried[name] = next
                        retryDelay = .milliseconds(150)
                        continue
                    }
                    clearContainers()
                    workspaces[name] = nil
                    rendered[name] = changed[name]
                    trees[name] = nil
                    conditions[name] = nil
                    items[name] = nil
                    errors[name] = message
                }
            }
        } catch {
            errors["engine"] = error.localizedDescription
            if engineRetries < 2 {
                engineRetries += 1
                retryDelay = .milliseconds(350)
            }
        }
        guard started == generation else { return }
        if self.arrangements != nextLayouts { self.arrangements = nextLayouts }
        if self.workspaces != workspaces { self.workspaces = workspaces }
        if self.trees != trees { self.trees = trees }
        if self.conditions != conditions { self.conditions = conditions }
        if self.errors != errors { self.errors = errors }
        if self.items != items { self.items = items }
        settled = true
        if let retryDelay { scheduleRetry(after: retryDelay) }
    }

    /// Runs a function from a component file and returns what it asked for. `action` is the
    /// fn action: a button's (by index) or one the spec keeps (by path). `event` is what
    /// happened, like the text typed or what was dropped.
    func call(_ name: String, _ action: PieceAction, event: AnyJSON? = nil, keyItem: AnyJSON? = nil) async -> [PieceAction] {
        guard var input = latest else { return [] }
        // A named command or shortcut belongs to its component. Only rendered
        // closures need a displayed snapshot, and they must never use a fallback.
        if action.index == nil, input.sources[name] == nil {
            let type = LayoutDocument.baseType(name)
            guard definition(type) != nil else { return [] }
            input.sources[name] = input.actionSources[type]
        }
        guard let inputs = inputs(name, input) else { return [] }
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
        if let keyItem { job["keyItem"] = keyItem.foundation }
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

extension RenderInput {
    mutating func addArrangements(in document: LayoutDocument, hidden: Set<String>, components: [ComponentDefinition],
                                  bounds: CGRect = .zero, natural: (LayoutNode) -> CGSize = { _ in .zero }) {
        let providers = Set(components.filter(\.isLayoutProvider).map(\.type))
        guard !providers.isEmpty else { return }
        let frames = WindowFrames(document, in: bounds, hidden: hidden, natural: natural)
        var containers: [String: [AnyJSON]] = [:]
        for panel in document.panels {
            guard let name = panel.panel?.layoutProvider, providers.contains(name) else { continue }
            let nodes = panel.children.filter { $0.role != .hover && !hidden.contains($0.id) }
            let children: [AnyJSON] = nodes.map { child in
                ["id": AnyJSON(child.id), "type": AnyJSON(child.type),
                 "width": child.layout.width.map(AnyJSON.number) ?? .null,
                 "height": child.layout.height.map(AnyJSON.number) ?? .null]
            }
            let rect = frames.frames[panel.id] ?? .zero
            let area: AnyJSON = ["id": AnyJSON(panel.id), "children": .array(children),
                "width": AnyJSON(Double(rect.width)), "height": AnyJSON(Double(rect.height)),
                "spacing": AnyJSON(Double(panel.settings.spacing)), "splitRatio": AnyJSON(Double(panel.settings.splitRatio))]
            containers[name, default: []].append(area)
        }
        for (name, list) in containers { inputs[name, default: [:]]["$containers"] = .array(list) }
    }
}
