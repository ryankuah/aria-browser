import AppKit
import SwiftUI

/// One built-in keyboard shortcut binding stored in `keybinds.json`.
struct KeybindEntry: Codable, Equatable, Identifiable, Sendable {
    var id: UUID
    var keys: String {
        didSet {
            if keys != oldValue {
                shortcut = KeyShortcut(keys)
            }
        }
    }
    var command: String
    var arg: AnyJSON?
    private(set) var shortcut: KeyShortcut?

    init(id: UUID = UUID(), keys: String, command: String, arg: AnyJSON? = nil) {
        self.id = id
        self.keys = keys
        self.command = command
        self.arg = arg
        self.shortcut = KeyShortcut(keys)
    }

    static func == (lhs: KeybindEntry, rhs: KeybindEntry) -> Bool {
        lhs.id == rhs.id && lhs.keys == rhs.keys && lhs.command == rhs.command && lhs.arg == rhs.arg
    }

    private enum CodingKeys: String, CodingKey {
        case id, keys, command, arg
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? container.decodeIfPresent(UUID.self, forKey: .id)) ?? UUID()
        keys = try container.decode(String.self, forKey: .keys)
        let name = try container.decode(String.self, forKey: .command)
        command = LayoutDocument.importedCommands[name] ?? name
        arg = try container.decodeIfPresent(AnyJSON.self, forKey: .arg)
        shortcut = KeyShortcut(keys)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(keys, forKey: .keys)
        try container.encode(command, forKey: .command)
        try container.encodeIfPresent(arg, forKey: .arg)
    }
}

struct KeybindCommandOption: Identifiable, Hashable, Sendable {
    let command: String
    let arg: AnyJSON?
    let label: String

    var id: String {
        if let arg {
            return "\(command):\(arg)"
        }
        return command
    }

    static let all: [KeybindCommandOption] = [
        .init(command: "newPage", arg: nil, label: "New Tab"),
        .init(command: "editAddress", arg: nil, label: "Open Location"),
        .init(command: "reopenPage", arg: nil, label: "Reopen Closed Tab"),
        .init(command: "closePage", arg: nil, label: "Close Tab"),
        .init(command: "reload", arg: nil, label: "Reload Page"),
        .init(command: "back", arg: nil, label: "Back"),
        .init(command: "forward", arg: nil, label: "Forward"),
        .init(command: "copyLink", arg: nil, label: "Copy Page Link"),
        .init(command: "find", arg: nil, label: "Find in Page"),
        .init(command: "findNext", arg: nil, label: "Find Next"),
        .init(command: "findPrevious", arg: nil, label: "Find Previous"),
        .init(command: "history", arg: nil, label: "Show History"),
        .init(command: "settings", arg: nil, label: "Settings"),
        .init(command: "openKeybinds", arg: nil, label: "Keybinds Settings"),
        .init(command: "openProfiles", arg: nil, label: "Profiles Settings"),
        .init(command: "console", arg: nil, label: "Show Console"),
        .init(command: "downloads", arg: nil, label: "Toggle Downloads"),
        .init(command: "zoomIn", arg: nil, label: "Zoom In"),
        .init(command: "zoomOut", arg: nil, label: "Zoom Out"),
        .init(command: "resetZoom", arg: nil, label: "Actual Size"),
        .init(command: "mutePage", arg: nil, label: "Mute Tab"),
        .init(command: "saveBookmark", arg: nil, label: "Bookmark Tab"),
    ]

    /// Commands that can't be bound to keys: they're reached from menus instead, or have been retired.
    static func isRetired(_ command: String) -> Bool {
        command == "customize" || command == "quickSettings"
    }

