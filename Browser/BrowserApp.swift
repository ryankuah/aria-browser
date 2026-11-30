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

    private func command(_ label: String, _ name: String, requiresPanel: Bool = false, requiresFindQuery: Bool = false) -> some View {
        let componentShortcut: KeyShortcut? = AriaSDK.Policy.protectedHostCommands.contains(name)
            ? nil
            : keybinds.componentBindings(in: store.activeComponents).first {
                $0.action.kind == .command
                    && $0.action.target == name
                    && $0.action.arg == nil
            }?.shortcut
        let panelAvailable = !requiresPanel || store.canAnswer(name)
        let queryAvailable = !requiresFindQuery || browserCommandActions?.hasFindQuery == true
        let available = panelAvailable && queryAvailable
        let shortcut = available ? (componentShortcut ?? keybinds.shortcut(for: name))?.menuShortcut : nil
        return Button(label) { browserCommandActions?.run(name) }
            .keyboardShortcut(shortcut)
            .disabled(browserCommandActions == nil || !available)
    }

    private func switchProfileFromMenu(to id: String) {
        guard id != profileStore.activeProfileID else { return }
        if BrowserWindowCoordinator.shared.hasActiveDownloads(in: profileStore.activeProfileID) {
            let alert = NSAlert()
            alert.messageText = "Active Downloads in Progress"
            alert.informativeText = "Switching profiles will cancel in-progress downloads in the current profile."
            alert.alertStyle = .warning
            alert.addButton(withTitle: "Switch Anyway")
            alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        profileStore.switchProfile(to: id)
    }

    var body: some Commands {
        CommandGroup(after: .appInfo) {
            Button("Check for Updates…", action: updater.checkForUpdates)
                .disabled(!updater.canCheck)
        }
        CommandGroup(replacing: .newItem) {
            command("New Tab", "newTab")
            Divider()
            command("Open Location…", "editAddress", requiresPanel: true)
            command("Reopen Closed Tab", "reopenTab")
            command("Close Tab", "closeTab")
            command("Copy Page Link", "copyLink")
            command("Reload Page", "reload")
            command("Show History", "history", requiresPanel: true)
        }
        CommandGroup(replacing: .appSettings) {
            command("Settings…", "settings")
            command("Customize Layout…", "customize")
            command("Reset Layout to Default", "resetLayout")
            Divider()
            command("Keybinds…", "openKeybinds")
        }
        CommandMenu("Profiles") {
            ForEach(profileStore.profiles) { profile in
                Button {
                    switchProfileFromMenu(to: profile.id)
                } label: {
                    if profile.id == profileStore.activeProfileID {
                        Label("\(profile.name) (Active)", systemImage: "checkmark")
                    } else {
                        Label(profile.name, systemImage: profile.icon)
                    }
                }
            }
            Divider()
            command("Manage Profiles…", "openProfiles")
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

struct BrowserCommandActions {
    var hasFindQuery: Bool
    var run: (String) -> Void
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
