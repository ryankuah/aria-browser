import AppKit
import SwiftUI

/// One built-in keyboard shortcut binding stored in `keybinds.json`.
struct KeybindEntry: Codable, Equatable, Identifiable, Sendable {
    var id: UUID
    var keys: String
    var command: String
    var arg: AnyJSON?

    init(id: UUID = UUID(), keys: String, command: String, arg: AnyJSON? = nil) {
        self.id = id
        self.keys = keys
        self.command = command
        self.arg = arg
    }

    var shortcut: KeyShortcut? { KeyShortcut(keys) }

    private enum CodingKeys: String, CodingKey {
        case id, keys, command, arg
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? container.decodeIfPresent(UUID.self, forKey: .id)) ?? UUID()
        keys = try container.decode(String.self, forKey: .keys)
        command = try container.decode(String.self, forKey: .command)
        arg = try container.decodeIfPresent(AnyJSON.self, forKey: .arg)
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
        .init(command: "newTab", arg: nil, label: "New Tab"),
        .init(command: "editAddress", arg: nil, label: "Open Location"),
        .init(command: "reopenTab", arg: nil, label: "Reopen Closed Tab"),
        .init(command: "closeTab", arg: nil, label: "Close Tab"),
        .init(command: "reload", arg: nil, label: "Reload Page"),
        .init(command: "back", arg: nil, label: "Back"),
        .init(command: "forward", arg: nil, label: "Forward"),
        .init(command: "copyLink", arg: nil, label: "Copy Page Link"),
        .init(command: "find", arg: nil, label: "Find in Page"),
        .init(command: "findNext", arg: nil, label: "Find Next"),
        .init(command: "findPrevious", arg: nil, label: "Find Previous"),
        .init(command: "history", arg: nil, label: "Show History"),
        .init(command: "settings", arg: nil, label: "Settings"),
        .init(command: "console", arg: nil, label: "Show Console"),
        .init(command: "customize", arg: nil, label: "Customize Layout"),
        .init(command: "downloads", arg: nil, label: "Toggle Downloads"),
        .init(command: "quickSettings", arg: nil, label: "Toggle Quick Settings"),
        .init(command: "zoomIn", arg: nil, label: "Zoom In"),
        .init(command: "zoomOut", arg: nil, label: "Zoom Out"),
        .init(command: "resetZoom", arg: nil, label: "Actual Size"),
        .init(command: "muteTab", arg: nil, label: "Mute Tab"),
        .init(command: "bookmarkTab", arg: nil, label: "Bookmark Tab"),
    ] + (1...9).map { n in
        .init(command: "selectItem", arg: AnyJSON(n), label: "Select Item \(n)")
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

/// Manages Aria's built-in keyboard shortcuts in `keybinds.json`.
/// Users can customize or remove every keybind, including removing all of them.
@MainActor
final class KeybindStore: ObservableObject {
    static let shared = KeybindStore()

    @Published private(set) var keybinds: [KeybindEntry] = []
    @Published private(set) var fileError: String?
    @Published private(set) var hasReadError = false
    @Published var validationError: String?

    /// Active keybind recorders keyed by recorder instance ID -> hosting NSWindow.windowNumber (nil if unknown).
    private var activeRecorders: [UUID: Int?] = [:]

    let directory: URL
    var fileURL: URL { directory.appendingPathComponent("keybinds.json") }
    private var lastLoadedData: Data?

    static let defaultKeybinds: [KeybindEntry] = [
        KeybindEntry(keys: "cmd+t", command: "newTab"),
        KeybindEntry(keys: "cmd+shift+t", command: "reopenTab"),
        KeybindEntry(keys: "cmd+w", command: "closeTab"),
        KeybindEntry(keys: "cmd+,", command: "settings"),
        KeybindEntry(keys: "cmd+l", command: "editAddress"),
        KeybindEntry(keys: "cmd+r", command: "reload"),
        KeybindEntry(keys: "cmd+[", command: "back"),
        KeybindEntry(keys: "cmd+]", command: "forward"),
        KeybindEntry(keys: "cmd+f", command: "find"),
        KeybindEntry(keys: "cmd+g", command: "findNext"),
        KeybindEntry(keys: "cmd+shift+g", command: "findPrevious"),
        KeybindEntry(keys: "cmd+y", command: "history"),
        KeybindEntry(keys: "cmd+shift+c", command: "copyLink"),
        KeybindEntry(keys: "cmd+opt+j", command: "console"),
        KeybindEntry(keys: "cmd+opt+l", command: "customize"),
        KeybindEntry(keys: "cmd+=", command: "zoomIn"),
        KeybindEntry(keys: "cmd+shift+plus", command: "zoomIn"),
        KeybindEntry(keys: "cmd+-", command: "zoomOut"),
        KeybindEntry(keys: "cmd+0", command: "resetZoom"),
    ] + (1...9).map { n in
        KeybindEntry(keys: "cmd+\(n)", command: "selectItem", arg: AnyJSON(n))
    }

    init(directory: URL? = nil) {
        self.directory = directory ?? URL.applicationSupportDirectory
            .appendingPathComponent(Bundle.main.bundleIdentifier ?? "com.ryankuah.browser", isDirectory: true)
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
            let decoded = try JSONDecoder().decode([KeybindEntry].self, from: data)
            lastLoadedData = data
            keybinds = decoded
            fileError = nil
            hasReadError = false
        } catch {
            fileError = "Couldn’t read keybinds.json: \(error.localizedDescription)"
            hasReadError = true
        }
    }

    func save(_ entries: [KeybindEntry], allowOverwriteCorrupt: Bool = false) throws {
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
        let data = try encoder.encode(entries)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try data.write(to: fileURL, options: .atomic)
        lastLoadedData = data
        keybinds = entries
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

    private func commit(_ entries: [KeybindEntry], allowOverwriteCorrupt: Bool = false) -> Bool {
        do {
            try save(entries, allowOverwriteCorrupt: allowOverwriteCorrupt)
            return true
        } catch {
            fileError = error.localizedDescription
            return false
        }
    }

    @discardableResult
    func add(keys: String, command: String, arg: AnyJSON? = nil) -> Bool {
        guard let shortcut = KeyShortcut(keys) else { return false }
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
        _ = commit(Self.defaultKeybinds, allowOverwriteCorrupt: allowOverwriteCorrupt)
    }

    func matching(_ event: NSEvent) -> KeybindEntry? {
        keybinds.first { $0.shortcut?.matches(event) == true }
    }

    func shortcut(for command: String, arg: AnyJSON? = nil) -> KeyShortcut? {
        keybinds.first { $0.command == command && $0.arg == arg }?.shortcut
    }
}

// MARK: - Keybinds UI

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

    @State private var recorderID = UUID()
    @State private var hostWindowNumber: Int?
    @State private var recordingTarget: RecordingTarget?
    @State private var selectedOptionID: String = KeybindCommandOption.all.first?.id ?? "newTab"
    @State private var newKeys: String = ""
    @State private var keyMonitor: Any?

    private enum RecordingTarget: Equatable {
        case existing(UUID)
        case newEntry
    }

    private var selectedOption: KeybindCommandOption {
        KeybindCommandOption.all.first { $0.id == selectedOptionID } ?? KeybindCommandOption.all[0]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Built-in keyboard shortcuts. Rebind, add, or remove any shortcut — or remove them all.")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 8) {
                KeybindActionButton(title: "Remove All", systemName: "trash", disabled: store.keybinds.isEmpty || store.hasReadError) {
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
                    if store.add(keys: newKeys, command: selectedOption.command, arg: selectedOption.arg) {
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

            if store.keybinds.isEmpty {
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
                VStack(spacing: 6) {
                    ForEach(store.keybinds) { entry in
                        HStack(spacing: 10) {
                            Text(KeybindCommandOption.label(for: entry.command, arg: entry.arg))
                                .font(.system(size: 12.5, weight: .semibold))
                                .lineLimit(1)
                                .frame(maxWidth: .infinity, alignment: .leading)

                            Button {
                                toggleRecording(.existing(entry.id))
                            } label: {
                                Text(recordingTarget == .existing(entry.id)
                                     ? "Press keys…"
                                     : (entry.shortcut?.display ?? entry.keys))
                                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                    .foregroundStyle(entry.shortcut == nil ? .orange : .primary)
                                    .padding(.horizontal, 10)
                                    .frame(minWidth: 74, minHeight: 24)
                                    .background {
                                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                                            .fill(recordingTarget == .existing(entry.id)
                                                  ? Color.accentColor.opacity(0.24)
                                                  : Color.primary.opacity(0.08))
                                    }
                                    .overlay {
                                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                                            .strokeBorder(recordingTarget == .existing(entry.id)
                                                          ? Color.accentColor
                                                          : Color.primary.opacity(0.08), lineWidth: 1)
                                    }
                            }
                            .buttonStyle(.plain)
                            .disabled(store.hasReadError)
                            .cursor(.pointingHand)
                            .help("Click and press a key combination to rebind")

                            Button {
                                if recordingTarget == .existing(entry.id) { stopRecording() }
                                store.remove(id: entry.id)
                            } label: {
                                Image(systemName: "trash")
                                    .font(.system(size: 11.5, weight: .semibold))
                                    .frame(width: 26, height: 26)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .disabled(store.hasReadError)
                            .foregroundStyle(.secondary)
                            .cursor(.pointingHand)
                            .accessibilityLabel("Remove keybind")
                            .help("Remove")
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
            case .existing(let id):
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

/// Modal sheet wrapper so Keybinds can also be edited from Customize Layout.
struct KeybindsEditorSheet: View {
    @ObservedObject var store: KeybindStore
    let onClose: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Label("Keybinds", systemImage: "command")
                    .font(.headline)
                Spacer()
                Button("Done", action: onClose)
                    .keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)

            Divider()

            ScrollView {
                KeybindsEditorContent(store: store)
                    .padding(18)
            }
        }
        .frame(width: 520, height: 520)
    }
}