    static func label(for command: String, arg: AnyJSON?) -> String {
        if let match = all.first(where: { $0.command == command && $0.arg == arg }) {
            return match.label
        }
        if let arg {
            switch arg {
            case .string(let text): return "\(command) (\(text))"
            case .number(let num):
                if let exact = Int(exactly: num) {
                    return "\(command) (\(exact))"
                }
                return "\(command) (\(num))"
            case .bool(let flag): return "\(command) (\(flag))"
            default: return command
            }
        }
        return command
    }
}

/// Stored format for `keybinds.json`. Legacy v1 files (bare arrays or objects without `version`) are
/// migrated once on load so page-tool shortcuts are added once and stay removed if the user deletes them.
private struct KeybindFile: Codable {
    static let currentVersion = 2

    var version: Int
    var browser: [KeybindEntry]
    var components: [String: String]
    private enum CodingKeys: CodingKey { case version, browser, components }

    init(version: Int = Self.currentVersion, browser: [KeybindEntry], components: [String: String]) {
        self.version = version
        self.browser = browser
        self.components = components
    }

    init(from decoder: Decoder) throws {
        if let fields = try? decoder.container(keyedBy: CodingKeys.self) {
            version = try fields.decodeIfPresent(Int.self, forKey: .version) ?? 1
            browser = try fields.decode([KeybindEntry].self, forKey: .browser)
            components = try fields.decodeIfPresent([String: String].self, forKey: .components) ?? [:]
        } else {
            version = 1
            browser = try [KeybindEntry](from: decoder)
            components = [:]
        }
    }

    func encode(to encoder: Encoder) throws {
        var fields = encoder.container(keyedBy: CodingKeys.self)
        try fields.encode(version, forKey: .version)
        try fields.encode(browser, forKey: .browser)
        if !components.isEmpty {
            try fields.encode(components, forKey: .components)
        }
    }
}

/// Manages Aria's built-in keyboard shortcuts in `keybinds.json`.
/// Users can customize or remove every keybind, including removing all of them.
@MainActor
final class KeybindStore: ObservableObject {
    static let shared = KeybindStore()

    @Published private(set) var componentOverrides: [String: String] = [:]
    @Published private(set) var keybinds: [KeybindEntry] = []
    @Published private(set) var fileError: String?
    @Published private(set) var hasReadError = false
    @Published var validationError: String?

    /// Active keybind recorders keyed by recorder instance ID -> hosting NSWindow.windowNumber (nil if unknown).
    private var activeRecorders: [UUID: Int?] = [:]

    private(set) var directory: URL
    var fileURL: URL { directory.appendingPathComponent("keybinds.json") }
    private var lastLoadedData: Data?

    static let defaultKeybinds: [KeybindEntry] = [
        KeybindEntry(keys: "cmd+t", command: "newPage"),
        KeybindEntry(keys: "cmd+shift+t", command: "reopenPage"),
        KeybindEntry(keys: "cmd+w", command: "closePage"),
        KeybindEntry(keys: "cmd+l", command: "editAddress"),
        KeybindEntry(keys: "cmd+r", command: "reload"),
        KeybindEntry(keys: "cmd+[", command: "back"),
        KeybindEntry(keys: "cmd+]", command: "forward"),
        KeybindEntry(keys: "cmd+y", command: "history"),
        KeybindEntry(keys: "cmd+f", command: "find"),
        KeybindEntry(keys: "cmd+g", command: "findNext"),
        KeybindEntry(keys: "cmd+shift+g", command: "findPrevious"),
        KeybindEntry(keys: "cmd+=", command: "zoomIn"),
        KeybindEntry(keys: "cmd+shift+plus", command: "zoomIn"),
        KeybindEntry(keys: "cmd+-", command: "zoomOut"),
        KeybindEntry(keys: "cmd+0", command: "resetZoom"),
    ]

    /// Commands that moved from component files into the browser's own keybinds. A file from before
    /// gets their defaults, where nothing else uses the keys.
    private static let pageToolCommands: Set<String> = ["find", "findNext", "findPrevious", "zoomIn", "zoomOut", "resetZoom"]

