import AppKit
import CoreServices
import WebKit

enum BrowserStylePreset: String, CaseIterable, Identifiable, Sendable {
    case arc
    case chrome

    var id: String { rawValue }
    var fileName: String { self == .arc ? "standard-layout.json" : "chrome-layout.json" }
}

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
    /// Add-ons a style installs beside the ones its layout places. Chrome style
    /// edits the address in its toolbar, so it has no floating Omnibox.
    @Published private(set) var document = LayoutDocument(root: [])
    @Published private(set) var userComponents: [ComponentDefinition] = []
    /// Each loaded component's source, by component name.
    @Published private(set) var sources: [String: String] = [:]
    @Published private(set) var componentErrors: [String: String] = [:]
    @Published private(set) var fileError: String?
    @Published private(set) var hasConfigReadError = false
    @Published private(set) var hasLoadedComponents = false
    @Published private(set) var directory: URL
    @Published private(set) var isWatchingComponents = false

    /// What shows over web pages: the autofill list and the video control. See `PageContentLayout`.
    @Published private(set) var pageContent = PageContentLayout.defaultDocument {
        didSet { renderedPageContent = PageContentLayout.forRendering(pageContent) }
    }
    private(set) var renderedPageContent = PageContentLayout.forRendering(PageContentLayout.defaultDocument)

    let bundledFiles: [String]
    private let defaults: URL?
    var configURL: URL { directory.appendingPathComponent("ui-config.json") }
    var pageContentURL: URL { directory.appendingPathComponent(PageContentLayout.fileName) }
    var componentsURL: URL { directory.appendingPathComponent("Components", isDirectory: true) }
    private var fileSources: [String: String] = [:]
    private var unreadableFiles: [String] = []
    private var componentTask: Task<Void, Never>?
    private var componentsWatcher: DirectoryEventWatcher?
    private var watcherDebounceTask: Task<Void, Never>?

    init(directory: URL? = nil, defaults: URL? = Bundle.main.url(forResource: "PanelDefaults", withExtension: nil)) {
        self.defaults = defaults
        bundledFiles = defaults.map {
            (try? FileManager.default.contentsOfDirectory(atPath: $0.appendingPathComponent("Components").path))?
                .filter { $0.hasSuffix(".js") }.sorted() ?? []
        } ?? []
        self.directory = directory ?? ProfileStore.shared.activeDirectory
        loadCurrentDirectory()
    }

    func switchDirectory(to newDirectory: URL) {
        guard newDirectory != directory else { return }
        stopWatchingComponents()
        componentTask?.cancel()
        componentTask = nil
        fileSources = [:]
        unreadableFiles = []
        userComponents = []
        sources = [:]
        componentErrors = [:]
        fileError = nil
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

    /// Reads the profile's layout. A new profile, or one whose layout is from another version,
    /// starts from the standard layout; saving backs up the file it replaces.
    private func loadCurrentDirectory() {
        do {
            guard let defaults else { throw CocoaError(.fileNoSuchFile) }
            document = try LayoutDocument.read(from: defaults.appendingPathComponent("ui-config.json"))
            try FileManager.default.createDirectory(at: componentsURL, withIntermediateDirectories: true)
            if let types = try? Data(contentsOf: defaults.appendingPathComponent("aria.d.ts")) {
                try? types.write(to: directory.appendingPathComponent("aria.d.ts"), options: .atomic)
            }
            switch Self.storedConfig(at: configURL) {
            case .version(LayoutDocument.currentVersion):
                document = try LayoutDocument.read(from: configURL)
            case .version:
                // A layout from another version of Aria: start over, keeping the old files as backups.
                let fm = FileManager.default
                let backup = directory.appendingPathComponent("Components.backup.\(Int(Date().timeIntervalSince1970))")
                if !fm.fileExists(atPath: backup.path) { try fm.moveItem(at: componentsURL, to: backup) }
                try installComponents()
                try save(try layout(.arc), allowOverwriteAfterBackup: true)
            case .missing:
                try installComponents()
                try save(try layout(.arc), allowOverwriteAfterBackup: true)
            case .unreadable(let message):
                fileError = message
                hasConfigReadError = true
            }
        } catch {
            fileError = error.localizedDescription
            hasConfigReadError = true
        }
        pageContent = Self.readPageContent(at: pageContentURL)
        reloadComponents()
        startWatchingComponents()
    }

    /// The saved page content layout, or the default one when there's none, or it's from another version.
    private static func readPageContent(at url: URL) -> LayoutDocument {
        guard let data = try? Data(contentsOf: url),
              let document = try? JSONDecoder().decode(LayoutDocument.self, from: data),
              (try? document.validate(pageContent: true)) != nil else { return PageContentLayout.defaultDocument }
        return document
    }

    func savePageContent(_ edited: LayoutDocument) throws {
        try edited.validate(pageContent: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(edited).write(to: pageContentURL, options: .atomic)
        pageContent = edited
    }

    /// The bundled Arc or Chrome layout.
    func layout(_ preset: BrowserStylePreset) throws -> LayoutDocument {
        guard let defaults else { throw CocoaError(.fileNoSuchFile) }
        return try LayoutDocument.read(from: defaults.appendingPathComponent(preset.fileName))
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

    /// Applies the Arc or Chrome layout, installing the bundled components it places.
    /// Backs up the current `ui-config.json` first.
    func applyStylePreset(_ preset: BrowserStylePreset, allowOverwriteAfterBackup: Bool = false) throws {
        let layout = try layout(preset)
        if document != layout { backupConfigIfPresent() }
        try installComponents(for: layout)
        try save(layout, allowOverwriteAfterBackup: allowOverwriteAfterBackup)
        reloadComponents()
    }

    /// Recovery path: backs up the current config and restores the Arc default layout with a WebView.
    func resetToDefaultLayout() throws {
        try applyStylePreset(.arc, allowOverwriteAfterBackup: true)
    }

    /// Supply missing bundled files while preserving profile-specific edits.
    func installComponents(named names: [String]? = nil) throws {
        guard let bundled = defaults?.appendingPathComponent("Components") else { throw CocoaError(.fileNoSuchFile) }
        let fm = FileManager.default
        try fm.createDirectory(at: componentsURL, withIntermediateDirectories: true)
        let files = names ?? bundledFiles
        for file in files {
            let target = componentsURL.appendingPathComponent(file)
            if !fm.fileExists(atPath: target.path) {
                try fm.copyItem(at: bundled.appendingPathComponent(file), to: target)
            }
        }
    }

    /// Restores a bundled component file back to its default version shipped with Aria.
    func resetBundledComponent(named fileName: String) throws {
        guard let bundled = defaults?.appendingPathComponent("Components").appendingPathComponent(fileName) else {
            throw CocoaError(.fileNoSuchFile)
        }
        let fm = FileManager.default
        let original = try Data(contentsOf: bundled)
        try fm.createDirectory(at: componentsURL, withIntermediateDirectories: true)
        let target = componentsURL.appendingPathComponent(fileName)
        try original.write(to: target, options: .atomic)
        reloadComponents()
    }

    /// Moves a component file to the Trash and reloads the component catalog.
    func removeComponentFile(named fileName: String) throws {
        let target = componentsURL.appendingPathComponent(fileName)
        guard FileManager.default.fileExists(atPath: target.path) else { return }
        try FileManager.default.trashItem(at: target, resultingItemURL: nil)
        reloadComponents()
    }

    /// Installs the bundled components `document` places that aren't installed yet.
    func installComponents(for document: LayoutDocument) throws {
        let available = Set(bundledFiles)
        let needed = Set(document.allNodes.map { "\($0.type).js" } + Self.alwaysInstalled).filter(available.contains)
        if !needed.isEmpty { try installComponents(named: needed.sorted()) }
    }

    /// Component files every layout gets, since the library's presets are made from them.
    static let alwaysInstalled = [
        "Button.js", "Text.js", "Field.js", "Picker.js", "Divider.js", "Suggestions.js",
    ]

    private enum StoredConfig {
        case missing
        case version(Int)
        case unreadable(String)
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

    func save(_ edited: LayoutDocument, allowOverwriteAfterBackup: Bool = false) throws {
        try edited.validate()
        let diskState = Self.storedConfig(at: configURL)
        let isProtected: Bool = {
            if hasConfigReadError { return true }
            switch diskState {
            case .missing:
                return false
            case .unreadable:
                return true
            case .version(let version):
                return version != LayoutDocument.currentVersion
            }
        }()
        if isProtected {
            guard allowOverwriteAfterBackup else {
                let message = "ui-config.json couldn’t be read or uses a different version, so Aria didn’t overwrite it. Fix the file or choose Back Up & Replace."
                fileError = message
                hasConfigReadError = true
                throw NSError(domain: "Aria.LayoutStore", code: 10, userInfo: [NSLocalizedDescriptionKey: message])
            }
            guard backupConfigIfPresent() != nil || !FileManager.default.fileExists(atPath: configURL.path) else {
                throw CocoaError(.fileWriteUnknown)
            }
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(edited).write(to: configURL, options: .atomic)
        document = edited
        fileError = nil
        hasConfigReadError = false
    }

    /// What a name opens: a component, something built in, or a panel ("panel:<id>") placed in the layout.
    func definition(for name: String) -> ComponentDefinition? {
        Self.definition(for: name, in: document, components: userComponents)
            ?? Self.definition(for: name, in: renderedPageContent, components: userComponents)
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
                return ListSource(rawValue: String(name.dropFirst(LayoutDocument.listPrefix.count))).map(ComponentCatalog.list)
            }
            if let id = LayoutDocument.panelID(name) {
                guard let owner = document.node(id), owner.isPanel else { return nil }
                return ComponentCatalog.panel(owner)
            }
            if let instance = LayoutDocument.instance(name) {
                guard let node = document.node(instance.id), node.isInstance, node.type == instance.type,
                      let base = components.first(where: { $0.type == instance.type }) else { return nil }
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
    /// An instanced component renders only as its instances.
    nonisolated static func renderSources(_ sources: [String: String], in document: LayoutDocument,
                                          components: [ComponentDefinition]) -> [String: String] {
        let instanced = Set(components.filter(\.instanced).map(\.type))
        var result = sources.filter { !instanced.contains($0.key) }
        let inRows = rowComponentIDs(in: document)
        for node in document.allNodes where node.isInstance && !inRows.contains(node.id) {
            if let source = sources[node.type] { result[node.name] = source }
        }
        return result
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
        userComponents.filter { !$0.instanced && isActive($0) } + instanceDefinitions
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
        activeComponents + panelDefinitions
    }

    /// Instances placed to show `content`, like the Fields showing the address.
    func nodes(showing content: String) -> [LayoutNode] {
        document.allNodes.filter { $0.isInstance && $0.props?["content"]?.string == content }
    }

    /// Lists placed showing `source`.
    func lists(of source: ListSource) -> [LayoutNode] {
        document.allNodes.filter { $0.isList && $0.listSettings.source == source }
    }

    /// Whether something in the layout answers a command that only components answer: a component
    /// that handles it, or a field or list Aria opens for it.
    func canAnswer(_ command: String) -> Bool {
        if activeComponents.contains(where: { $0.handles[command] != nil }) { return true }
        switch command {
        case "editAddress": return !nodes(showing: "address").isEmpty
        case "find": return !nodes(showing: "find").isEmpty
        case "downloads": return !nodes(showing: "downloads").isEmpty || !lists(of: .downloads).isEmpty
        default: return false
        }
    }

    var activePageScripts: [ComponentPageScript] {
        activeComponents.flatMap(\.pageScripts).filter(\.isRunnable)
    }

    /// Rereads the component files from disk.
    func reloadComponents() {
        let loaded: (files: [String: String], unreadable: [String])
        do {
            loaded = try Self.readFiles(in: componentsURL)
        } catch {
            componentErrors = ["Components": error.localizedDescription]
            hasLoadedComponents = true
            return
        }
        guard loaded.files != fileSources || loaded.unreadable != unreadableFiles || componentTask == nil else {
            hasLoadedComponents = true
            return
        }
        fileSources = loaded.files
        unreadableFiles = loaded.unreadable
        componentTask?.cancel()
        if loaded.files.isEmpty {
            userComponents = []
            sources = [:]
            componentErrors = Dictionary(uniqueKeysWithValues: loaded.unreadable.map { ($0, "Can’t be read as UTF-8 text.") })
            BrowserInternalPage.registerComponentPages([])
            hasLoadedComponents = true
            return
        }
        componentTask = Task { [weak self, files = loaded.files, unreadable = loaded.unreadable, directory = componentsURL] in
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
            self.userComponents = definitions
            self.sources = sources
            self.componentErrors = errors
            BrowserInternalPage.registerComponentPages(definitions)
            self.hasLoadedComponents = true
        }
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
        let result = try await engine.callAsyncJavaScript(Self.evaluate, arguments: ["jobs": jobs],
                                                          in: nil, contentWorld: .defaultClient)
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

    // Kept free of backticks and dollar-brace, since it sits inside a template literal.
    private static let evaluate = #"""
    const code = `
    "use strict";
    const SECTIONS = ["tabs", "bookmarks", "downloads", "history", "page", "settings", "profiles", "db", "passwords", "console", "notices", "address"];
    const prop = {
      number: (value = 0, options = {}) => ({ kind: "number", default: value, ...options }),
      choice: (options, value, extra = {}) => ({ kind: "choice", options, default: value ?? options[0], ...extra }),
      toggle: (value = false, options = {}) => ({ kind: "toggle", default: value, ...options }),
      text: (value = "", options = {}) => ({ kind: "text", default: value, ...options }),
    };
    const hover = (options = {}) => ({ kind: "hover", edge: "left", size: 6, ...options });
    const button = (options = {}) => ({ kind: "button", ...options });
    const shortcut = keys => ({ kind: "shortcut", keys: String(keys) });
    const when = test => ({ kind: "when", test });
    const stack = kind => (children = [], options = {}) => ({ kind, children, ...options });
    const piece = kind => (options = {}) => ({ kind, ...options });
    const target = kind => name => ({ kind, target: name == null ? "" : String(name) });
    const makeAction = (kind, name, arg) => {
      const out = { kind, target: name == null ? "" : String(name) };
      if (arg !== undefined) out.arg = arg;
      return out;
    };
    const codeString = code => typeof code === "function" ? "(" + code.toString() + ")(typeof aria !== 'undefined' ? aria : undefined);" : String(code ?? "");
    const makeSDK = emit => Object.freeze({
      downloads: Object.freeze({
        open: id => emit("command", "openDownload", String(id)),
        reveal: id => emit("command", "revealDownload", String(id)),
        cancel: id => emit("command", "cancelDownload", String(id)),
        retry: id => emit("command", "retryDownload", String(id)),
        copyPath: id => emit("command", "copyDownloadPath", String(id)),
        copySource: id => emit("command", "copyDownloadSource", String(id)),
        openFolder: () => emit("command", "openDownloadsFolder"),
        toggle: () => emit("command", "downloads"),
      }),
      history: Object.freeze({
        open: () => emit("command", "history"),
        refresh: limit => emit("command", "refreshHistory", limit == null ? undefined : Number(limit)),
      }),
      tabs: Object.freeze({
        new: address => emit("command", "newTab", address == null ? undefined : String(address)),
        open: address => emit("openTab", String(address)),
        close: id => emit("command", "closeTab", id == null ? undefined : String(id)),
        reopen: () => emit("command", "reopenTab"),
        select: id => emit("command", "selectTab", String(id)),
        selectItem: index => emit("command", "selectItem", Number(index)),
        move: (id, before) => emit("command", "moveTab", before == null ? { id: String(id) } : { id: String(id), before: String(before) }),
        mute: id => emit("command", "muteTab", id == null ? undefined : String(id)),
        bookmark: id => emit("command", "bookmarkTab", id == null ? undefined : String(id)),
        unpin: id => emit("command", "unpinTab", String(id)),
      }),
      bookmarks: Object.freeze({
        open: id => emit("command", "openBookmark", String(id)),
        edit: id => emit("command", "editBookmark", String(id)),
        copy: id => emit("command", "copyBookmark", String(id)),
        remove: id => emit("command", "removeBookmark", String(id)),
      }),
      page: Object.freeze({
        navigate: address => emit("navigate", String(address)),
        back: () => emit("command", "back"),
        forward: () => emit("command", "forward"),
        reload: () => emit("command", "reload"),
        stop: () => emit("command", "stop"),
        retry: () => emit("command", "retry"),
        zoomIn: () => emit("command", "zoomIn"),
        zoomOut: () => emit("command", "zoomOut"),
        resetZoom: () => emit("command", "resetZoom"),
        copyLink: () => emit("command", "copyLink"),
        togglePermission: kind => emit("command", "togglePermission", String(kind)),
        find: (query, options) => emit("command", "find", query === undefined ? undefined : (options ? { query: String(query), backwards: Boolean(options.backwards) } : String(query))),
        findNext: () => emit("command", "findNext"),
        findPrevious: () => emit("command", "findPrevious"),
        clearFind: () => emit("command", "clearFind"),
        editAddress: () => emit("command", "editAddress"),
        eval: (code, tabId) => emit("command", "evalPage", tabId == null ? { code: codeString(code) } : { code: codeString(code), tabId: String(tabId) }),
      }),
      profiles: Object.freeze({
        switch: id => emit("command", "switchProfile", String(id)),
        open: () => emit("command", "openProfiles"),
      }),
      db: Object.freeze({
        refresh: () => emit("command", "refreshDatabase"),
        query: (id, sql, params, limit) => {
          const payload = { id: String(id), sql: String(sql) };
          if (Array.isArray(params)) payload.params = json(params);
          if (limit != null) payload.limit = Number(limit);
          return emit("command", "queryDatabase", payload);
        },
        exec: (sql, params, refreshQueryId) => {
          const payload = { sql: String(sql) };
          if (Array.isArray(params)) payload.params = json(params);
          if (refreshQueryId != null) payload.refreshQueryId = String(refreshQueryId);
          return emit("command", "executeDatabase", payload);
        },
        clearQuery: id => emit("command", "clearDatabaseQuery", String(id)),
        set: (namespace, key, value) => emit("command", "setDatabaseKV", { namespace: String(namespace), key: String(key), value: json(value) }),
        remove: (namespace, key) => emit("command", "removeDatabaseKV", { namespace: String(namespace), key: String(key) }),
        clear: namespace => emit("command", "clearDatabaseKV", String(namespace)),
        setSetting: (key, value) => emit("command", "setDatabaseSetting", { key: String(key), value: String(value ?? "") }),
        openFolder: () => emit("command", "openDatabaseFolder"),
      }),
      passwords: Object.freeze({
        refresh: () => emit("command", "refreshPasswords"),
        save: payload => emit("command", "savePassword", json(payload)),
        fill: id => emit("command", "fillPassword", String(id)),
        copyPassword: id => emit("command", "copyPassword", String(id)),
        copyUsername: id => emit("command", "copyPasswordUsername", String(id)),
        remove: id => emit("command", "deletePassword", String(id)),
      }),
      settings: Object.freeze({
        open: section => emit("command", "settings", section == null ? undefined : String(section)),
        toggleQuick: () => emit("command", "quickSettings"),
        setBezelStyle: id => emit("command", "setBezelStyle", String(id)),
        setSearchEngine: id => emit("command", "setSearchEngine", String(id)),
        makeDefaultBrowser: () => emit("command", "makeDefaultBrowser"),
      }),
      console: Object.freeze({
        toggle: () => emit("command", "console"),
        clear: () => emit("command", "clearConsole"),
        copy: () => emit("command", "copyConsole"),
      }),
      notices: Object.freeze({
        show: options => {
          const o = options && typeof options === "object" ? options : { title: String(options ?? "") };
          const payload = {
            id: o.id == null ? undefined : String(o.id),
            title: String(o.title ?? ""),
            message: String(o.message ?? ""),
            icon: o.icon == null ? undefined : String(o.icon),
            status: o.status == null ? undefined : String(o.status),
            duration: o.duration == null ? undefined : Number(o.duration),
            source: o.source == null ? undefined : String(o.source),
          };
          if (Array.isArray(o.actions)) {
            payload.actions = o.actions.filter(Boolean).map((item, idx) => {
              const rawAction = item.action;
              let actions;
              if (rawAction != null) {
                const list = Array.isArray(rawAction) ? rawAction : [rawAction];
                actions = list.filter(a => a != null).map(a => {
                  if (typeof a === "function") throw Error("Notice button actions must be SDK action objects (like sdk.db.set(...) or open(...)), not functions.");
                  return action(a, []);
                });
              }
              return {
                id: item.id == null ? String(idx) : String(item.id),
                label: String(item.label ?? ""),
                primary: Boolean(item.primary),
                destructive: Boolean(item.destructive),
                actions,
              };
            });
          }
          return emit("command", "showNotice", json(payload));
        },
        dismiss: id => emit("command", "dismissNotice", String(id)),
        respond: (id, actionId) => emit("command", "respondNotice", { id: String(id), actionId: String(actionId) }),
        clear: () => emit("command", "clearNotices"),
      }),
      clipboard: Object.freeze({
        copy: text => emit("command", "copy", String(text ?? "")),
      }),
      window: Object.freeze({
        customize: () => emit("command", "customize"),
        setAccent: (hex, tabId) => emit("command", "setAccent", tabId == null ? (hex == null ? null : String(hex)) : { color: hex == null ? null : String(hex), tabId: String(tabId) }),
      }),
      components: Object.freeze({
        open: name => emit("open", name),
        close: name => emit("close", name),
        toggle: name => emit("toggle", name),
      }),
      address: Object.freeze({
        edit: text => emit("command", "editAddress", text == null ? undefined : String(text)),
        type: text => emit("command", "typeAddress", text == null ? undefined : String(text)),
        select: index => emit("command", "selectAddressSuggestion", index == null ? undefined : Number(index)),
        key: name => emit("command", "addressKey", String(name)),
        submit: text => emit("command", "submitAddress", text == null ? undefined : String(text)),
        blur: () => emit("command", "blurAddress"),
        end: () => emit("command", "endAddress"),
      }),
    });
    const sdk = makeSDK(makeAction);
    const api = {
      prop, hover, button, shortcut, when, sdk,
      row: stack("row"), column: stack("column"), layers: stack("layers"),
      scroll: (children = [], options = {}) => ({ kind: "scroll", children, direction: "column", ...options }),
      spacer: piece("spacer"), divider: piece("divider"),
      text: (value, options = {}) => ({ kind: "text", text: String(value), ...options }),
      icon: (name, options = {}) => ({ kind: "icon", icon: String(name), ...options }),
      favicon: (src, options = {}) => ({ kind: "favicon", src: src == null ? "" : String(src), ...options }),
      progress: (value, options = {}) => ({ kind: "progress", ...(value == null ? {} : { value: Number(value) }), ...options }),
      textField: (options = {}) => ({ kind: "textField", ...options }),
      switchControl: (options = {}) => ({ kind: "switch", ...options }),
      dragRegion: piece("dragRegion"),
      open: target("open"), close: target("close"), toggle: target("toggle"),
      run: (command, arg) => ({ kind: "command", target: String(command), arg }),
      set: (key, value) => ({ kind: "set", target: String(key), arg: value }),
      openTab: address => ({ kind: "openTab", target: String(address) }),
      navigate: address => ({ kind: "navigate", target: String(address) }),
      defineComponent: spec => spec,
    };
    function load(source) {
      const body = source.replace(/^\\s*export\\s+default\\s+/m, "return ");
      const spec = Function(...Object.keys(api), '"use strict";\\n' + body)(...Object.values(api));
      if (!spec || typeof spec !== "object" || typeof spec.name !== "string") throw Error("Export defineComponent({ name: ... }).");
      const activate = spec.activate ?? [];
      if (!Array.isArray(activate) || activate.some(item => !item || typeof item.kind !== "string")) {
        throw Error("activate is a list made with hover(), shortcut() and when().");
      }
      return { ...spec, activate };
    }
    function json(value) {
      if (value === undefined) return null;
      return JSON.parse(JSON.stringify(value));
    }
    function specAction(value, path) {
      if (value == null) return undefined;
      if (typeof value === "function") return { kind: "fn", target: path };
      return action(value, []);
    }
    function specActions(map, prefix) {
      if (map == null) return undefined;
      if (typeof map !== "object") throw Error(prefix + " maps names to actions.");
      const out = {};
      for (const [key, value] of Object.entries(map)) out[key] = specAction(value, prefix + "/" + key);
      return out;
    }
    function specPageScripts(list) {
      if (list == null) return undefined;
      if (!Array.isArray(list)) throw Error("pageScripts is a list of { matches, runAt, frames, code }.");
      return list.map((item, index) => {
        if (!item || typeof item !== "object") throw Error("pageScripts[" + index + "] must be an object.");
        const matches = item.matches == null ? undefined : (Array.isArray(item.matches) ? item.matches.map(String) : [String(item.matches)]);
        return {
          id: item.id == null ? undefined : String(item.id),
          matches,
          runAt: item.runAt == null ? undefined : String(item.runAt),
          frames: item.frames == null ? undefined : String(item.frames),
          code: codeString(item.code),
        };
      });
    }
    function describe(spec) {
      const props = Object.entries(spec.props ?? {}).map(([name, p]) => ({ name, ...p }));
      const activate = spec.activate.map(({ test, ...rest }) => rest);
      if (spec.uses != null && !Array.isArray(spec.uses)) throw Error("uses is a list, like [\\"tabs\\", \\"page\\"].");
      if (spec.local != null && typeof spec.local !== "object") throw Error("local is an object of starting values.");
      if (spec.presets != null && !Array.isArray(spec.presets)) throw Error("presets is a list of { title, props }.");
      return { ...spec, props, activate,
               presets: spec.presets == null ? undefined : json(spec.presets),
               keys: specActions(spec.keys, "keys"), handles: specActions(spec.handles, "handles"),
               pageScripts: specPageScripts(spec.pageScripts),
               onPageEvent: specActions(spec.onPageEvent, "onPageEvent"),
               onOpen: specAction(spec.onOpen, "onOpen"), onClose: specAction(spec.onClose, "onClose"),
               uses: spec.uses == null ? undefined : spec.uses.map(String),
               local: spec.local == null ? undefined : json(spec.local),
               hasRender: typeof spec.render === "function" };
    }
    function padding(value) {
      if (typeof value === "number") return [value, value];
      if (Array.isArray(value) && value.length === 2) return value.map(Number);
      throw Error("padding is a number or [horizontal, vertical].");
    }
    function action(value, fns) {
      if (typeof value === "function") { fns.push(value); return { kind: "fn", target: "", index: fns.length - 1 }; }
      if (typeof value === "string") return { kind: "command", target: value };
      if (value && typeof value.kind === "string") {
        const out = { kind: value.kind, target: String(value.target ?? "") };
        if (value.arg !== undefined) out.arg = json(value.arg);
        return out;
      }
      throw Error("An action is a command name, run(), set(), open(), close(), toggle() or a function.");
    }
    const stringKeys = ["text", "icon", "label", "help", "style", "align", "direction", "color", "background",
      "hoverBackground", "border", "drag", "weight", "truncate", "bind", "placeholder", "src", "followEnd"];
    const numberKeys = ["spacing", "size", "width", "height", "badge", "minWidth", "maxWidth", "minHeight", "maxHeight",
      "cornerRadius", "opacity", "lineLimit", "value", "focusKey"];
    const boolKeys = ["grow", "enabled", "active", "hoverGroup", "showOnHover", "monospaced", "autofocus", "selectAll", "secure",
      "on", "indicators"];
    const actionKeys = ["action", "onDrop", "onSubmit", "onChange", "onFocus", "onBlur"];
    function menuItem(item, fns) {
      if (item === "divider") return { divider: true };
      if (!item || typeof item !== "object") throw Error("A menu item is { label, action } or \\"divider\\".");
      const out = { label: String(item.label ?? "") };
      if (item.icon != null) out.icon = String(item.icon);
      if (item.action != null) out.action = action(item.action, fns);
      if (item.destructive != null) out.destructive = Boolean(item.destructive);
      if (item.enabled != null) out.enabled = Boolean(item.enabled);
      return out;
    }
    function tree(node, fns) {
      if (node == null || node === false || node === true) return null;
      if (typeof node === "string" || typeof node === "number") return { kind: "text", text: String(node) };
      if (Array.isArray(node)) return { kind: "column", children: node.flat(Infinity).map(child => tree(child, fns)).filter(Boolean) };
      if (typeof node !== "object" || typeof node.kind !== "string") throw Error("render returned something that isn't a piece.");
      const out = { kind: node.kind };
      for (const key of stringKeys) if (node[key] != null) out[key] = String(node[key]);
      for (const key of numberKeys) {
        const value = Number(node[key]);
        if (node[key] != null && Number.isFinite(value)) out[key] = value;
      }
      for (const key of boolKeys) if (node[key] != null) out[key] = Boolean(node[key]);
      for (const key of actionKeys) if (node[key] != null) out[key] = action(node[key], fns);
      if (node.onKey != null) {
        out.onKey = {};
        for (const [key, value] of Object.entries(node.onKey)) if (value != null) out.onKey[key] = action(value, fns);
      }
      if (node.menu != null) out.menu = [node.menu].flat(Infinity).filter(item => item != null && item !== false).map(item => menuItem(item, fns));
      if (node.padding != null) out.padding = padding(node.padding);
      if (node.popover != null) out.popover = [tree(node.popover, fns)].filter(Boolean);
      if (node.dropdown != null && node.dropdown !== false) out.dropdown = [tree(node.dropdown, fns)].filter(Boolean);
      if (node.children != null) out.children = [node.children].flat(Infinity).map(child => tree(child, fns)).filter(Boolean);
      return out;
    }
    function render(spec, data, fns) {
      if (typeof spec.render !== "function") {
        if (spec.opensAs === "none" || typeof spec.items === "function") return null;
        throw Error("render must be a function.");
      }
      return tree(spec.render(Object.freeze({ ...data.props }), data.state, data.local), fns);
    }
    function freeze(value) {
      if (value && typeof value === "object" && !Object.isFrozen(value)) {
        for (const key of Object.keys(value)) freeze(value[key]);
        Object.freeze(value);
      }
      return value;
    }
    // Parts of the state a component didn't ask for explain how to get them.
    function makeState(raw) {
      const state = { ...(raw ?? {}) };
      for (const name of SECTIONS) {
        if (name in state) continue;
        Object.defineProperty(state, name, { enumerable: false, get() {
          throw Error("state." + name + " needs uses: [\\"" + name + "\\"] in the component's file.");
        } });
      }
      return freeze(state);
    }
    function specFunction(spec, path) {
      const [group, key] = path.split(/\\/(.*)/s);
      const found = key === undefined ? spec[group] : (spec[group] ?? {})[key];
      if (typeof found !== "function") throw Error(path + " is no longer a function.");
      return found;
    }
    onmessage = ({ data }) => {
      // Answers carry the job's number, so the runner can tell them from anything left over from an earlier job.
      const postMessage = message => globalThis.postMessage({ ...message, seq: data.seq });
      try {
        const spec = load(data.source);
        const state = makeState(data.state);
        const local = freeze({ ...(data.local ?? {}) });
        if (data.mode === "describe") {
          postMessage({ value: JSON.stringify(describe(spec)) });
        } else if (data.mode === "render") {
          const conditions = spec.activate.filter(item => item.kind === "when").map(item => {
            if (typeof item.test !== "function") throw Error("when() takes a function.");
            const result = item.test(state, local);
            if (typeof result !== "boolean") throw Error("A when() function must return true or false.");
            return result;
          });
          const rendered = render(spec, { ...data, state, local }, []);
          let items;
          if (typeof spec.items === "function") {
            const listed = spec.items(Object.freeze({ ...data.props }), state, local);
            if (!Array.isArray(listed)) throw Error("items must return a list.");
            items = json(listed);
          }
          postMessage({ value: JSON.stringify({ tree: rendered, conditions, items }) });
        } else {
          let fn;
          if (data.path != null) {
            fn = specFunction(spec, data.path);
          } else {
            const fns = [];
            // Recreate the closures behind the displayed rows, even if browser
            // state has already moved on. The callback itself sees current state.
            const snapshot = data.snapshot;
            render(spec, { ...snapshot, state: makeState(snapshot.state), local: freeze(snapshot.local) }, fns);
            fn = fns[data.index];
            if (typeof fn !== "function") throw Error("That button's function no longer exists.");
          }
          const commands = [];
          const now = { ...local };
          const push = (kind, target, arg) => {
            const out = { kind, target: target == null ? "" : String(target) };
            if (arg !== undefined) out.arg = json(arg);
            commands.push(out);
          };
          const setOne = (key, value) => { now[key] = value; push("set", key, value); };
          const aria = {
            ...makeSDK(push),
            open: name => push("open", name), close: name => push("close", name), toggle: name => push("toggle", name),
            run: (command, arg) => push("command", command, arg),
            openTab: address => push("openTab", address), navigate: address => push("navigate", address),
            set: (key, value) => {
              if (key && typeof key === "object") { for (const [k, v] of Object.entries(key)) setOne(k, v); }
              else setOne(String(key), value);
            },
            find: (query, options = {}) => push("command", "find", { query: String(query ?? ""), backwards: Boolean(options.backwards) }),
            copy: text => push("command", "copy", String(text ?? "")),
          };
          fn(aria, state, now, data.event === undefined ? null : data.event, Object.freeze({ ...(data.props ?? {}) }));
          postMessage({ value: JSON.stringify(commands) });
        }
      } catch (error) { postMessage({ error: String(error) }); }
    };
    postMessage({ready: true});`;
    // Workers stay warm between runs: starting one and loading the SDK costs more than most renders.
    // Each component instance (with its row copies) gets its own worker, so components never share globals.
    const pool = globalThis.__ariaSandbox ??= {
      url: URL.createObjectURL(new Blob([code], {type: "text/javascript"})), workers: new Map(), seq: 0,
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
      const key = String(job.id).split("@")[0] + "\u0000" + String(job.source ?? "");
      enqueue(key, { job, resolve: result => resolve({ id: job.id, ...result }) });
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
    /// Scopes `db.kv` to the requesting component's own namespace so add-ons cannot read each other's KV data.
    func slice(_ uses: Set<String>, componentName: String? = nil) -> [String: AnyJSON] {
        var filtered = sections.filter { uses.contains($0.key) }
        if let componentName,
           case .object(var dbObj) = filtered["db"],
           case .object(let allKV) = dbObj["kv"] {
            let allowedLower = componentName.lowercased()
            let scoped = allKV.filter { ns, _ in
                ns == componentName || ns.lowercased() == allowedLower
            }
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

    private struct Inputs: Equatable {
        var source: String
        var props: [String: JSONValue]
        var local: [String: AnyJSON]
        var state: [String: AnyJSON]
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
                                      componentName: LayoutDocument.rowBase(name))
        if let row = input.rows[name] { state["item"] = row }
        return Inputs(source: source, props: input.props[name] ?? [:], local: localState(name), state: state)
    }

    private func job(_ name: String, _ inputs: Inputs, mode: String) -> [String: Any] {
        ["id": name, "source": inputs.source, "mode": mode,
         "state": inputs.state.mapValues(\.foundation),
         "props": inputs.props.mapValues(\.foundation),
         "local": inputs.local.mapValues(\.foundation)]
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
        do {
            let rows = try await ScriptSandbox.shared.run(changed.map { job($0.key, $0.value, mode: "render") })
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
                        let result = try JSONDecoder().decode(Rendered.self, from: Data(value.utf8))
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
