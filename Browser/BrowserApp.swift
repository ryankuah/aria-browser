import SwiftUI
import Carbon
import Sparkle

@MainActor
final class AppUpdater: ObservableObject {
    private let controller = SPUStandardUpdaterController(
        startingUpdater: true, updaterDelegate: nil, userDriverDelegate: nil
    )
    @Published private(set) var canCheck = false
    @Published private(set) var automaticallyChecks = false

    init() {
        controller.updater.publisher(for: \.canCheckForUpdates).assign(to: &$canCheck)
        controller.updater.publisher(for: \.automaticallyChecksForUpdates).assign(to: &$automaticallyChecks)
    }

    func checkForUpdates() {
        controller.checkForUpdates(nil)
    }

    func setAutomaticallyChecks(_ enabled: Bool) {
        controller.updater.automaticallyChecksForUpdates = enabled
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    override init() {
        super.init()
        NSAppleEventManager.shared().setEventHandler(
            self,
            andSelector: #selector(handleGetURLEvent(_:withReplyEvent:)),
            forEventClass: AEEventClass(kInternetEventClass),
            andEventID: AEEventID(kAEGetURL)
        )
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        urls.forEach { BrowserExternalURLRouter.shared.openExternalURL($0) }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        !BrowserExternalURLRouter.shared.focusExistingWindow()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        LayoutStore.shared.flushPendingSave()
        Task { @MainActor in
            await BrowserExternalURLRouter.shared.flushSessions()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        LayoutStore.shared.reloadConfigIfErrored()
        KeybindStore.shared.reload()
        DefaultBrowserController.shared.refresh()
    }

    @objc private func handleGetURLEvent(_ event: NSAppleEventDescriptor, withReplyEvent replyEvent: NSAppleEventDescriptor) {
        guard let urlString = event.paramDescriptor(forKeyword: keyDirectObject)?.stringValue,
              let url = URL(string: urlString) else {
            return
        }

        BrowserExternalURLRouter.shared.openExternalURL(url)
    }
}

@main
struct BrowserApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @ObservedObject private var externalURLRouter = BrowserExternalURLRouter.shared
    @StateObject private var updater = AppUpdater()

    var body: some Scene {
        WindowGroup {
            BrowserWindowView(
                externalURLRouter: externalURLRouter
            )
            .environmentObject(updater)
            .background(
                WindowAccessor { window in
                    externalURLRouter.registerApplicationWindow(window)
                }
            )
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1280, height: 820)
        .commands {
            BrowserCommands(updater: updater)
        }
    }
}

private struct BrowserCommands: Commands {
    @ObservedObject var updater: AppUpdater
    @FocusedValue(\.browserCommandActions) private var browserCommandActions

    @ObservedObject private var store = LayoutStore.shared
    @ObservedObject private var keybinds = KeybindStore.shared
    @ObservedObject private var profileStore = ProfileStore.shared

    private func command(
        _ label: String,
        _ name: String,
        componentBindings: [ComponentShortcutRow],
        requiresPanel: Bool = false,
        requiresFindQuery: Bool = false
    ) -> some View {
        let componentShortcut: KeyShortcut? = AriaSDK.Policy.protectedHostCommands.contains(name)
            ? nil
            : componentBindings.first {
                $0.action.kind == .command
                    && $0.action.target == name
                    && $0.action.arg == nil
            }?.shortcut
        let panelAvailable = !requiresPanel || store.canAnswer(name)
        let queryAvailable = !requiresFindQuery || browserCommandActions?.hasFindQuery == true
        let available = panelAvailable && queryAvailable
        let recovery = store.recoveryBindings.first(where: { $0.command == name })?.shortcut
        let resolved = name == "settings" ? KeyShortcut("cmd+,") : componentShortcut ?? keybinds.shortcut(for: name) ?? recovery
        let shortcut = available ? resolved?.menuShortcut : nil
        return Button(label) { browserCommandActions?.run(name) }
            .keyboardShortcut(shortcut)
            .disabled(browserCommandActions == nil || !available)
    }

    var body: some Commands {
        let componentBindings = keybinds.componentBindings(in: store.activeComponents)
        CommandGroup(after: .appInfo) {
            Button("Check for Updates…", action: updater.checkForUpdates)
                .disabled(!updater.canCheck)
        }
        CommandGroup(replacing: .newItem) {
            command("New Tab", "newPage", componentBindings: componentBindings)
            Divider()
            command("Open Location…", "editAddress", componentBindings: componentBindings, requiresPanel: true)
            command("Reopen Closed Tab", "reopenPage", componentBindings: componentBindings)
            command("Close Tab", "closePage", componentBindings: componentBindings)
            command("Copy Page Link", "copyLink", componentBindings: componentBindings)
            command("Reload Page", "reload", componentBindings: componentBindings)
            command("Show History", "history", componentBindings: componentBindings, requiresPanel: true)
        }
        CommandGroup(replacing: .appSettings) {
            command("Settings…", "settings", componentBindings: componentBindings)
            command("Customize Layout…", "customize", componentBindings: componentBindings)
            command("Reset Layout to Default", "resetLayout", componentBindings: componentBindings)
            Divider()
            command("Keybinds…", "openKeybinds", componentBindings: componentBindings)
        }
        CommandMenu("Profiles") {
            ForEach(profileStore.profiles) { profile in
                Button {
                    profileStore.switchProfileConfirmingDownloads(to: profile.id)
                } label: {
                    if profile.id == profileStore.activeProfileID {
                        Label("\(profile.name) (Active)", systemImage: "checkmark")
                    } else {
                        Label(profile.name, systemImage: profile.icon)
                    }
                }
            }
            Divider()
            command("Manage Profiles…", "openProfiles", componentBindings: componentBindings)
        }
    }
}

private extension KeyShortcut {
    var menuShortcut: KeyboardShortcut? {
        guard let character = key.first else { return nil }
        var modifiers: SwiftUI.EventModifiers = []
        if command { modifiers.insert(.command) }
        if shift { modifiers.insert(.shift) }
        if option { modifiers.insert(.option) }
        if control { modifiers.insert(.control) }
        return KeyboardShortcut(KeyEquivalent(character), modifiers: modifiers)
    }
}

struct BrowserCommandActions: Equatable {
    var id: ObjectIdentifier
    var hasFindQuery: Bool
    var run: (String) -> Void

    static func == (lhs: BrowserCommandActions, rhs: BrowserCommandActions) -> Bool {
        lhs.id == rhs.id && lhs.hasFindQuery == rhs.hasFindQuery
    }
}

private struct BrowserCommandActionsKey: FocusedValueKey {
    typealias Value = BrowserCommandActions
}

extension FocusedValues {
    var browserCommandActions: BrowserCommandActions? {
        get { self[BrowserCommandActionsKey.self] }
        set { self[BrowserCommandActionsKey.self] = newValue }
    }
}