    private static func addingPageTools(to entries: [KeybindEntry]) -> [KeybindEntry] {
        let commands = Set(entries.map(\.command))
        let taken = Set(entries.compactMap(\.shortcut))
        let missing = defaultKeybinds.filter { entry in
            pageToolCommands.contains(entry.command) && !commands.contains(entry.command)
                && entry.shortcut.map { !taken.contains($0) } ?? false
        }
        return entries + missing
    }

    init(directory: URL? = nil) {
        self.directory = directory ?? ProfileStore.shared.activeDirectory
        loadOrInitialize()
    }

    func switchDirectory(to newDirectory: URL) {
        guard newDirectory != directory else { return }
        directory = newDirectory
        keybinds = Self.defaultKeybinds
        componentOverrides = [:]
        lastLoadedData = nil
        fileError = nil
        hasReadError = false
        validationError = nil
        loadOrInitialize()
    }

    func registerRecording(id: UUID, windowNumber: Int?) {
        activeRecorders[id] = windowNumber
    }

    func unregisterRecording(id: UUID) {
        activeRecorders.removeValue(forKey: id)
    }

    /// True while a keybind editor inside `window` is actively capturing a shortcut.
    func isRecording(in window: NSWindow?) -> Bool {
        guard let window else { return false }
        let number = window.windowNumber
        return activeRecorders.values.contains { recordedNumber in
            recordedNumber == number
        }
    }

    private func loadOrInitialize() {
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
            if !fm.fileExists(atPath: fileURL.path) {
                try save(Self.defaultKeybinds, allowOverwriteCorrupt: true)
            } else {
                reload()
            }
        } catch {
            fileError = error.localizedDescription
            hasReadError = true
        }
    }

    func reload() {
        let fm = FileManager.default
        guard fm.fileExists(atPath: fileURL.path) else {
            if hasReadError {
                fileError = nil
                hasReadError = false
            }
            return
        }
        do {
            let data = try Data(contentsOf: fileURL)
            guard data != lastLoadedData || hasReadError else { return }
            let decoded = try JSONDecoder().decode(KeybindFile.self, from: data)
            let filtered = decoded.browser.filter { !KeybindCommandOption.isRetired($0.command) }
            let needsMigration = decoded.version < KeybindFile.currentVersion
            let current = needsMigration ? Self.addingPageTools(to: filtered) : filtered
            lastLoadedData = data
            keybinds = current
            componentOverrides = decoded.components
            fileError = nil
            hasReadError = false
            if needsMigration {
                try? save(current, overrides: decoded.components, allowOverwriteCorrupt: true)
            }
        } catch {
            fileError = "Couldn’t read keybinds.json: \(error.localizedDescription)"
            hasReadError = true
        }
    }

    func save(_ entries: [KeybindEntry], overrides: [String: String]? = nil, allowOverwriteCorrupt: Bool = false) throws {
        if hasReadError {
            guard allowOverwriteCorrupt else {
                let message = "keybinds.json couldn’t be read, so Aria didn’t overwrite it. Fix the file or choose Back Up & Reset."
                fileError = message
                throw NSError(domain: "Aria.KeybindStore", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
            }
            let fm = FileManager.default
            if fm.fileExists(atPath: fileURL.path) {
                let backup = directory.appendingPathComponent("keybinds.backup.\(Int(Date().timeIntervalSince1970)).json")
                let target = fm.fileExists(atPath: backup.path) ? backup.appendingPathExtension(UUID().uuidString) : backup
                try fm.copyItem(at: fileURL, to: target)
            }
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let file = KeybindFile(browser: entries, components: overrides ?? componentOverrides)
        let data = try encoder.encode(file)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try data.write(to: fileURL, options: .atomic)
        lastLoadedData = data
        keybinds = entries
        componentOverrides = file.components
        fileError = nil
        hasReadError = false
        validationError = nil
    }

    private func conflictingEntry(for keys: String, excluding id: UUID? = nil) -> KeybindEntry? {
        guard let candidate = KeyShortcut(keys) else { return nil }
        return keybinds.first { entry in
            entry.id != id && entry.shortcut == candidate
        }
    }

    private func commit(_ entries: [KeybindEntry], overrides: [String: String]? = nil, allowOverwriteCorrupt: Bool = false) -> Bool {
        do {
            try save(entries, overrides: overrides, allowOverwriteCorrupt: allowOverwriteCorrupt)
            return true
        } catch {
            fileError = error.localizedDescription
            return false
        }
    }

    @discardableResult
    func add(keys: String, command: String, arg: AnyJSON? = nil) -> Bool {
        guard !KeybindCommandOption.isRetired(command), let shortcut = KeyShortcut(keys) else { return false }
        if let conflict = conflictingEntry(for: keys) {
            let label = KeybindCommandOption.label(for: conflict.command, arg: conflict.arg)
            validationError = "\(shortcut.display) is already assigned to \(label). Remove or rebind it first."
            return false
        }
        var updated = keybinds
        updated.append(KeybindEntry(keys: keys, command: command, arg: arg))
        return commit(updated)
    }

    @discardableResult
    func update(id: UUID, keys: String) -> Bool {
        guard let shortcut = KeyShortcut(keys),
              let index = keybinds.firstIndex(where: { $0.id == id }) else { return false }
        if let conflict = conflictingEntry(for: keys, excluding: id) {
            let label = KeybindCommandOption.label(for: conflict.command, arg: conflict.arg)
            validationError = "\(shortcut.display) is already assigned to \(label). Remove or rebind it first."
            return false
        }
        var updated = keybinds
        updated[index].keys = keys
        return commit(updated)
    }

    func remove(id: UUID) {
        var updated = keybinds
        updated.removeAll { $0.id == id }
        _ = commit(updated)
    }

    func removeAll() {
        _ = commit([])
    }

    func resetToDefaults(allowOverwriteCorrupt: Bool = false) {
        _ = commit(Self.defaultKeybinds, overrides: [:], allowOverwriteCorrupt: allowOverwriteCorrupt)
    }

    /// Use the same resolved bindings for event dispatch, menus and the Keybinds page.
    func componentBindings(in definitions: [ComponentDefinition]) -> [ComponentShortcutRow] {
        let overrides = componentOverrides
        return definitions.flatMap { component in
            var rows: [ComponentShortcutRow] = []
            func append(_ declared: KeyShortcut, kind: String, action: PieceAction) {
                guard !AriaSDK.Policy.isReservedSystemShortcut(declared) else { return }
                let id = "\(component.type)/\(kind)/\(declared.display)"
                let override = overrides[id].flatMap(KeyShortcut.init)
                let shortcut = override.flatMap { AriaSDK.Policy.isReservedSystemShortcut($0) ? nil : $0 } ?? declared
                rows.append(ComponentShortcutRow(id: id, component: component.type, title: component.title, icon: component.icon,
                                                 componentGroup: component.group, original: declared, shortcut: shortcut, action: action))
            }
            for binding in component.keys { append(binding.shortcut, kind: "key", action: binding.action) }
            for activator in component.activators where activator.kind == .shortcut {
                if let keys = activator.keys, let shortcut = KeyShortcut(keys) {
                    append(shortcut, kind: "open", action: PieceAction(kind: .toggle, target: component.type))
                }
            }
            return rows
        }
    }

    func rebind(_ row: ComponentShortcutRow, to keys: String?, among rows: [ComponentShortcutRow]) {
        let shortcut = keys.flatMap(KeyShortcut.init) ?? row.original
        guard !AriaSDK.Policy.isReservedSystemShortcut(shortcut) else {
            validationError = "\(shortcut.display) is reserved by macOS."
            return
        }
        if let other = rows.first(where: { $0.id != row.id && $0.shortcut == shortcut }) {
            validationError = "\(shortcut.display) is already assigned to \(other.label)."
            return
        }
        // Panels can share shortcuts with browser keybinds (the panel opens and the browser keybind runs too).
        if LayoutDocument.panelID(row.component) == nil,
           let other = keybinds.first(where: { $0.shortcut == shortcut }) {
            validationError = "\(shortcut.display) is already assigned to \(KeybindCommandOption.label(for: other.command, arg: other.arg))."
            return
        }
        var overrides = componentOverrides
        overrides[row.id] = shortcut == row.original ? nil : keys
        _ = commit(keybinds, overrides: overrides)
    }

    /// How an Aria keybind with `shortcut` gets along with the component bindings in `rows` for the same keys,
    /// decided the way the window's key monitor dispatches them. A panel's keybind shows the panel and lets the
    /// Aria keybind run too, unless a component inside the panel binds the keys; any other binding takes them over.
    static func sharing(_ shortcut: KeyShortcut, among rows: [ComponentShortcutRow],
                        in document: LayoutDocument?) -> ShortcutSharing? {
        let matches = rows.filter { $0.shortcut == shortcut }
        guard let first = matches.first else { return nil }
        guard let panel = matches.first(where: { LayoutDocument.panelID($0.component) != nil }) else {
            return .overriddenBy(first)
        }
        if let inside = matches.first(where: { document?.places($0.component, inside: panel.component) == true }) {
            return .overriddenBy(inside)
        }
        return .showsPanel(panel)
    }

    func matching(_ event: NSEvent) -> KeybindEntry? {
        keybinds.first { $0.shortcut?.matches(event) == true }
    }

    func shortcut(for command: String, arg: AnyJSON? = nil) -> KeyShortcut? {
        keybinds.first { $0.command == command && $0.arg == arg }?.shortcut
    }
}

// MARK: - Keybinds UI

/// Keybind sections. Components are listed under their `group`, the same name as their layout editor tab.
enum ShortcutGroup {
    static let order = ["Navigation", "Tabs", "Page tools", "Panels", "Downloads", "Passwords", "Developer", "Settings"]
    static let other = "Other"

    static func forCommand(_ name: String) -> String? {
        switch name {
        case "newPage", "reopenPage", "closePage", "mutePage", "saveBookmark", "focusPage", "movePage": "Tabs"
        case "editAddress", "back", "forward", "reload", "history", "copyLink", "navigate": "Navigation"
        case "find", "findNext", "findPrevious", "zoomIn", "zoomOut", "resetZoom": "Page tools"
        case "downloads": "Downloads"
        case "console": "Developer"
        case "settings", "openKeybinds", "openProfiles": "Settings"
        default: nil
        }
    }
}

enum ShortcutSharing {
    /// The keys also show this panel; the Aria keybind still runs.
    case showsPanel(ComponentShortcutRow)
    /// This component binding runs instead of the Aria keybind.
    case overriddenBy(ComponentShortcutRow)
}

struct ComponentShortcutRow: Identifiable {
    let id: String
    let component: String
    let title: String
    let icon: String
    let componentGroup: String?
    let original: KeyShortcut
    let shortcut: KeyShortcut
    let action: PieceAction

    var group: String {
        if action.kind == .command, let group = ShortcutGroup.forCommand(action.target) { return group }
        if LayoutDocument.panelID(component) != nil { return "Panels" }
        return componentGroup ?? ShortcutGroup.other
    }

    var label: String {
        let target = action.target.isEmpty || action.target == component ? title : action.target
        return switch action.kind {
        case .toggle: "Toggle \(target)"
        case .open: "Open \(target)"
        case .close: "Close \(target)"
        case .command: KeybindCommandOption.label(for: action.target, arg: action.arg)
        case .openAddress: "Open Tab"
        case .navigate: "Navigate"
        case .set: "Update \(action.target)"
        case .fn: title
        }
    }
}

private struct KeybindWindowObserver: NSViewRepresentable {
    let onWindow: (NSWindow?) -> Void

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async { onWindow(view.window) }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        DispatchQueue.main.async { onWindow(nsView.window) }
    }
}

struct KeybindsEditorContent: View {
    @ObservedObject var store: KeybindStore
    var componentShortcuts: [ComponentShortcutRow] = []
    var document: LayoutDocument?

    @State private var recorderID = UUID()
    @State private var hostWindowNumber: Int?
    @State private var recordingTarget: RecordingTarget?
    @State private var selectedOptionID: String = KeybindCommandOption.all.first?.id ?? "newPage"
    @State private var newKeys: String = ""
    @State private var keyMonitor: Any?

    /// The standard sections, then any other groups components declare, then Other.
    private var groups: [String] {
        let extra = Set(componentShortcuts.map(\.group)).subtracting(ShortcutGroup.order + [ShortcutGroup.other]).sorted()
        return ShortcutGroup.order + extra + [ShortcutGroup.other]
    }

    private enum RecordingTarget: Equatable {
        case existing(UUID)
        case component(String)
        case newEntry
    }

    private var selectedOption: KeybindCommandOption {
        KeybindCommandOption.all.first { $0.id == selectedOptionID } ?? KeybindCommandOption.all[0]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                KeybindActionButton(title: "Remove Browser Shortcuts", systemName: "trash", disabled: store.keybinds.isEmpty || store.hasReadError) {
                    stopRecording()
                    store.removeAll()
                }

                if store.hasReadError {
                    KeybindActionButton(title: "Back Up & Reset", systemName: "arrow.counterclockwise") {
                        stopRecording()
                        store.resetToDefaults(allowOverwriteCorrupt: true)
                    }
                } else {
                    KeybindActionButton(title: "Reset Defaults", systemName: "arrow.counterclockwise") {
                        stopRecording()
                        store.resetToDefaults()
                    }
                }

                KeybindActionButton(title: "Open File", systemName: "arrow.up.forward.app") {
                    NSWorkspace.shared.open(store.fileURL)
                }

                Spacer(minLength: 0)
            }

            if let error = store.fileError {
                Label(error, systemImage: "exclamationmark.triangle")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let conflict = store.validationError {
                Label(conflict, systemImage: "exclamationmark.circle")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }

            // Add new keybind row
            HStack(spacing: 8) {
                Picker("Command", selection: $selectedOptionID) {
                    ForEach(KeybindCommandOption.all) { option in
                        Text(option.label).tag(option.id)
                    }
                }
                .labelsHidden()
                .frame(maxWidth: .infinity, alignment: .leading)

                Button {
                    toggleRecording(.newEntry)
                } label: {
                    Text(recordingTarget == .newEntry
                         ? "Press keys…"
                         : (KeyShortcut(newKeys)?.display ?? "Record Keys"))
                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                        .padding(.horizontal, 10)
                        .frame(minWidth: 96, minHeight: 26)
                        .background {
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(recordingTarget == .newEntry ? Color.accentColor.opacity(0.24) : Color.primary.opacity(0.08))
                        }
                        .overlay {
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .strokeBorder(recordingTarget == .newEntry ? Color.accentColor : Color.primary.opacity(0.1), lineWidth: 1)
                        }
                }
                .buttonStyle(.plain)
                .disabled(store.hasReadError)
                .cursor(.pointingHand)

                KeybindActionButton(title: "Add", systemName: "plus", disabled: KeyShortcut(newKeys) == nil || store.hasReadError) {
                    stopRecording()
                    if canAssignBrowserShortcut(newKeys), store.add(keys: newKeys, command: selectedOption.command, arg: selectedOption.arg) {
                        newKeys = ""
                    }
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(Color.primary.opacity(0.04))
            }

            Divider().opacity(0.32)

            if store.keybinds.isEmpty && componentShortcuts.isEmpty {
                HStack(spacing: 10) {
                    Image(systemName: "keyboard")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(.tertiary)
                    Text(store.hasReadError ? "Keybinds couldn’t be loaded." : "All keybinds removed.")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 14)
                .background {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(Color.primary.opacity(0.03))
                }
            } else {
                ForEach(groups, id: \.self) { group in
                    let entries = store.keybinds.filter { (ShortcutGroup.forCommand($0.command) ?? ShortcutGroup.other) == group }
                    let components = componentShortcuts.filter { $0.group == group }
                    if !entries.isEmpty || !components.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(group).font(.headline)
                            ForEach(entries) { entry in bindingRow(entry) }
                            ForEach(components) { row in componentRow(row) }
                        }
                    }
                }
            }
        }
        .background(
            KeybindWindowObserver { window in
                let nextNumber = window?.windowNumber
                if hostWindowNumber != nextNumber {
                    hostWindowNumber = nextNumber
                    if recordingTarget != nil {
                        store.registerRecording(id: recorderID, windowNumber: nextNumber)
                    }
                }
            }
        )
        .onDisappear { stopRecording() }
    }

    private func bindingRow(_ entry: KeybindEntry) -> some View {
        let note: ShortcutNote? = switch entry.shortcut.flatMap({ KeybindStore.sharing($0, among: componentShortcuts, in: document) }) {
        case .showsPanel(let panel): ShortcutNote(text: "Also shows \(panel.title)", warning: false)
        case .overriddenBy(let row): ShortcutNote(text: "Overridden by \(row.title)", warning: true)
        case nil: nil
        }
        return shortcutRow(KeybindCommandOption.label(for: entry.command, arg: entry.arg),
                           note: note,
                           keys: entry.shortcut?.display ?? entry.keys, isValid: entry.shortcut != nil,
                           target: .existing(entry.id)) {
            rowButton("trash", label: "Remove keybind") {
                if recordingTarget == .existing(entry.id) { stopRecording() }
                store.remove(id: entry.id)
            }
        }
    }

    private func componentRow(_ row: ComponentShortcutRow) -> some View {
        // A panel that shares its keys with an Aria keybind shows alongside it rather than toggling.
        let shared = store.keybinds.first { entry in
            guard let shortcut = entry.shortcut, shortcut == row.shortcut,
                  case .showsPanel(let panel) = KeybindStore.sharing(shortcut, among: componentShortcuts, in: document) else { return false }
            return panel.id == row.id
        }
        let title = shared == nil ? row.label : "Show \(row.title)"
        let note = shared.map { ShortcutNote(text: "With \(KeybindCommandOption.label(for: $0.command, arg: $0.arg))", warning: false) }
        return shortcutRow(title, icon: row.icon, note: note, keys: row.shortcut.display, target: .component(row.id)) {
            if row.shortcut != row.original {
                rowButton("arrow.uturn.backward", label: "Restore \(row.original.display)") {
                    store.rebind(row, to: nil, among: componentShortcuts)
                }
            } else {
                Color.clear.frame(width: 26, height: 26)
            }
        }
    }

    /// One shortcut: its name, the keys (click to record new ones) and a trailing button.
    private struct ShortcutNote {
        let text: String
        let warning: Bool
    }

    private func shortcutRow<Trailing: View>(_ title: String, icon: String? = nil, note: ShortcutNote? = nil, keys: String,
                                             isValid: Bool = true, target: RecordingTarget,
                                             @ViewBuilder trailing: () -> Trailing) -> some View {
        let recording = recordingTarget == target
        return HStack(spacing: 10) {
            HStack(spacing: 6) {
                if let icon {
                    Image(systemName: icon).font(.system(size: 12)).foregroundStyle(.secondary).frame(width: 16)
                }
                Text(title).font(.system(size: 12.5, weight: .semibold)).lineLimit(1)
                if let note {
                    let tint: Color = note.warning ? .orange : .secondary
                    Text(note.text)
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(tint)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(tint.opacity(0.14)))
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Button { toggleRecording(target) } label: { keyCap(recording ? "Press keys…" : keys, isValid: isValid, recording: recording) }
            .buttonStyle(.plain)
            .disabled(store.hasReadError)
            .cursor(.pointingHand)
            .help("Click and press a key combination to rebind")
            .accessibilityLabel("Rebind \(title), \(keys)")

            trailing()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background {
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(Color.primary.opacity(0.04))
        }
        .overlay {
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.05), lineWidth: 1)
        }
    }

    private func keyCap(_ text: String, isValid: Bool, recording: Bool) -> some View {
        let fill: Color = recording ? .accentColor.opacity(0.24) : .primary.opacity(0.08)
        let stroke: Color = recording ? .accentColor : .primary.opacity(0.08)
        let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
        return Text(text)
            .font(.system(size: 11, weight: .semibold, design: .monospaced))
            .foregroundStyle(isValid ? Color.primary : Color.orange)
            .padding(.horizontal, 10)
            .frame(minWidth: 74, minHeight: 24)
            .background(shape.fill(fill))
            .overlay(shape.strokeBorder(stroke, lineWidth: 1))
    }

    private func rowButton(_ icon: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 11.5, weight: .semibold))
                .frame(width: 26, height: 26)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(store.hasReadError)
        .foregroundStyle(.secondary)
        .cursor(.pointingHand)
        .accessibilityLabel(label)
        .help(label)
    }

    private func canAssignBrowserShortcut(_ keys: String) -> Bool {
        if let used = componentShortcuts.first(where: { $0.shortcut == KeyShortcut(keys) }) {
            store.validationError = "\(used.shortcut.display) is already assigned to \(used.label)."
            return false
        }
        return true
    }

    private func toggleRecording(_ target: RecordingTarget) {
        if recordingTarget == target {
            stopRecording()
            return
        }
        stopRecording()
        store.validationError = nil
        recordingTarget = target
        let targetWindowNumber = hostWindowNumber ?? NSApp.keyWindow?.windowNumber
        hostWindowNumber = targetWindowNumber
        store.registerRecording(id: recorderID, windowNumber: targetWindowNumber)
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            // Only capture key-downs belonging to this editor's own active window.
            guard let expected = hostWindowNumber,
                  event.window?.windowNumber == expected,
                  event.window?.isKeyWindow == true else {
                return event
            }
            if event.keyCode == 53 { // Escape cancels recording
                stopRecording()
                return nil
            }
            guard let captured = KeyShortcut.shortcutString(from: event) else {
                return nil
            }
            switch target {
            case .component(let id):
                if let row = componentShortcuts.first(where: { $0.id == id }) {
                    store.rebind(row, to: captured, among: componentShortcuts)
                }
            case .existing(let id):
                guard canAssignBrowserShortcut(captured) else { stopRecording(); return nil }
                store.update(id: id, keys: captured)
            case .newEntry:
                newKeys = captured
            }
            stopRecording()
            return nil
        }
    }

    private func stopRecording() {
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
            self.keyMonitor = nil
        }
        recordingTarget = nil
        store.unregisterRecording(id: recorderID)
    }
}

private struct KeybindActionButton: View {
    let title: String
    let systemName: String
    var disabled = false
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: systemName)
                    .font(.system(size: 11, weight: .semibold))
                Text(title)
                    .font(.system(size: 12, weight: .semibold))
            }
            .frame(height: 28)
            .padding(.horizontal, 11)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .opacity(disabled ? 0.45 : 1)
        .background {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(isHovered && !disabled ? Color.primary.opacity(0.13) : Color.primary.opacity(0.08))
        }
        .onHover { isHovered = $0 }
        .cursor(.pointingHand)
    }
}
