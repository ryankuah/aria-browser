import AppKit
import Foundation
import ImageIO
import Security
import SwiftUI
import UniformTypeIdentifiers
import WebKit

@MainActor
final class BrowserState: NSObject, ObservableObject, WKUIDelegate, WKDownloadDelegate {
    private static let consoleMessageLimit = 500
    private static let recentlyClosedTabLimit = 20

    @Published private(set) var tabs: [BrowserTab] = []
    @Published private(set) var bookmarks: [BrowserBookmark] = []
    @Published private(set) var historyVisits: [BrowserHistoryVisit] = []
    @Published private(set) var historyJourneys: [BrowserHistoryJourney] = []
    @Published private(set) var downloads: [BrowserDownload] = []
    private(set) var consoleMessages: [BrowserConsoleMessage] = []
    @Published private(set) var consoleRevision: UInt64 = 0
    var isConsoleVisible = false {
        didSet {
            if isConsoleVisible, !oldValue {
                consoleRevision &+= 1
            }
        }
    }
    @Published private(set) var toasts: [BrowserToast] = []
    @Published private(set) var zoomHUD: BrowserZoomHUD?
    @Published var selectedTabID: BrowserTab.ID? {
        didSet {
            refreshElementFullscreenState()
            syncTabMediaPolling()
        }
    }
    @Published private(set) var hasLoadedStartupData = false
    /// Counts up each time the active tab commits a navigation, so components can hear about page changes.
    @Published private(set) var activePageCommits = 0
    @Published private(set) var bezelStyle: BrowserBezelStyle = .defaultStyle
    @Published private(set) var searchEngine: BrowserSearchEngine = .google
    @Published private(set) var componentPageScripts: [ComponentPageScript] = []
    @Published private(set) var databasePath = ""
    @Published private(set) var databaseTables: [StoredDatabaseTable] = []
    @Published private(set) var databaseQueries: [String: StoredDatabaseQueryResult] = [:]
    @Published private(set) var databaseKV: [String: [String: AnyJSON]] = [:]
    @Published private(set) var databaseSettings: [String: String] = [:]
    @Published private(set) var databaseLastError: String?
    @Published private(set) var databaseLastChanges = 0
    @Published var loginCredentials: [StoredLoginCredential] = []
    @Published private(set) var passwordLastError: String?
    /// Password filling, passkeys and the video control, set in the layout editor's WebView inspector.
    @Published var pageContentSettings = PageContentSettings()
    @Published var passkeys: [StoredPasskey] = []
    /// Sites where Aria doesn't offer to save passwords.
    @Published var neverSaveOrigins: [String] = []
    let pageContentRuntime = PageContentRuntime()
    /// The autofill list Aria draws under the field being typed in, and the control over the video
    /// under the pointer. Their layout is `LayoutStore.pageContent`.
    @Published var autofillOverlay: AutofillOverlay?
    @Published var videoOverlay: VideoOverlay?
    @Published private var mountRequestedTabIDs: Set<BrowserTab.ID> = []
    @Published private var tabStateRevision = 0
    @Published private var mediaPermissionDecisionsByOrigin: [String: [BrowserMediaDeviceKind: Bool]] = [:]
    @Published private(set) var isElementFullscreenActive = false
    @Published private(set) var activeProfileID: String
    /// What find in page last looked for, and whether it was on the page. Nil before a search.
    @Published private(set) var findQuery = ""
    @Published private(set) var findMatched: Bool?
    /// Counts up each time find in page is asked for, so a find field showing it takes the keyboard.
    @Published private(set) var findFocus = 0
    /// What's being typed into the address fields, which list providers like Suggestions read.
    @Published private(set) var address = AddressEditing()
    /// What's typed into Fields set up as named inputs, by name, for list providers to read.
    @Published private(set) var inputs: [String: String] = [:]
    /// The row ID ↑ and ↓ highlighted in each list, keyed by list node ID (or list name).
    @Published private(set) var listSelection: [String: String] = [:]

    let sdk = AriaSDK()
    var hasNoticesAddon = false
    var onNoticeAction: ((PieceAction, String) -> Void)?
    var onPageEvent: ((String, String, AnyJSON) -> Void)?
    private(set) var historyRevision: UInt64 = 0
    private(set) var databaseRevision: UInt64 = 0
    var passwordsRevision: UInt64 = 0
    var isHistoryVisible = false {
        didSet {
            if isHistoryVisible, !oldValue, isHistoryDirty || historyVisits.isEmpty {
                refreshHistoryEntries()
            }
        }
    }
    private var isHistoryDirty = true
    private(set) var historyVisitFaviconsByID: [Int64: NSImage] = [:]
    private(set) var historyNodeFaviconsByID: [Int64: NSImage] = [:]

    private(set) var persistence: BrowserPersistenceStore
    private var websiteDataStore: WKWebsiteDataStore
    private let downloadDirectory: URL
    private(set) var profileGeneration: UInt64 = 0
    private var windowRegistrationID: UUID?
    private var windowSessionID: String = BrowserDatabase.defaultSessionID
    private var windowCloseObserver: NSObjectProtocol?
    private weak var observedWindow: NSWindow?
    private var startupLoadTask: Task<Void, Never>?
    private var historyRefreshTask: Task<Void, Never>?
    private var databaseRefreshTask: Task<Void, Never>?
    private var passwordRefreshTask: Task<Void, Never>?
    private var sessionPersistenceTask: Task<Void, Never>?
    private var mountedTabIDs: Set<BrowserTab.ID> = []
    private var pendingTabLoads: [BrowserTab.ID: URL] = [:]
    private var bookmarkFaviconTasks: [BrowserBookmark.ID: Task<Void, Never>] = [:]
    private var activeDownloads: [BrowserDownload.ID: WKDownload] = [:]
    private var activeDownloadProgressObservations: [BrowserDownload.ID: [NSKeyValueObservation]] = [:]
    private var activeDownloadProgressSnapshots: [BrowserDownload.ID: (receivedBytes: Int64, date: Date)] = [:]
    private var lastDownloadUIPublishByID: [BrowserDownload.ID: Date] = [:]
    private var downloadIDsByDownload: [ObjectIdentifier: BrowserDownload.ID] = [:]
    private var destinationDirectoriesByDownload: [ObjectIdentifier: URL] = [:]
    private var pendingDownloadRequests: [UUID: DownloadRequestLoader] = [:]
    private var downloadContexts: [BrowserDownload.ID: DownloadContext] = [:]
    private var reservedDownloadURLs: [ObjectIdentifier: URL] = [:]
    private var toastIDsByDownloadID: [BrowserDownload.ID: BrowserToast.ID] = [:]
    private var toastIDsByTag: [String: BrowserToast.ID] = [:]
    private var mediaPermissionRequests: [BrowserToast.ID: BrowserMediaPermissionRequest] = [:]
    /// Questions shown as notification cards, waiting for an answer.
    private var pendingDialogs: [BrowserToast.ID: PendingDialog] = [:]

    private struct PendingDialog {
        /// The tab that asked, so closing it answers for it.
        let tabID: BrowserTab.ID?
        /// Takes the button picked, or nil when dismissed, and what was typed into each field.
        let answer: (String?, [String: String]) -> Void
    }
    private var externalApplicationPromptURLs: Set<String> = []
    private var toastDismissalTasks: [BrowserToast.ID: Task<Void, Never>] = [:]
    private var zoomHUDDismissalTask: Task<Void, Never>?
    private var recentlyClosedTabs: [RecentlyClosedTab] = []
    private var isApplyingStoredState = false
    private var historyCursorByTabID: [BrowserTab.ID: BrowserHistoryCursor] = [:]
    private var historyURLByTabID: [BrowserTab.ID: String] = [:]
    private var historyRecordTasksByTabID: [BrowserTab.ID: Task<Void, Never>] = [:]
    private var historyCursorSourceByTabID: [BrowserTab.ID: BrowserTab.ID] = [:]
    private var parentTabIDByTabID: [BrowserTab.ID: BrowserTab.ID] = [:]

    var activeDownloadIDs: Set<UUID> {
        Set(activeDownloads.keys).union(pendingDownloadRequests.keys)
    }

    var activeTab: BrowserTab? {
        tabs.first { $0.id == selectedTabID }
    }

    var visibleTabs: [BrowserTab] {
        tabs.filter { bookmarkID(owning: $0.id) == nil }
    }

    var activeMediaPermissionSnapshot: BrowserMediaPermissionSnapshot {
        guard let originKey = activeOriginKey else {
            return BrowserMediaPermissionSnapshot(
                hasActivePage: false,
                isCameraAllowed: false,
                isMicrophoneAllowed: false
            )
        }

        let decisions = mediaPermissionDecisionsByOrigin[originKey] ?? [:]
        return BrowserMediaPermissionSnapshot(
            hasActivePage: true,
            isCameraAllowed: decisions[.camera] == true,
            isMicrophoneAllowed: decisions[.microphone] == true
        )
    }

    var downloadsDirectoryDisplayPath: String {
        let path = downloadDirectory.path
        let homePath = FileManager.default.homeDirectoryForCurrentUser.path

        if path == homePath {
            return "~"
        }

        if path.hasPrefix(homePath + "/") {
            return "~" + path.dropFirst(homePath.count)
        }

        return path
    }

    func openDownloadsFolder() {
        NSWorkspace.shared.activateFileViewerSelecting([downloadDirectory])
    }

    func copyDownloadsDirectoryPath() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(downloadDirectory.path, forType: .string)
    }

    override init() {
        let initialProfile = ProfileStore.shared.activeProfile
        activeProfileID = initialProfile.id
        downloadDirectory = Self.downloadsDirectory
        websiteDataStore = ProfileStore.shared.websiteDataStore(for: initialProfile)
        persistence = BrowserPersistenceStoreRegistry.shared.store(for: initialProfile)
        super.init()
        pageContentRuntime.browser = self
        let registration = BrowserWindowCoordinator.shared.register(self)
        windowRegistrationID = registration.registrationID
        windowSessionID = registration.sessionID
        AddonRuntime.shared.onDetectorsChanged = {
            for browser in BrowserWindowCoordinator.shared.browsers {
                browser.applyPageScriptsToOpenTabs()
            }
        }
        loadPersistedState()
    }

    func switchProfile(to profile: BrowserProfile) {
        _ = performProfileSwitch(to: profile)
    }

    /// Watches the hosting window so its session can be handed off or discarded when it closes.
    /// AppKit doesn't post `willClose` on quit, so quitting keeps every session as it was.
    func attachWindow(_ window: NSWindow?) {
        guard let window, window !== observedWindow else { return }
        if let windowCloseObserver {
            NotificationCenter.default.removeObserver(windowCloseObserver)
        }
        observedWindow = window
        windowCloseObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification,
            object: window,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.windowWillClose()
            }
        }
    }

    /// Stops loading the session, history, database and passwords, and the toast and zoom timers.
    private func cancelLoadsAndTimers() {
        for task in [startupLoadTask, historyRefreshTask, databaseRefreshTask, passwordRefreshTask, zoomHUDDismissalTask] {
            task?.cancel()
        }
        (startupLoadTask, historyRefreshTask, databaseRefreshTask, passwordRefreshTask, zoomHUDDismissalTask) = (nil, nil, nil, nil, nil)
        toastDismissalTasks.values.forEach { $0.cancel() }
        toastDismissalTasks.removeAll()
    }

    private func windowWillClose() {
        if let windowCloseObserver {
            NotificationCenter.default.removeObserver(windowCloseObserver)
            self.windowCloseObserver = nil
        }

        // Break view-layer callback cycles and release all WKWebViews/timers owned by this window.
        onNoticeAction = nil
        onPageEvent = nil
        cancelLoadsAndTimers()
        for task in bookmarkFaviconTasks.values { task.cancel() }
        bookmarkFaviconTasks.removeAll()
        for task in historyRecordTasksByTabID.values { task.cancel() }
        historyRecordTasksByTabID.removeAll()
        pageContentRuntime.cancelAll()
        for tab in tabs {
            tab.prepareForClose()
        }

        guard let registrationID = windowRegistrationID else { return }
        windowRegistrationID = nil
        let closingSessionID = windowSessionID
        let store = persistence
        let successor = BrowserWindowCoordinator.shared.unregister(id: registrationID)

        if closingSessionID != BrowserDatabase.defaultSessionID {
            // Only the primary session is restored at launch, so a closed secondary window's tabs go with it.
            sessionPersistenceTask?.cancel()
            sessionPersistenceTask = nil
            Task { await store.deleteSession(sessionID: closingSessionID) }
        } else if let successor {
            sessionPersistenceTask?.cancel()
            sessionPersistenceTask = nil
            successor.adoptPrimarySession()
        }
    }

    /// Moves this window's tabs into the primary session after the primary window closed.
    func adoptPrimarySession() {
        let previous = windowSessionID
        guard previous != BrowserDatabase.defaultSessionID else { return }
        windowSessionID = BrowserDatabase.defaultSessionID
        sessionPersistenceTask?.cancel()
        sessionPersistenceTask = nil
        let store = persistence
        let snapshot = hasLoadedStartupData ? sessionSnapshot() : nil
        Task {
            if let snapshot {
                await store.saveSession(
                    sessionID: BrowserDatabase.defaultSessionID,
                    tabs: snapshot.tabs,
                    selectedTabID: snapshot.selectedTabID
                )
            }
            await store.deleteSession(sessionID: previous)
        }
    }

    func switchProfileAndAwaitFlush(to profile: BrowserProfile) async {
        let flushTask = performProfileSwitch(to: profile)
        await flushTask?.value
    }

    @discardableResult
    private func performProfileSwitch(to profile: BrowserProfile) -> Task<Void, Never>? {
        guard profile.id != activeProfileID else { return nil }

        profileGeneration &+= 1

        // Collect outgoing session & any in-progress downloads that are being cancelled.
        sessionPersistenceTask?.cancel()
        sessionPersistenceTask = nil
        let outgoingPersistence = persistence
        let outgoingSessionID = windowSessionID
        let outgoingSnapshot = hasLoadedStartupData ? sessionSnapshot() : nil
        let cancelledAt = Date()
        var cancelledDownloads: [BrowserDownload] = []
        let activeIDs = activeDownloadIDs
        for var item in downloads where activeIDs.contains(item.id) || item.status == .inProgress {
            item.status = .failed
            item.finishedAt = cancelledAt
            item.speedBytesPerSecond = nil
            item.errorMessage = "Canceled when switching profiles"
            item.retryAvailable = false
            cancelledDownloads.append(item)
        }

        let flushTask: Task<Void, Never>? = (outgoingSnapshot != nil || !cancelledDownloads.isEmpty) ? Task {
            for item in cancelledDownloads {
                await outgoingPersistence.saveDownload(item)
            }
            if let outgoingSnapshot {
                await outgoingPersistence.saveSession(
                    sessionID: outgoingSessionID,
                    tabs: outgoingSnapshot.tabs,
                    selectedTabID: outgoingSnapshot.selectedTabID
                )
            }
        } : nil

        cancelLoadsAndTimers()

        for download in activeDownloads.values {
            download.cancel { _ in }
        }
        activeDownloads.removeAll()
        activeDownloadProgressObservations.values.flatMap { $0 }.forEach { $0.invalidate() }
        activeDownloadProgressObservations.removeAll()
        activeDownloadProgressSnapshots.removeAll()
        downloadIDsByDownload.removeAll()
        destinationDirectoriesByDownload.removeAll()
        pendingDownloadRequests.values.forEach { $0.cancel() }
        pendingDownloadRequests.removeAll()
        downloadContexts.removeAll()
        reservedDownloadURLs.removeAll()
        toastIDsByDownloadID.removeAll()
        toastIDsByTag.removeAll()
        let pendingMedia = Array(mediaPermissionRequests.values)
        mediaPermissionRequests.removeAll()
        for request in pendingMedia {
            request.handler(.deny)
        }
        cancelAllDialogs()

        for tab in tabs {
            tab.prepareForClose()
        }

        isApplyingStoredState = true
        resetStoredBrowserState()
        downloads = []
        consoleMessages = []
        toasts = []
        zoomHUD = nil
        historyVisits = []
        historyJourneys = []
        historyVisitFaviconsByID = [:]
        historyNodeFaviconsByID = [:]
        historyRevision &+= 1
        databasePath = ""
        databaseTables = []
        databaseQueries = [:]
        databaseKV = [:]
        databaseSettings = [:]
        databaseLastError = nil
        databaseLastChanges = 0
        databaseRevision &+= 1
        loginCredentials = []
        passwordLastError = nil
        passwordsRevision &+= 1
        pageContentRuntime.cancelAll()
        autofillOverlay = nil
        videoOverlay = nil
        pageContentSettings = PageContentSettings()
        passkeys = []
        neverSaveOrigins = []
        mediaPermissionDecisionsByOrigin = [:]
        bezelStyle = .defaultStyle
        searchEngine = .google
        findQuery = ""
        findMatched = nil
        address = AddressEditing()
        inputs = [:]
        listSelection = [:]
        hasLoadedStartupData = false

        activeProfileID = profile.id
        websiteDataStore = ProfileStore.shared.websiteDataStore(for: profile)
        persistence = BrowserPersistenceStoreRegistry.shared.store(for: profile)
        isApplyingStoredState = false

        loadPersistedState()
        return flushTask
    }

    deinit {
        startupLoadTask?.cancel()
        historyRefreshTask?.cancel()
        databaseRefreshTask?.cancel()
        passwordRefreshTask?.cancel()
        sessionPersistenceTask?.cancel()
        bookmarkFaviconTasks.values.forEach { $0.cancel() }
        historyRecordTasksByTabID.values.forEach { $0.cancel() }
        historyCursorSourceByTabID.removeAll()
        toastDismissalTasks.values.forEach { $0.cancel() }
        zoomHUDDismissalTask?.cancel()
        if let registrationID = windowRegistrationID {
            Task { @MainActor in
                BrowserWindowCoordinator.shared.unregister(id: registrationID)
            }
        }
    }

    func newTab(url: URL? = nil) {
        _ = createTab(url: url, persist: true)
    }

    func openInternalPage(_ page: BrowserInternalPage) {
        if page.isSettings {
            if let existingSettingsTab = tabs.first(where: { BrowserInternalPage.page(for: $0.url)?.isSettings == true }) {
                if BrowserInternalPage.page(for: existingSettingsTab.url) != page {
                    existingSettingsTab.load(page.url)
                }
                selectTab(id: existingSettingsTab.id)
                return
            }
        }
        if let existing = tabs.first(where: { BrowserInternalPage.page(for: $0.url) == page }) {
            selectTab(id: existing.id)
            return
        }
        _ = createTab(
            url: page.url,
            persist: true,
            parentTabID: selectedTabID
        )
    }

    func closeInternalPage(_ page: BrowserInternalPage) {
        if let activeTab, BrowserInternalPage.page(for: activeTab.url) == page {
            closeTab(id: activeTab.id)
            return
        }
        if let existing = tabs.first(where: { BrowserInternalPage.page(for: $0.url) == page }) {
            closeTab(id: existing.id)
        }
    }

    func openExternalURL(_ url: URL) {
        guard BrowserNavigation.isAllowedExternalURL(url) else {
            return
        }

        newTab(url: url)
    }

    private func promptToOpenExternalApplication(_ url: URL, from tab: BrowserTab, sourceURL: URL?) {
        let promptURLString = url.absoluteString
        guard !externalApplicationPromptURLs.contains(promptURLString),
              let applicationURL = NSWorkspace.shared.urlForApplication(toOpen: url) else {
            return
        }

        externalApplicationPromptURLs.insert(promptURLString)

        let applicationName = Self.applicationDisplayName(at: applicationURL)
        let sourceDescription = Self.externalApplicationSourceDescription(for: sourceURL ?? tab.currentURL)
        let schemeDescription = url.scheme?.lowercased() ?? "external"

        let title = "Open \(applicationName)?"
        let message = "\(sourceDescription) wants to open a \(schemeDescription) link in \(applicationName)."
        ask(kind: .mediaPermission, title: title, message: message, icon: "arrow.up.forward.app",
            source: sourceDescription,
            actions: [BrowserNoticeAction(id: "cancel", label: "Cancel"), BrowserNoticeAction(id: "open", label: "Open", primary: true)],
            tabID: tab.id,
            fallback: {
                let alert = NSAlert()
                alert.alertStyle = .warning
                alert.icon = NSWorkspace.shared.icon(forFile: applicationURL.path)
                alert.messageText = title
                alert.informativeText = message
                alert.addButton(withTitle: "Open")
                alert.addButton(withTitle: "Cancel")
                runAlert(alert, attachedTo: tab.webView.window) { [weak self] response in
                    self?.externalApplicationPromptURLs.remove(promptURLString)
                    if response == .alertFirstButtonReturn { NSWorkspace.shared.open(url) }
                }
            },
            answer: { [weak self] action, _ in
                self?.externalApplicationPromptURLs.remove(promptURLString)
                if action == "open" { NSWorkspace.shared.open(url) }
            })
    }

    @discardableResult
    private func createTab(
        url: URL?,
        persist: Bool,
        parentTabID: BrowserTab.ID? = nil
    ) -> BrowserTab {
        let sourceTabID = selectedTabID
        let tab = makeTab(url: url)
        historyCursorByTabID[tab.id] = BrowserHistoryCursor(journeyID: UUID())
        if let parentTabID,
           tabs.contains(where: { $0.id == parentTabID }) {
            parentTabIDByTabID[tab.id] = parentTabID
        }
        insertTab(tab, after: sourceTabID)
        selectedTabID = tab.id

        if persist {
            persistSession()
        }

        if let url {
            load(url, in: tab)
        }

        return tab
    }

    func closeTab(id: BrowserTab.ID) {
        guard let index = tabs.firstIndex(where: { $0.id == id }) else {
            return
        }

        let closingTab = tabs[index]
        cancelDialogs(forTab: id)
        pageContentRuntime.cancel(tabID: id)
        hidePageContentOverlays(tabID: id)
        rememberClosedTab(closingTab, position: index)
        closingTab.prepareForClose()

        let wasSelected = selectedTabID == id
        let parentTabID = parentTabIDByTabID.removeValue(forKey: id)
        mountRequestedTabIDs.remove(id)
        mountedTabIDs.remove(id)
        pendingTabLoads.removeValue(forKey: id)
        historyCursorByTabID.removeValue(forKey: id)
        historyURLByTabID.removeValue(forKey: id)
        historyRecordTasksByTabID.removeValue(forKey: id)?.cancel()
        historyCursorSourceByTabID.removeValue(forKey: id)
        clearBookmarkTabBinding(for: id)

        tabs.remove(at: index)

        if wasSelected {
            if let parentTabID,
               tabs.contains(where: { $0.id == parentTabID }) {
                selectedTabID = parentTabID
            } else {
                selectedTabID = replacementSelectedTabID(closedIndex: index)
            }
        }

        refreshElementFullscreenState()
        persistSession()
    }

    func closeActiveTab() {
        guard let activeTab else {
            return
        }

        closeTab(id: activeTab.id)
    }

    func reopenLastClosedTab() {
        guard let closedTab = recentlyClosedTabs.popLast() else {
            return
        }

        let tab = makeTab(
            id: closedTab.id,
            title: closedTab.title,
            url: closedTab.url
        )
        historyCursorByTabID[tab.id] = BrowserHistoryCursor(journeyID: UUID())
        if let parentTabID = closedTab.parentTabID {
            parentTabIDByTabID[tab.id] = parentTabID
        }

        let insertionIndex = min(closedTab.position, tabs.count)
        tabs.insert(tab, at: insertionIndex)
        selectedTabID = tab.id

        if let url = closedTab.url {
            load(url, in: tab)
        }

        persistSession()
    }

    private func resolvedTab(id: BrowserTab.ID?) -> BrowserTab? {
        guard let id else { return activeTab }
        return tabs.first { $0.id == id }
    }

    func copyActivePageLink(tabID: BrowserTab.ID? = nil) {
        guard let url = resolvedTab(id: tabID)?.currentURL else {
            return
        }

        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(url.absoluteString, forType: .string)
    }

    func selectTab(id: BrowserTab.ID) {
        guard tabs.contains(where: { $0.id == id }) else {
            return
        }

        selectedTabID = id
        persistSession()
    }

    func selectNavigationItem(atShortcutIndex shortcutIndex: Int) {
        guard (1...9).contains(shortcutIndex) else {
            return
        }

        if bookmarks.indices.contains(shortcutIndex - 1) {
            openBookmark(id: bookmarks[shortcutIndex - 1].id)
            return
        }

        let tabIndex = shortcutIndex - bookmarks.count - 1
        let selectableTabs = visibleTabs
        guard selectableTabs.indices.contains(tabIndex) else {
            return
        }

        selectTab(id: selectableTabs[tabIndex].id)
    }

    func moveVisibleTab(id: BrowserTab.ID, before targetID: BrowserTab.ID?) {
        guard id != targetID,
              bookmarkID(owning: id) == nil,
              let sourceIndex = tabs.firstIndex(where: { $0.id == id }) else {
            return
        }

        let tab = tabs.remove(at: sourceIndex)
        let insertionIndex: Int

        if let targetID,
           bookmarkID(owning: targetID) == nil,
           let targetIndex = tabs.firstIndex(where: { $0.id == targetID }) {
            insertionIndex = targetIndex
        } else if let lastVisibleIndex = tabs.lastIndex(where: { bookmarkID(owning: $0.id) == nil }) {
            insertionIndex = tabs.index(after: lastVisibleIndex)
        } else {
            insertionIndex = tabs.endIndex
        }

        tabs.insert(tab, at: insertionIndex)
        persistSession()
    }

    func navigateAddress(_ address: String) -> Bool {
        guard let url = BrowserNavigation.url(from: address, searchEngine: searchEngine) else {
            return false
        }

        if let activeTab {
            load(url, in: activeTab)
        } else {
            newTab(url: url)
        }

        return true
    }

    func openNewTab(from address: String) -> Bool {
        guard let url = BrowserNavigation.url(from: address, searchEngine: searchEngine) else {
            return false
        }

        newTab(url: url)
        return true
    }

    func openBookmark(id: BrowserBookmark.ID) {
        guard let bookmarkIndex = bookmarks.firstIndex(where: { $0.id == id }) else {
            return
        }

        if let tabID = bookmarks[bookmarkIndex].tabID,
           tabs.contains(where: { $0.id == tabID }) {
            selectedTabID = tabID
            persistSession()
            return
        }

        let bookmark = bookmarks[bookmarkIndex]
        let tab = makeTab(title: bookmark.displayTitle, url: bookmark.url)
        historyCursorByTabID[tab.id] = BrowserHistoryCursor(journeyID: UUID())
        bookmarks[bookmarkIndex].tabID = tab.id
        tabs.insert(tab, at: insertionIndexForBookmark(at: bookmarkIndex))
        selectedTabID = tab.id
        persistSession()
        load(bookmark.url, in: tab)
    }

    func bookmarkTab(id: BrowserTab.ID) {
        guard let tab = tabs.first(where: { $0.id == id }),
              let url = tab.currentURL,
              BrowserNavigation.isAllowedNavigationURL(url) else {
            return
        }

        clearBookmarkTabBinding(for: id)

        if let bookmarkIndex = bookmarks.firstIndex(where: { BrowserNavigation.isSameBookmarkPage($0.url, url) }) {
            bookmarks[bookmarkIndex].tabID = id
            bookmarks[bookmarkIndex].title = tab.displayTitle
            if bookmarks[bookmarkIndex].favicon == nil {
                bookmarks[bookmarkIndex].favicon = tab.favicon
            }
            persistBookmark(bookmarks[bookmarkIndex], position: bookmarkIndex)
            persistSession()
            return
        }

        let bookmark = BrowserBookmark(
            id: UUID(),
            title: tab.displayTitle,
            url: url,
            favicon: tab.favicon,
            tabID: id
        )

        bookmarks.append(bookmark)
        persistBookmark(bookmark, position: bookmarks.count - 1)
        loadBookmarkFaviconIfNeeded(bookmark)
        persistSession()
    }

    func unpinTab(id: BrowserTab.ID) {
        if let bookmarkID = bookmarkID(owning: id) {
            removeBookmark(id: bookmarkID)
            persistSession()
            return
        }

        guard let tab = tabs.first(where: { $0.id == id }),
              let url = tab.currentURL,
              let bookmark = bookmark(for: url) else {
            return
        }

        removeBookmark(id: bookmark.id)
        persistSession()
    }

    func unpinBookmark(id: BrowserBookmark.ID) {
        guard bookmarks.contains(where: { $0.id == id }) else {
            return
        }

        removeBookmark(id: id)
        persistSession()
    }

    func promptToEditBookmarkURL(id: BrowserBookmark.ID) {
        promptToEditBookmarkURL(id: id, draftURL: nil)
    }

    func copyBookmarkURL(id: BrowserBookmark.ID) {
        guard let bookmark = bookmarks.first(where: { $0.id == id }) else {
            return
        }

        copyToPasteboard(bookmark.url.absoluteString)
    }

    func shouldMountWebView(for tab: BrowserTab) -> Bool {
        if BrowserNavigation.isInternalPageURL(tab.url) {
            return false
        }

        return tab.url != nil || mountRequestedTabIDs.contains(tab.id) || mountedTabIDs.contains(tab.id)
    }

    func webViewDidMount(for tabID: BrowserTab.ID) {
        mountedTabIDs.insert(tabID)

        guard let tab = tabs.first(where: { $0.id == tabID }) else {
            return
        }

        tab.setActiveForMediaPolling(tab.id == selectedTabID)
        tab.startMediaPlaybackMonitoring()

        if let url = pendingTabLoads.removeValue(forKey: tabID) {
            load(url, in: tab)
        }
    }

    private func syncTabMediaPolling() {
        for tab in tabs {
            tab.setActiveForMediaPolling(tab.id == selectedTabID)
        }
    }

    func goBack(tabID: BrowserTab.ID? = nil) {
        resolvedTab(id: tabID)?.goBack()
    }

    func goForward(tabID: BrowserTab.ID? = nil) {
        resolvedTab(id: tabID)?.goForward()
    }

    func reloadOrStop(tabID: BrowserTab.ID? = nil) {
        resolvedTab(id: tabID)?.reloadOrStop()
    }

    func retryActivePageFailure(tabID: BrowserTab.ID? = nil) {
        resolvedTab(id: tabID)?.retryPageFailure()
    }

    func zoomInActiveTab(tabID: BrowserTab.ID? = nil) {
        updateActiveTabZoom(tabID: tabID) { tab in
            tab.zoomIn()
        }
    }

    func zoomOutActiveTab(tabID: BrowserTab.ID? = nil) {
        updateActiveTabZoom(tabID: tabID) { tab in
            tab.zoomOut()
        }
    }

    func resetActiveTabZoom(tabID: BrowserTab.ID? = nil) {
        updateActiveTabZoom(tabID: tabID) { tab in
            tab.resetZoom()
        }
    }

    func findInActivePage(_ query: String, backwards: Bool, tabID: BrowserTab.ID? = nil, completion: @escaping (Bool) -> Void) {
        guard let targetTab = resolvedTab(id: tabID) else {
            completion(false)
            return
        }

        targetTab.findInPage(query, backwards: backwards, completion: completion)
    }

    func clearActiveFindSelection(tabID: BrowserTab.ID? = nil) {
        resolvedTab(id: tabID)?.clearFindSelection()
        findQuery = ""
        findMatched = nil
    }

    /// Finds `query` in `tabID` (or the active page) and remembers it, so find next and previous can repeat it.
    func find(_ query: String, backwards: Bool = false, tabID: BrowserTab.ID? = nil) {
        findQuery = query
        guard !query.isEmpty else {
            findMatched = nil
            resolvedTab(id: tabID)?.clearFindSelection()
            return
        }
        findInActivePage(query, backwards: backwards, tabID: tabID) { [weak self] matched in
            guard self?.findQuery == query else { return }
            self?.findMatched = matched
        }
    }

    func findAgain(backwards: Bool, tabID: BrowserTab.ID? = nil) {
        find(findQuery, backwards: backwards, tabID: tabID)
    }

    /// Asks the find fields to take the keyboard.
    func focusFind() {
        findFocus += 1
    }

    // MARK: Address editing

    /// Starts typing an address: in `.navigate` mode for the page showing, or `.newTab` mode for a new tab.
    func beginAddress(_ mode: AddressEditing.Mode, text: String) {
        address = AddressEditing(isEditing: true, mode: mode, text: text, focus: address.focus + 1, tabID: selectedTabID)
        clearListSelection()
    }

    func typeAddress(_ text: String) {
        guard address.text != text || !address.isEditing || address.preview != nil else { return }
        if !address.isEditing { address.tabID = selectedTabID }
        address.isEditing = true
        address.text = text
        address.preview = nil
        clearListSelection()
    }

    /// Shows `text` in the address field without changing what's typed, so lists that filter by the
    /// address keep their rows. Nil shows what's typed again. Typing carries on from the shown text.
    func previewAddress(_ text: String?) {
        guard address.isEditing, address.preview != text else { return }
        address.preview = text
    }

    func endAddress() {
        guard address.isEditing || !address.text.isEmpty else { return }
        address = AddressEditing(focus: address.focus)
        clearListSelection()
    }

    // MARK: Inputs and list selection

    /// What an input holds: "address" while one is typed, "find" for Find in Page, or a named input.
    func inputValue(_ name: String) -> String {
        switch name {
        case "address": address.isEditing ? address.text : ""
        case "find": findQuery
        default: inputs[name] ?? ""
        }
    }

    func setInput(_ name: String, _ text: String) {
        guard !name.isEmpty, inputs[name, default: ""] != text else { return }
        if text.isEmpty { inputs[name] = nil } else { inputs[name] = text }
        clearListSelection()
    }

    /// Highlights row `rowID` of the list `list`, or clears highlight when `rowID` is nil.
    func selectListRow(_ list: String, _ rowID: String?) {
        if listSelection[list] != rowID { listSelection[list] = rowID }
    }

    /// What's typed changed, so the rows have too: nothing stays highlighted.
    func clearListSelection() {
        if !listSelection.isEmpty { listSelection = [:] }
    }

    /// Opens what was typed: a new tab in `.newTab` mode, else in the page showing.
    func submitAddress(_ text: String?) {
        let typed = (text ?? address.shown).trimmingCharacters(in: .whitespacesAndNewlines)
        let mode = address.mode
        endAddress()
        guard !typed.isEmpty else { return }
        if mode == .newTab || activeTab == nil { _ = openNewTab(from: typed) } else { _ = navigateAddress(typed) }
    }

    /// Gives the keyboard back to the page showing.
    func focusActivePage() {
        guard let webView = activeTab?.webView, let window = webView.window else { return }
        window.makeFirstResponder(webView)
    }

    func toggleMuteTab(id: BrowserTab.ID) {
        tabs.first(where: { $0.id == id })?.toggleMuted()
    }

    func clearConsoleMessages() {
        consoleMessages = []
        if isConsoleVisible {
            consoleRevision &+= 1
        }
    }

    func receiveConsoleMessage(_ body: Any) {
        guard let payload = body as? [String: Any] else {
            appendConsoleMessage(
                level: "log",
                message: String(describing: body),
                url: nil,
                source: "page"
            )
            return
        }

        appendConsoleMessage(
            level: payload["level"] as? String ?? "log",
            message: payload["message"] as? String ?? "",
            url: payload["url"] as? String,
            source: payload["source"] as? String ?? "page"
        )
    }

    func receiveMediaStateMessage(_ body: Any, webView: BrowserWebView?, frameInfo: WKFrameInfo) {
        guard let webView,
              let tab = tabs.first(where: { $0.webView === webView }) else {
            return
        }

        tab.receiveMediaState(body, frameInfo: frameInfo)
    }

    func receivePageEventMessage(_ body: Any, webView: BrowserWebView?, frameInfo: WKFrameInfo) {
        guard let webView,
              let tab = tabs.first(where: { $0.webView === webView }),
              let rawJSON = body as? String else {
            return
        }

        receivePageEventJSON(rawJSON, tab: tab, frameInfo: frameInfo)
    }

    func receivePageEventJSON(_ rawJSON: String, tab: BrowserTab, frameInfo: WKFrameInfo? = nil) {
        guard let data = rawJSON.data(using: .utf8),
              let parsed = try? JSONDecoder().decode(AnyJSON.self, from: data),
              let component = parsed["component"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines),
              !component.isEmpty,
              let name = parsed["name"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines),
              !name.isEmpty else {
            return
        }
        // Older copies of the PasswordManager component asked to save logins themselves; Aria does now.
        if component == "PasswordManager" && name == "loginSubmitted" { return }

        let verifiedOrigin: String
        let verifiedHref: String
        let isMainFrame: Bool
        if let frameInfo {
            let secOrigin = frameInfo.securityOrigin
            let rawOrigin = secOrigin.host.isEmpty
                ? ""
                : (secOrigin.port == 0
                    ? "\(secOrigin.`protocol`)://\(secOrigin.host)"
                    : "\(secOrigin.`protocol`)://\(secOrigin.host):\(secOrigin.port)")
            verifiedOrigin = StoredLoginCredential.parseOrigin(from: rawOrigin)?.origin
                ?? StoredLoginCredential.normalizedOrigin(for: frameInfo.request.url)
                ?? ""
            verifiedHref = frameInfo.request.url?.absoluteString ?? tab.url?.absoluteString ?? ""
            isMainFrame = frameInfo.isMainFrame
        } else {
            verifiedOrigin = StoredLoginCredential.normalizedOrigin(for: tab.url) ?? ""
            verifiedHref = tab.url?.absoluteString ?? ""
            isMainFrame = true
        }

        let eventPayload: AnyJSON = .object([
            "component": AnyJSON(component),
            "name": AnyJSON(name),
            "data": parsed["data"] ?? .null,
            "origin": AnyJSON(verifiedOrigin),
            "href": AnyJSON(verifiedHref),
            "isMainFrame": AnyJSON(isMainFrame),
            "tabId": AnyJSON(tab.id.uuidString),
            "isActiveTab": AnyJSON(tab.id == selectedTabID),
        ])
        onPageEvent?(component, name, eventPayload)
    }

    func openDownloadedFile(_ download: BrowserDownload) {
        guard download.status == .finished, let destinationURL = download.destinationURL else {
            return
        }

        NSWorkspace.shared.open(destinationURL)
    }

    func showDownloadInFinder(_ download: BrowserDownload) {
        guard let destinationURL = download.destinationURL else {
            return
        }

        if FileManager.default.fileExists(atPath: destinationURL.path) {
            NSWorkspace.shared.activateFileViewerSelecting([destinationURL])
        } else {
            NSWorkspace.shared.open(destinationURL.deletingLastPathComponent())
        }
    }

    func copyDownloadFilePath(_ download: BrowserDownload) {
        guard let destinationURL = download.destinationURL else {
            return
        }

        copyToPasteboard(destinationURL.path)
    }

    func copyDownloadSourceURL(_ download: BrowserDownload) {
        guard let sourceURL = download.sourceURL else {
            return
        }

        copyToPasteboard(sourceURL.absoluteString)
    }

    func cancelDownload(id: BrowserDownload.ID) {
        guard let context = downloadContexts[id],
              downloads.first(where: { $0.id == id })?.status == .inProgress else { return }
        let attempt = context.attempt
        // Mark immediately, so repeated clicks or a pending start callback cannot
        // attach a new transfer after cancellation.
        markDownloadCanceled(id: id)
        pendingDownloadRequests.removeValue(forKey: id)?.cancel()
        guard let download = activeDownloads[id] else {
            updateDownload(id: id) { $0.retryAvailable = context.canRetry }
            persistDownload(id: id)
            return
        }
        download.cancel { [weak self] resumeData in
            guard let self, self.downloadContexts[id]?.attempt == attempt else { return }
            if let resumeData { context.resumeData = resumeData }
            self.updateDownload(id: id) { item in
                item.retryAvailable = context.canRetry
            }
            self.persistDownload(id: id)
            self.removeActiveDownload(download)
        }
    }

    func retryDownload(id: BrowserDownload.ID) {
        guard let index = downloads.firstIndex(where: { $0.id == id }),
              downloads[index].canRetry,
              let context = downloadContexts[id],
              activeDownloads[id] == nil else { return }
        guard context.canRetry else {
            updateDownload(id: id) { item in
                item.retryAvailable = false
                item.errorMessage = "Start the download again from the website; its original page is no longer available."
            }
            persistDownload(id: id)
            return
        }

        context.attempt = UUID()
        let resumeData = context.resumeData
        context.resumeData = nil
        updateDownload(id: id) { item in
            if resumeData == nil {
                item.destinationURL = nil
                item.receivedBytes = 0
                item.expectedBytes = nil
            }
            item.speedBytesPerSecond = nil
            item.startedAt = Date()
            item.finishedAt = nil
            item.status = .inProgress
            item.retryAvailable = false
            item.errorMessage = nil
        }
        persistDownload(id: id)
        startTransfer(id: id, context: context, resumeData: resumeData)
    }

    private func startTransfer(id: UUID, context: DownloadContext, resumeData: Data? = nil) {
        let webView = context.webViewForRetry()
        let attempt = context.attempt
        let attach: @MainActor (WKDownload) -> Void = { [weak self, webView] download in
            guard let self, self.downloadContexts[id]?.attempt == attempt,
                  self.downloads.first(where: { $0.id == id })?.status == .inProgress else {
                download.cancel { _ in }
                return
            }
            _ = webView
            self.pendingDownloadRequests.removeValue(forKey: id)
            self.attach(download, toExistingID: id, destinationDirectory: context.destinationDirectory)
        }
        if let resumeData {
            webView.resumeDownload(fromResumeData: resumeData, completionHandler: attach)
        } else if let request = context.request {
            if request.httpBody != nil || request.httpBodyStream != nil || context.sourceWebView == nil {
                // WKWebView.startDownload can drop HTTP bodies while crossing
                // into the network process. A navigation preserves them and
                // initializes the original cookie session when its tab is gone.
                let loader = DownloadRequestLoader(request: request, source: webView, didStart: attach) { [weak self] error in
                    guard let self, self.downloadContexts[id]?.attempt == attempt else { return }
                    self.pendingDownloadRequests.removeValue(forKey: id)
                    self.updateDownload(id: id) { item in
                        item.status = .failed
                        item.finishedAt = Date()
                        item.errorMessage = error.localizedDescription
                        item.retryAvailable = context.canRetry
                    }
                    self.persistDownload(id: id)
                }
                pendingDownloadRequests[id] = loader
                loader.start()
            } else {
                webView.startDownload(using: request, completionHandler: attach)
            }
        }
    }

    func openDownloadedFile(id: BrowserDownload.ID) {
        guard let download = downloads.first(where: { $0.id == id }) else {
            return
        }

        openDownloadedFile(download)
        dismissToast(forDownloadID: id)
    }

    func refreshHistoryEntries(limit: Int = 500) {
        guard historyRefreshTask == nil else {
            return
        }
        isHistoryDirty = false
        let generation = profileGeneration
        historyRefreshTask = Task { [weak self, persistence] in
            defer {
                if self?.profileGeneration == generation {
                    self?.historyRefreshTask = nil
                }
            }
            let snapshot = await AddonServiceBridge.loadHistorySnapshot(limit: limit, fallback: persistence)
            let decodedFavicons = await Task.detached(priority: .userInitiated) {
                Self.decodeFaviconCGImages(snapshot.faviconsByOrigin)
            }.value
            guard !Task.isCancelled, let self, self.profileGeneration == generation else { return }
            self.applyHistorySnapshot(snapshot, decodedFavicons: decodedFavicons)
        }
    }

    func showCustomNotice(
        tag: String? = nil,
        title: String,
        message: String = "",
        iconSystemName: String = "bell.fill",
        status: BrowserToastStatus = .info,
        duration: TimeInterval? = nil,
        source: String? = nil,
        sourceComponent: String = "",
        actions: [BrowserNoticeAction] = []
    ) {
        let id: UUID
        if let tag, let existing = toastIDsByTag[tag] {
            id = existing
        } else {
            id = UUID()
            if let tag {
                toastIDsByTag[tag] = id
            }
        }

        let toast = BrowserToast(
            id: id,
            kind: .custom,
            title: title,
            message: message,
            iconSystemName: iconSystemName,
            status: status,
            progressFraction: nil,
            downloadID: nil,
            actions: actions,
            source: source,
            sourceComponent: sourceComponent
        )
        showToast(toast)

        if let duration {
            if duration > 0 {
                scheduleToastDismissal(id: id, after: duration)
            }
        } else if actions.isEmpty {
            scheduleToastDismissal(id: id, after: 5)
        }
    }

    func respondNotice(id: BrowserToast.ID, actionID: String) {
        guard let toast = toasts.first(where: { $0.id == id }) else {
            return
        }
        if pendingDialogs[id] != nil {
            answerDialog(id: id, actionID: actionID)
            return
        }

        switch toast.kind {
        case .mediaPermission:
            resolveMediaPermissionToast(id: id, decision: actionID == "allow" ? .grant : .deny)
        case .dialog, .login:
            removeToast(id: id)
        case .custom:
            let matched = toast.actions.first { $0.id == actionID }
            let sourceComponent = toast.sourceComponent
            removeToast(id: id)
            if let matched {
                for pieceAction in matched.actions {
                    onNoticeAction?(pieceAction, sourceComponent)
                }
            }
        case .download:
            guard let downloadID = toast.downloadID else {
                removeToast(id: id)
                return
            }
            switch actionID {
            case "open":
                openDownloadedFile(id: downloadID)
            case "reveal":
                if let download = downloads.first(where: { $0.id == downloadID }) {
                    showDownloadInFinder(download)
                }
            case "cancel":
                cancelDownload(id: downloadID)
            case "retry":
                retryDownload(id: downloadID)
            default:
                removeToast(id: id)
            }
        }
    }

    func clearNotices() {
        let pendingMedia = Array(mediaPermissionRequests.values)
        mediaPermissionRequests.removeAll()
        for request in pendingMedia {
            setMediaPermissionDecision(false, for: request.deviceKinds, originKey: request.originKey)
            request.handler(.deny)
        }
        cancelAllDialogs()
        toastDismissalTasks.values.forEach { $0.cancel() }
        toastDismissalTasks.removeAll()
        toastIDsByDownloadID.removeAll()
        toastIDsByTag.removeAll()
        toasts.removeAll()
    }

    func setBezelStyle(_ style: BrowserBezelStyle) {
        let resolvedStyle = style.resolvedForCurrentOS
        guard bezelStyle != resolvedStyle else {
            return
        }

        bezelStyle = resolvedStyle
        Task { [persistence] in
            await AddonServiceBridge.saveSetting(key: "bezelStyle", value: resolvedStyle.rawValue, fallback: persistence)
        }
    }

    func setSearchEngine(_ engine: BrowserSearchEngine) {
        guard searchEngine != engine else {
            return
        }

        searchEngine = engine
        Task { [persistence] in
            await AddonServiceBridge.saveSetting(key: "searchEngine", value: engine.rawValue, fallback: persistence)
        }
    }

    // MARK: - Component Page Scripts & Evaluation

    /// Opens `url` in a new tab for `kernel.browser`, leaving the current tab active when `background` is set.
    func openKernelTab(url: URL, background: Bool) -> BrowserTab {
        let previousTabID = selectedTabID
        let tab = createTab(url: url, persist: true, parentTabID: previousTabID)
        if background, let previousTabID, tabs.contains(where: { $0.id == previousTabID }) {
            selectTab(id: previousTabID)
            loadKernelURL(url, in: tab)
        }
        return tab
    }

    /// Loads `url` in `tab` for `kernel.browser`. Only the active tab's WebView is on screen, so a
    /// background tab loads offscreen instead of waiting to be shown; an agent can then read it.
    func loadKernelURL(_ url: URL, in tab: BrowserTab) {
        guard tab.id != selectedTabID, BrowserNavigation.isAllowedNavigationURL(url) else {
            load(url, in: tab)
            return
        }
        pendingTabLoads.removeValue(forKey: tab.id)
        tab.load(url)
        persistSession()
    }

    /// Starts the load a restored background tab is waiting to make until it's shown. False if it has none.
    func startDeferredKernelLoad(for tab: BrowserTab) -> Bool {
        guard let url = pendingTabLoads.removeValue(forKey: tab.id) else { return false }
        tab.load(url)
        return true
    }

    func updateComponentPageScripts(_ scripts: [ComponentPageScript]) {
        guard scripts != componentPageScripts else { return }
        componentPageScripts = scripts
        applyPageScriptsToOpenTabs()
    }

    func evaluatePageJavaScript(_ code: String, tabID: BrowserTab.ID? = nil) {
        let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let targetTab = tabID.flatMap { id in tabs.first { $0.id == id } } ?? activeTab
        guard let targetTab, BrowserInternalPage.page(for: targetTab.url) == nil else {
            return
        }
        targetTab.evaluatePageJavaScript(trimmed)
    }

    // MARK: - Browser Database (SDK)

    func refreshDatabaseState() {
        databaseRefreshTask?.cancel()
        let generation = profileGeneration
        databaseRefreshTask = Task { @MainActor [weak self, persistence] in
            let overview = await persistence.loadDatabaseOverview()
            guard !Task.isCancelled, let self, self.profileGeneration == generation else { return }
            self.applyDatabaseOverview(overview)
        }
    }

    func runDatabaseQuery(id: String, sql: String, params: [AnyJSON] = [], limit: Int = 500) {
        let key = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return }
        let generation = profileGeneration
        Task { @MainActor [weak self, persistence] in
            let result = await persistence.queryDatabase(sql: sql, params: params, limit: limit)
            guard let self, self.profileGeneration == generation else { return }
            self.databaseQueries[key] = result
            self.databaseLastError = result.error
            self.databaseRevision &+= 1
        }
    }

    func executeDatabaseSQL(_ sql: String, params: [AnyJSON] = [], refreshQueryID: String? = nil) {
        let generation = profileGeneration
        Task { @MainActor [weak self, persistence] in
            let outcome = await persistence.executeDatabase(sql: sql, params: params)
            let overview = await persistence.loadDatabaseOverview()
            guard let self, self.profileGeneration == generation else { return }
            self.databaseLastChanges = outcome.changes
            self.databaseLastError = outcome.error
            self.applyDatabaseOverview(overview)

            if outcome.error == nil {
                self.applySettings(overview.settings)
                let storedBookmarks = await persistence.loadBookmarks()
                guard self.profileGeneration == generation else { return }
                self.syncBookmarksFromDatabase(storedBookmarks)
            }

            if let queryID = refreshQueryID?.trimmingCharacters(in: .whitespacesAndNewlines),
               !queryID.isEmpty,
               let existing = self.databaseQueries[queryID] {
                let refreshed = await persistence.queryDatabase(sql: existing.sql)
                guard self.profileGeneration == generation else { return }
                self.databaseQueries[queryID] = refreshed
                self.databaseRevision &+= 1
            }
        }
    }

    func clearDatabaseQuery(id: String) {
        let key = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard databaseQueries.removeValue(forKey: key) != nil else { return }
        databaseRevision &+= 1
    }

    func setDatabaseKV(namespace: String, key: String, value: AnyJSON) {
        let ns = namespace.trimmingCharacters(in: .whitespacesAndNewlines)
        let k = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !ns.isEmpty, !k.isEmpty else { return }
        databaseKV[ns, default: [:]][k] = value
        databaseRevision &+= 1
        Task { [persistence] in
            _ = await persistence.setAddonKV(namespace: ns, key: k, value: value)
        }
    }

    func removeDatabaseKV(namespace: String, key: String) {
        let ns = namespace.trimmingCharacters(in: .whitespacesAndNewlines)
        let k = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !ns.isEmpty, !k.isEmpty else { return }
        databaseKV[ns]?.removeValue(forKey: k)
        if databaseKV[ns]?.isEmpty == true {
            databaseKV.removeValue(forKey: ns)
        }
        databaseRevision &+= 1
        Task { [persistence] in
            _ = await persistence.deleteAddonKV(namespace: ns, key: k)
        }
    }

    func clearDatabaseKV(namespace: String) {
        let ns = namespace.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !ns.isEmpty else { return }
        databaseKV.removeValue(forKey: ns)
        databaseRevision &+= 1
        Task { [persistence] in
            _ = await persistence.clearAddonKV(namespace: ns)
        }
    }

    func setDatabaseSetting(key: String, value: String) {
        let k = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !k.isEmpty else { return }
        databaseSettings[k] = value
        databaseRevision &+= 1
        applySettings(databaseSettings)
        Task { [persistence] in
            await AddonServiceBridge.saveSetting(key: k, value: value, fallback: persistence)
        }
    }

    func openDatabaseFolder() {
        guard !databasePath.isEmpty else { return }
        let fileURL = URL(fileURLWithPath: databasePath)
        if FileManager.default.fileExists(atPath: fileURL.path) {
            NSWorkspace.shared.activateFileViewerSelecting([fileURL])
        } else {
            NSWorkspace.shared.open(fileURL.deletingLastPathComponent())
        }
    }

    // MARK: - Password Manager (passwords sealed in the profile database)

    func refreshLoginCredentials() {
        passwordRefreshTask?.cancel()
        let generation = profileGeneration
        passwordRefreshTask = Task { @MainActor [weak self, persistence] in
            let loaded = await AddonServiceBridge.loadLoginCredentials(fallback: persistence)
            guard !Task.isCancelled, let self, self.profileGeneration == generation else { return }
            self.loginCredentials = loaded
            self.passwordsRevision &+= 1
        }
    }

    func saveLoginCredential(
        origin rawOrigin: String,
        username rawUsername: String,
        password: String,
        usernameFieldName: String? = nil,
        passwordFieldName: String? = nil,
        replacing replacedID: UUID? = nil
    ) {
        guard let parsed = StoredLoginCredential.parseOrigin(from: rawOrigin) else {
            passwordLastError = "Enter a valid HTTP or HTTPS site address."
            passwordsRevision &+= 1
            return
        }
        guard !password.isEmpty else {
            passwordLastError = "Password cannot be empty."
            passwordsRevision &+= 1
            return
        }

        let username = rawUsername.trimmingCharacters(in: .whitespacesAndNewlines)
        let now = Date()
        let replaced = replacedID.flatMap { id in loginCredentials.first { $0.id == id } }
        let existing = loginCredentials.first {
            $0.normalizedOrigin == parsed.origin && $0.username == username
        } ?? replaced
        let id = existing?.id ?? UUID()
        let record = StoredLoginCredential(
            id: id,
            origin: parsed.origin,
            scheme: parsed.scheme,
            host: parsed.host,
            port: parsed.port,
            username: username,
            usernameFieldName: usernameFieldName?.nonEmpty ?? existing?.usernameFieldName,
            passwordFieldName: passwordFieldName?.nonEmpty ?? existing?.passwordFieldName,
            createdAt: existing?.createdAt ?? now,
            updatedAt: now,
            lastUsedAt: existing?.lastUsedAt
        )

        passwordLastError = nil
        var updated = loginCredentials.filter { $0.id != id && $0.id != replacedID }
        updated.insert(record, at: 0)
        loginCredentials = updated
        passwordsRevision &+= 1

        // An edit that changes the site or username is a new row; the old one goes.
        let staleIDs = Set([existing, replaced].compactMap { $0 }.filter {
            $0.id != id || $0.normalizedOrigin != record.normalizedOrigin || $0.username != record.username
        }.map(\.id))
        let generation = profileGeneration
        let profileID = activeProfileID
        Task { @MainActor [weak self, persistence] in
            let failure = await AddonServiceBridge.saveLoginCredential(
                record, password: password, replacing: staleIDs, profileID: profileID, fallback: persistence
            )
            guard let self, self.profileGeneration == generation else { return }
            if let failure {
                self.passwordLastError = "Couldn't save the password: \(failure)"
                self.passwordsRevision &+= 1
            }
            let refreshed = await AddonServiceBridge.loadLoginCredentials(fallback: persistence)
            guard self.profileGeneration == generation else { return }
            self.loginCredentials = refreshed
            self.passwordsRevision &+= 1
        }
    }

    /// The saved password for a login, read from the database.
    func loginPassword(id: UUID) async -> String? {
        let generation = profileGeneration
        let password = await AddonServiceBridge.loginPassword(id: id, profileID: activeProfileID, fallback: persistence)
        guard profileGeneration == generation else { return nil }
        if password == nil {
            passwordLastError = "This login's password couldn't be read."
            passwordsRevision &+= 1
        }
        return password
    }

    func markLoginCredentialUsed(id: UUID) {
        if let index = loginCredentials.firstIndex(where: { $0.id == id }) {
            loginCredentials[index].lastUsedAt = Date()
            passwordsRevision &+= 1
        }
        Task { [persistence] in
            await AddonServiceBridge.markLoginCredentialUsed(id: id, fallback: persistence)
        }
    }

    func fillLoginCredential(id: UUID) {
        guard let credential = loginCredentials.first(where: { $0.id == id }) else {
            return
        }
        guard let tab = activeTab,
              BrowserInternalPage.page(for: tab.url) == nil,
              let currentOrigin = StoredLoginCredential.normalizedOrigin(for: tab.url),
              currentOrigin == credential.normalizedOrigin else {
            passwordLastError = "Refused to fill: current page origin does not match \(credential.normalizedOrigin)."
            passwordsRevision &+= 1
            return
        }
        Task { @MainActor [weak self, weak tab] in
            guard let self, let password = await self.loginPassword(id: id), let tab,
                  StoredLoginCredential.normalizedOrigin(for: tab.url) == credential.normalizedOrigin else { return }
            self.passwordLastError = nil
            tab.evaluatePageJavaScript(Self.makeCredentialFillScript(
                username: credential.username,
                password: password,
                usernameFieldName: credential.usernameFieldName,
                passwordFieldName: credential.passwordFieldName
            ))
            self.markLoginCredentialUsed(id: id)
        }
    }

    func authenticatedPassword(id: UUID, reason: String) async -> String? {
        let generation = profileGeneration
        guard await Self.authenticateOwner(reason: reason), generation == profileGeneration else { return nil }
        return await loginPassword(id: id)
    }

    func copyLoginCredentialPassword(id: UUID) {
        Task { @MainActor [weak self] in
            guard let self, let password = await self.authenticatedPassword(id: id, reason: "copy your saved password") else { return }
            self.passwordLastError = nil
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            pasteboard.setString(password, forType: .string)
            pasteboard.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
            pasteboard.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.TransientType"))
        }
    }

    func copyLoginCredentialUsername(id: UUID) {
        guard let credential = loginCredentials.first(where: { $0.id == id }) else { return }
        copyToPasteboard(credential.username)
    }

    func deleteLoginCredential(id: UUID) {
        guard loginCredentials.contains(where: { $0.id == id }) else { return }
        loginCredentials.removeAll { $0.id == id }
        passwordLastError = nil
        passwordsRevision &+= 1

        let generation = profileGeneration
        Task { @MainActor [weak self, persistence] in
            _ = await AddonServiceBridge.deleteLoginCredential(id: id, fallback: persistence)
            guard let self, self.profileGeneration == generation else { return }
            let refreshed = await AddonServiceBridge.loadLoginCredentials(fallback: persistence)
            guard self.profileGeneration == generation else { return }
            self.loginCredentials = refreshed
            self.passwordsRevision &+= 1
        }
    }

    private static func makeCredentialFillScript(
        username: String,
        password: String,
        usernameFieldName: String?,
        passwordFieldName: String?
    ) -> String {
        func jsonString(_ value: String?) -> String {
            guard let value,
                  let data = try? JSONEncoder().encode(value),
                  let text = String(data: data, encoding: .utf8) else {
                return "null"
            }
            return text
        }
        return """
        (() => {
          const username = \(jsonString(username));
          const password = \(jsonString(password));
          const userHint = \(jsonString(usernameFieldName));
          const passHint = \(jsonString(passwordFieldName));
          const isVisible = el => {
            if (!el || el.disabled || el.readOnly) return false;
            const style = getComputedStyle(el);
            return style.display !== 'none' && style.visibility !== 'hidden';
          };
          const setVal = (el, val) => {
            if (!el || val == null) return;
            const proto = Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value');
            if (proto && proto.set) proto.set.call(el, val);
            else el.value = val;
            el.dispatchEvent(new Event('input', { bubbles: true }));
            el.dispatchEvent(new Event('change', { bubbles: true }));
          };
          const passes = Array.from(document.querySelectorAll('input[type="password"]')).filter(isVisible);
          const pw = (passHint && passes.find(i => i.name === passHint || i.id === passHint)) || passes[0];
          const scope = (pw && pw.form) || document;
          const users = Array.from(scope.querySelectorAll('input')).filter(i => {
            if (!isVisible(i)) return false;
            const t = (i.type || 'text').toLowerCase();
            return t === 'text' || t === 'email' || t === 'tel';
          });
          const user = (userHint && users.find(i => i.name === userHint || i.id === userHint))
            || users.find(i => /user|email|login|account|id/i.test((i.name || '') + ' ' + (i.id || '') + ' ' + (i.autocomplete || '')))
            || users[0];
          if (user && username) setVal(user, username);
          if (pw && password) setVal(pw, password);
        })();
        """
    }

    private func applyDatabaseOverview(_ overview: StoredDatabaseOverview) {
        databasePath = overview.path
        databaseTables = overview.tables
        databaseKV = overview.kv
        databaseSettings = overview.settings
        databaseRevision &+= 1
    }

    private func syncBookmarksFromDatabase(_ storedBookmarks: [StoredBrowserBookmark]) {
        let existingFavicons = Dictionary(uniqueKeysWithValues: bookmarks.compactMap { bm in
            bm.favicon.map { (bm.id, $0) }
        })
        let existingTabIDs = Dictionary(uniqueKeysWithValues: bookmarks.compactMap { bm in
            bm.tabID.map { (bm.id, $0) }
        })
        bookmarks = storedBookmarks.map { stored in
            BrowserBookmark(
                id: stored.id,
                title: stored.title,
                url: stored.url,
                favicon: existingFavicons[stored.id],
                tabID: existingTabIDs[stored.id]
            )
        }
        bookmarks.forEach(loadBookmarkFaviconIfNeeded)
    }

    func toggleActivePageMediaPermission(_ kind: BrowserMediaDeviceKind) {
        guard let originKey = activeOriginKey else {
            return
        }

        if mediaPermissionDecisionsByOrigin[originKey]?[kind] == true {
            setMediaPermissionDecision(false, for: [kind], originKey: originKey)
            return
        }
        guard let window = activeTab?.webView.window, window.attachedSheet == nil else { return }
        let title = "Allow \(originKey) to use your \(kind.rawValue)?"
        ask(kind: .mediaPermission, title: title, message: "You can turn it off again from the same place.",
            icon: kind == .camera ? "video" : "mic", source: originKey,
            actions: [BrowserNoticeAction(id: "deny", label: "Cancel"), BrowserNoticeAction(id: "allow", label: "Allow", primary: true)],
            tabID: activeTab?.id,
            fallback: {
                let alert = NSAlert()
                alert.messageText = title
                alert.addButton(withTitle: "Cancel")
                alert.addButton(withTitle: "Allow")
                runAlert(alert, attachedTo: window) { [weak self] response in
                    guard response == .alertSecondButtonReturn, self?.activeOriginKey == originKey else { return }
                    self?.setMediaPermissionDecision(true, for: [kind], originKey: originKey)
                }
            },
            answer: { [weak self] action, _ in
                guard action == "allow", self?.activeOriginKey == originKey else { return }
                self?.setMediaPermissionDecision(true, for: [kind], originKey: originKey)
            })
    }

    // MARK: Questions as notification cards

    /// Asks with a card in the notification list, or with `fallback` when the layout has no notification list.
    /// `answer` gets the id of the button picked, or nil when the card is dismissed or its tab closes, and
    /// what was typed into each of `fields`.
    @discardableResult
    func ask(
        kind: BrowserToastKind = .dialog,
        title: String,
        message: String,
        icon: String,
        source: String? = nil,
        fields: [BrowserNoticeField] = [],
        actions: [BrowserNoticeAction],
        tabID: BrowserTab.ID?,
        fallback: () -> Void,
        answer: @escaping (String?, [String: String]) -> Void
    ) -> BrowserToast.ID? {
        guard hasNoticesAddon else {
            fallback()
            return nil
        }
        let id = UUID()
        pendingDialogs[id] = PendingDialog(tabID: tabID, answer: answer)
        showToast(BrowserToast(
            id: id, kind: kind, title: title, message: message, iconSystemName: icon, status: .pending,
            actions: actions, source: source, fields: fields
        ))
        return id
    }

    /// Keeps what's typed into a card's field, so its buttons can send it.
    func setNoticeField(id: BrowserToast.ID, field: String, value: String) {
        guard let index = toasts.firstIndex(where: { $0.id == id }),
              let fieldIndex = toasts[index].fields.firstIndex(where: { $0.id == field }),
              toasts[index].fields[fieldIndex].value != value else { return }
        toasts[index].fields[fieldIndex].value = value
    }

    private func answerDialog(id: BrowserToast.ID, actionID: String?) {
        let values = Dictionary((toasts.first { $0.id == id }?.fields ?? []).map { ($0.id, $0.value) }) { first, _ in first }
        let pending = pendingDialogs.removeValue(forKey: id)
        removeToast(id: id)
        pending?.answer(actionID, values)
    }

    private func cancelDialogs(forTab tabID: BrowserTab.ID) {
        for (id, pending) in pendingDialogs where pending.tabID == tabID {
            answerDialog(id: id, actionID: nil)
        }
    }

    private func cancelAllDialogs() {
        for id in Array(pendingDialogs.keys) { answerDialog(id: id, actionID: nil) }
    }

    /// Asks for a site's username and password with a sign-in card. False when there's no notification
    /// list to show it, so WebKit handles the request itself.
    private func askForLogin(_ challenge: URLAuthenticationChallenge, in tab: BrowserTab,
                             answer: @escaping @MainActor (URLCredential?) -> Void) -> Bool {
        guard hasNoticesAddon else { return false }
        let space = challenge.protectionSpace
        let host = space.port == 0 || space.port == 443 || space.port == 80 ? space.host : "\(space.host):\(space.port)"
        let failed = challenge.previousFailureCount > 0
        let realm = space.realm.flatMap { $0.isEmpty ? nil : "“\($0)”" }
        ask(kind: .login, title: failed ? "Wrong username or password" : "Sign in to \(host)",
            message: failed ? "Try again to sign in to \(host)." : realm.map { "The site says: \($0)" } ?? "This site needs a username and password.",
            icon: "person.badge.key", source: host,
            fields: [
                BrowserNoticeField(id: "username", placeholder: "Username", value: challenge.proposedCredential?.user ?? ""),
                BrowserNoticeField(id: "password", placeholder: "Password", secure: true),
            ],
            actions: [BrowserNoticeAction(id: "cancel", label: "Cancel"), BrowserNoticeAction(id: "signIn", label: "Sign In", primary: true)],
            tabID: tab.id,
            fallback: {},
            answer: { action, values in
                guard action == "signIn" else { answer(nil); return }
                answer(URLCredential(user: values["username"] ?? "", password: values["password"] ?? "", persistence: .forSession))
            })
        return true
    }

    func dismissToast(id: BrowserToast.ID) {
        if pendingDialogs[id] != nil {
            answerDialog(id: id, actionID: nil)
            return
        }
        if mediaPermissionRequests[id] != nil {
            resolveMediaPermissionToast(id: id, decision: .deny)
            return
        }

        removeToast(id: id)
    }

    func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        configuration.userContentController.removeScriptMessageHandler(forName: "browserConsole")
        configuration.userContentController.removeScriptMessageHandler(forName: "ariaPageEvent", contentWorld: .defaultClient)
        configuration.userContentController.removeScriptMessageHandler(forName: "browserMedia")
        configuration.userContentController.add(
            BrowserPageEventScriptMessageHandler(browser: self),
            contentWorld: .defaultClient,
            name: "ariaPageEvent"
        )
        configuration.userContentController.add(
            BrowserMediaScriptMessageHandler(browser: self),
            name: "browserMedia"
        )

        let newWebView = BrowserWebView(frame: .zero, configuration: configuration)

        let newTab = makeTab(webView: newWebView)
        let sourceTabID = tab(for: webView)?.id
        if let sourceTabID {
            historyCursorSourceByTabID[newTab.id] = sourceTabID
            parentTabIDByTabID[newTab.id] = sourceTabID
        } else {
            historyCursorByTabID[newTab.id] = BrowserHistoryCursor(journeyID: UUID())
        }
        insertTab(newTab, after: sourceTabID)
        selectedTabID = newTab.id
        requestMount(for: newTab.id)
        persistSession()

        return newWebView
    }

    func webViewDidClose(_ webView: WKWebView) {
        guard let tab = tab(for: webView) else {
            return
        }

        closeTab(id: tab.id)
    }

    func webView(
        _ webView: WKWebView,
        runJavaScriptAlertPanelWithMessage message: String,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping @MainActor @Sendable () -> Void
    ) {
        let title = dialogTitle(for: frame)
        ask(title: "\(title) says", message: message, icon: "exclamationmark.bubble", source: title,
            actions: [BrowserNoticeAction(id: "ok", label: "OK", primary: true)], tabID: tab(for: webView)?.id,
            fallback: {
                let alert = NSAlert()
                alert.messageText = title
                alert.informativeText = message
                alert.addButton(withTitle: "OK")
                runAlert(alert, attachedTo: webView.window) { _ in completionHandler() }
            },
            answer: { _, _ in completionHandler() })
    }

    func webView(
        _ webView: WKWebView,
        runJavaScriptConfirmPanelWithMessage message: String,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping @MainActor @Sendable (Bool) -> Void
    ) {
        let title = dialogTitle(for: frame)
        ask(title: "\(title) asks", message: message, icon: "questionmark.bubble", source: title,
            actions: [BrowserNoticeAction(id: "cancel", label: "Cancel"), BrowserNoticeAction(id: "ok", label: "OK", primary: true)],
            tabID: tab(for: webView)?.id,
            fallback: {
                let alert = NSAlert()
                alert.messageText = title
                alert.informativeText = message
                alert.addButton(withTitle: "OK")
                alert.addButton(withTitle: "Cancel")
                runAlert(alert, attachedTo: webView.window) { response in
                    completionHandler(response == .alertFirstButtonReturn)
                }
            },
            answer: { action, _ in completionHandler(action == "ok") })
    }

    func webView(
        _ webView: WKWebView,
        runJavaScriptTextInputPanelWithPrompt prompt: String,
        defaultText: String?,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping @MainActor @Sendable (String?) -> Void
    ) {
        let title = dialogTitle(for: frame)
        ask(title: "\(title) asks", message: prompt, icon: "text.bubble", source: title,
            fields: [BrowserNoticeField(id: "text", placeholder: "", value: defaultText ?? "")],
            actions: [BrowserNoticeAction(id: "cancel", label: "Cancel"), BrowserNoticeAction(id: "ok", label: "OK", primary: true)],
            tabID: tab(for: webView)?.id,
            fallback: {
                let textField = NSTextField(frame: NSRect(x: 0, y: 0, width: 320, height: 24))
                textField.stringValue = defaultText ?? ""
                let alert = NSAlert()
                alert.messageText = title
                alert.informativeText = prompt
                alert.accessoryView = textField
                alert.addButton(withTitle: "OK")
                alert.addButton(withTitle: "Cancel")
                runAlert(alert, attachedTo: webView.window) { response in
                    completionHandler(response == .alertFirstButtonReturn ? textField.stringValue : nil)
                }
            },
            answer: { action, values in completionHandler(action == "ok" ? values["text"] ?? "" : nil) })
    }

    func webView(
        _ webView: WKWebView,
        runOpenPanelWith parameters: WKOpenPanelParameters,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping @MainActor @Sendable ([URL]?) -> Void
    ) {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = parameters.allowsMultipleSelection
        panel.canChooseDirectories = parameters.allowsDirectories
        panel.canChooseFiles = true

        if let window = webView.window {
            panel.beginSheetModal(for: window) { response in
                completionHandler(response == .OK ? panel.urls : nil)
            }
        } else {
            completionHandler(panel.runModal() == .OK ? panel.urls : nil)
        }
    }

    func webView(
        _ webView: WKWebView,
        requestMediaCapturePermissionFor origin: WKSecurityOrigin,
        initiatedByFrame frame: WKFrameInfo,
        type: WKMediaCaptureType,
        decisionHandler: @escaping @MainActor @Sendable (WKPermissionDecision) -> Void
    ) {
        let originKey = originKey(for: origin)
        let requestedDeviceKinds = mediaDeviceKinds(for: type)
        let existingDecisions = mediaPermissionDecisionsByOrigin[originKey] ?? [:]

        if requestedDeviceKinds.allSatisfy({ existingDecisions[$0] == true }) {
            decisionHandler(.grant)
            return
        }

        if requestedDeviceKinds.contains(where: { existingDecisions[$0] == false }) {
            decisionHandler(.deny)
            return
        }

        guard hasNoticesAddon else {
            decisionHandler(.prompt)
            return
        }

        let id = UUID()
        mediaPermissionRequests[id] = BrowserMediaPermissionRequest(
            originKey: originKey,
            deviceKinds: requestedDeviceKinds,
            handler: decisionHandler
        )
        showToast(BrowserToast(
            id: id,
            kind: .mediaPermission,
            title: "\(originDescription(origin)) Wants to Use \(mediaCaptureDescription(type))",
            message: "Allow access to \(mediaCaptureDescription(type).lowercased()) for this request?",
            iconSystemName: mediaCaptureIconSystemName(type),
            status: .pending,
            progressFraction: nil,
            downloadID: nil,
            actions: [
                BrowserNoticeAction(id: "deny", label: "Deny", destructive: true),
                BrowserNoticeAction(id: "allow", label: "Allow", primary: true),
            ]
        ))
    }

    private func loadPersistedState() {
        let loadingProfileID = activeProfileID
        let generation = profileGeneration
        let sessionID = windowSessionID
        let liveDownloadIDs = BrowserWindowCoordinator.shared.liveDownloadIDs(for: loadingProfileID)
        let liveSessionIDs = BrowserWindowCoordinator.shared.liveSessionIDs
        startupLoadTask?.cancel()
        startupLoadTask = Task { [weak self, persistence] in
            // Ensure unified Addons/ folder and service add-ons have initialized before startup reads.
            _ = LayoutStore.shared
            await AddonRuntime.shared.waitUntilReady()
            var startupData = await persistence.loadStartupData(
                sessionID: sessionID,
                liveDownloadIDs: liveDownloadIDs,
                liveSessionIDs: liveSessionIDs
            )
            if let addonSettings = await AddonServiceBridge.loadSettings() {
                startupData.settings = addonSettings
            }
            if let addonPerms = await AddonServiceBridge.loadMediaPermissions() {
                startupData.mediaPermissionDecisions = addonPerms
            }
            if let addonDownloads = await AddonServiceBridge.loadDownloads(
                limit: 50, liveDownloadIDs: liveDownloadIDs, recoverInterrupted: true
            ) {
                startupData.downloads = addonDownloads
            }
            if AddonRuntime.shared.hasProvider(for: "bookmarks") {
                startupData.bookmarks = await AddonServiceBridge.loadBookmarks(fallback: persistence)
            }
            if AddonRuntime.shared.hasProvider(for: "passwords") {
                startupData.loginCredentials = await AddonServiceBridge.loadLoginCredentials(fallback: persistence)
                startupData.neverSaveOrigins = await AddonServiceBridge.loadNeverSaveOrigins(fallback: persistence)
            }
            if AddonRuntime.shared.hasProvider(for: "passkeys") {
                startupData.passkeys = await AddonServiceBridge.loadPasskeys(fallback: persistence)
            }
            if let addonSession = await AddonServiceBridge.loadSession(sessionID: sessionID) {
                startupData.session = addonSession
            }
            // Pruning after a profile switch would delete the new profile's sessions.
            guard !Task.isCancelled,
                  let current = self,
                  current.profileGeneration == generation,
                  current.activeProfileID == loadingProfileID else { return }
            await AddonServiceBridge.pruneSessions(keeping: liveSessionIDs.union([BrowserDatabase.defaultSessionID, sessionID]))
            guard !Task.isCancelled,
                  let self,
                  self.profileGeneration == generation,
                  self.activeProfileID == loadingProfileID else { return }
            self.applyStartupData(startupData)
        }
    }

    private func applyStartupData(_ startupData: BrowserStartupData) {
        isApplyingStoredState = true

        applySettings(startupData.settings)
        if let databaseOverview = startupData.databaseOverview {
            applyDatabaseOverview(databaseOverview)
        } else {
            databaseSettings = startupData.settings
            databaseRevision &+= 1
        }
        applyMediaPermissionDecisions(startupData.mediaPermissionDecisions)
        downloads = startupData.downloads
        loginCredentials = startupData.loginCredentials
        passwordsRevision &+= 1
        passkeys = startupData.passkeys
        neverSaveOrigins = startupData.neverSaveOrigins
        applyStoredBrowserState(bookmarks: startupData.bookmarks, session: startupData.session)

        isApplyingStoredState = false
        hasLoadedStartupData = true
    }

    private func applyStoredBrowserState(bookmarks storedBookmarks: [StoredBrowserBookmark], session: StoredBrowserSession?) {
        isApplyingStoredState = true
        resetStoredBrowserState()
        bookmarks = storedBookmarks.map { storedBookmark in
            BrowserBookmark(
                id: storedBookmark.id,
                title: storedBookmark.title,
                url: storedBookmark.url,
                favicon: nil,
                tabID: nil
            )
        }
        bookmarks.forEach(loadBookmarkFaviconIfNeeded)
        restoreSession(session)
        isApplyingStoredState = false
    }

    private func applySettings(_ settings: [String: String]) {
        if let rawBezelStyle = settings["bezelStyle"],
           let storedBezelStyle = BrowserBezelStyle(rawValue: rawBezelStyle) {
            bezelStyle = storedBezelStyle.resolvedForCurrentOS
        }

        if let rawSearchEngine = settings["searchEngine"],
           let storedSearchEngine = BrowserSearchEngine(rawValue: rawSearchEngine) {
            searchEngine = storedSearchEngine
        }

        let storedPageContent = PageContentSettings.decode(settings[PageContentSettings.settingKey])
        if storedPageContent != pageContentSettings {
            pageContentSettings = storedPageContent
            applyPageScriptsToOpenTabs()
        }
    }

    private func applyMediaPermissionDecisions(_ storedDecisions: [StoredMediaPermissionDecision]) {
        var decisionsByOrigin: [String: [BrowserMediaDeviceKind: Bool]] = [:]

        for storedDecision in storedDecisions {
            guard let deviceKind = BrowserMediaDeviceKind(rawValue: storedDecision.deviceKind) else {
                continue
            }

            var decisions = decisionsByOrigin[storedDecision.origin] ?? [:]
            decisions[deviceKind] = storedDecision.isAllowed
            decisionsByOrigin[storedDecision.origin] = decisions
        }

        mediaPermissionDecisionsByOrigin = decisionsByOrigin
    }

    nonisolated private static func decodeFaviconCGImages(_ faviconsByOrigin: [String: Data]) -> [String: CGImage] {
        var decoded: [String: CGImage] = [:]
        decoded.reserveCapacity(faviconsByOrigin.count)
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 64
        ]
        for (origin, data) in faviconsByOrigin {
            guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { continue }
            if let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
                ?? CGImageSourceCreateImageAtIndex(source, 0, nil) {
                decoded[origin] = image
            }
        }
        return decoded
    }

    nonisolated private static func encodeCompressedFaviconPNG(_ cgImage: CGImage) -> Data? {
        let maxDimension = 64
        let width = cgImage.width
        let height = cgImage.height
        let targetImage: CGImage
        if width > maxDimension || height > maxDimension {
            let scale = min(Double(maxDimension) / Double(width), Double(maxDimension) / Double(height))
            let newW = max(1, Int((Double(width) * scale).rounded()))
            let newH = max(1, Int((Double(height) * scale).rounded()))
            if let context = CGContext(
                data: nil,
                width: newW,
                height: newH,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) {
                context.interpolationQuality = .high
                context.draw(cgImage, in: CGRect(x: 0, y: 0, width: newW, height: newH))
                targetImage = context.makeImage() ?? cgImage
            } else {
                targetImage = cgImage
            }
        } else {
            targetImage = cgImage
        }

        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            data,
            UTType.png.identifier as CFString,
            1,
            nil
        ) else {
            return nil
        }
        CGImageDestinationAddImage(destination, targetImage, nil)
        guard CGImageDestinationFinalize(destination) else {
            return nil
        }
        return data as Data
    }

    private func applyHistorySnapshot(_ snapshot: StoredHistorySnapshot, decodedFavicons: [String: CGImage]) {
        var imagesByOrigin: [String: NSImage] = [:]
        imagesByOrigin.reserveCapacity(decodedFavicons.count)
        for (origin, cgImage) in decodedFavicons {
            imagesByOrigin[origin] = NSImage(cgImage: cgImage, size: NSSize(width: 16, height: 16))
        }

        var visitFaviconsByID: [Int64: NSImage] = [:]
        visitFaviconsByID.reserveCapacity(snapshot.visits.count)
        let builtVisits: [BrowserHistoryVisit] = snapshot.visits.compactMap { storedVisit in
            guard BrowserNavigation.isAllowedNavigationURL(storedVisit.url) else {
                return nil
            }
            let origin = BrowserNavigation.originKey(for: storedVisit.url)
            let favicon = origin.flatMap { imagesByOrigin[$0] }
            if let favicon {
                visitFaviconsByID[storedVisit.id] = favicon
            }
            return BrowserHistoryVisit(
                id: storedVisit.id,
                title: storedVisit.title,
                url: storedVisit.url,
                visitedAt: storedVisit.visitedAt,
                favicon: favicon
            )
        }

        let validNodes = snapshot.treeNodes.filter { BrowserNavigation.isAllowedNavigationURL($0.url) }
        let storedNodeByID = Dictionary(uniqueKeysWithValues: validNodes.map { ($0.id, $0) })
        var nodeFaviconsByID: [Int64: NSImage] = [:]
        nodeFaviconsByID.reserveCapacity(validNodes.count)
        let nodeByID = Dictionary(uniqueKeysWithValues: validNodes.map { storedNode in
            let origin = BrowserNavigation.originKey(for: storedNode.url)
            let favicon = origin.flatMap { imagesByOrigin[$0] }
            if let favicon {
                nodeFaviconsByID[storedNode.id] = favicon
            }
            return (
                storedNode.id,
                BrowserHistoryTreeNode(
                    id: storedNode.id,
                    title: storedNode.title,
                    url: storedNode.url,
                    visitedAt: storedNode.visitedAt,
                    favicon: favicon
                )
            )
        })

        var childrenByParentID: [Int64: [Int64]] = [:]
        var rootIDsByJourneyID: [UUID: [Int64]] = [:]
        var nodesByJourneyID: [UUID: [StoredHistoryTreeNode]] = [:]

        for storedNode in validNodes {
            nodesByJourneyID[storedNode.journeyID, default: []].append(storedNode)
            if let parentID = storedNode.parentID,
               nodeByID[parentID] != nil,
               storedNodeByID[parentID]?.journeyID == storedNode.journeyID {
                childrenByParentID[parentID, default: []].append(storedNode.id)
            } else {
                rootIDsByJourneyID[storedNode.journeyID, default: []].append(storedNode.id)
            }
        }

        func buildNode(id: Int64) -> BrowserHistoryTreeNode? {
            guard var node = nodeByID[id] else {
                return nil
            }

            let childIDs = (childrenByParentID[id] ?? []).sorted {
                (nodeByID[$0]?.visitedAt ?? .distantPast) < (nodeByID[$1]?.visitedAt ?? .distantPast)
            }
            node.children = childIDs.compactMap(buildNode)
            return node
        }

        let builtJourneys = nodesByJourneyID.compactMap { journeyID, storedJourneyNodes -> BrowserHistoryJourney? in
            guard let firstVisitedAt = storedJourneyNodes.map(\.visitedAt).min(),
                  let lastVisitedAt = storedJourneyNodes.map(\.visitedAt).max() else {
                return nil
            }

            let rootIDs = (rootIDsByJourneyID[journeyID] ?? []).sorted {
                (nodeByID[$0]?.visitedAt ?? .distantPast) < (nodeByID[$1]?.visitedAt ?? .distantPast)
            }
            let roots = rootIDs.compactMap(buildNode)
            let title = roots.first?.displayTitle ?? storedJourneyNodes.min { $0.visitedAt < $1.visitedAt }?.title ?? "New Tab"

            return BrowserHistoryJourney(
                id: journeyID,
                title: title,
                startedAt: firstVisitedAt,
                lastVisitedAt: lastVisitedAt,
                roots: roots
            )
        }
        .sorted { $0.lastVisitedAt > $1.lastVisitedAt }

        historyVisitFaviconsByID = visitFaviconsByID
        historyNodeFaviconsByID = nodeFaviconsByID
        historyVisits = builtVisits
        historyJourneys = builtJourneys
        historyRevision &+= 1
    }

    private func restoreSession(_ session: StoredBrowserSession?) {
        guard let session, !session.tabs.isEmpty || session.selectedTabID != nil else {
            tabs = []
            selectedTabID = nil
            _ = createTab(url: nil, persist: false)
            return
        }

        let selectedBookmarkID = session.selectedTabID.flatMap { selectedID in
            bookmarks.contains { $0.id == selectedID } ? selectedID : nil
        }
        var decodedFaviconsByOrigin: [String: NSImage] = [:]
        let restoredTabs = session.tabs
            .sorted { $0.position < $1.position }
            .map { storedTab -> BrowserTab in
                let favicon: NSImage?
                if let origin = storedTab.url.flatMap(BrowserNavigation.originKey(for:)),
                   let cached = decodedFaviconsByOrigin[origin] {
                    favicon = cached
                } else if let data = storedTab.faviconData, let image = NSImage(data: data) {
                    if let origin = storedTab.url.flatMap(BrowserNavigation.originKey(for:)) {
                        decodedFaviconsByOrigin[origin] = image
                    }
                    favicon = image
                } else {
                    favicon = nil
                }
                let tab = makeTab(
                    id: storedTab.id,
                    title: storedTab.title,
                    url: storedTab.url,
                    favicon: favicon
                )
                historyCursorByTabID[tab.id] = BrowserHistoryCursor(journeyID: UUID())
                if let url = storedTab.url {
                    pendingTabLoads[tab.id] = url
                }
                return tab
            }

        tabs = restoredTabs
        if let selectedBookmarkID {
            openBookmark(id: selectedBookmarkID)
            return
        }

        selectedTabID = restoredTabs.contains { $0.id == session.selectedTabID } ? session.selectedTabID : restoredTabs.first?.id
        if tabs.isEmpty {
            _ = createTab(url: nil, persist: false)
        }
    }

    private func resetStoredBrowserState() {
        bookmarkFaviconTasks.values.forEach { $0.cancel() }
        bookmarkFaviconTasks.removeAll()
        mountedTabIDs.removeAll()
        pendingTabLoads.removeAll()
        mountRequestedTabIDs = []
        historyCursorByTabID.removeAll()
        historyURLByTabID.removeAll()
        historyRecordTasksByTabID.values.forEach { $0.cancel() }
        historyRecordTasksByTabID.removeAll()
        historyCursorSourceByTabID.removeAll()
        parentTabIDByTabID.removeAll()
        recentlyClosedTabs.removeAll()
        tabs = []
        bookmarks = []
        selectedTabID = nil
        isElementFullscreenActive = false
    }

    private func makeTab(
        id: BrowserTab.ID = UUID(),
        webView: BrowserWebView? = nil,
        title: String = "New Tab",
        url: URL? = nil,
        favicon: NSImage? = nil
    ) -> BrowserTab {
        let resolvedWebView: BrowserWebView
        if let webView {
            resolvedWebView = webView
            BrowserWebView.replaceConfiguredScripts(
                on: webView.configuration.userContentController,
                includeConsoleBridge: true,
                includeMediaBridge: true,
                pageScripts: componentPageScripts,
                builtInScripts: PageContentScripts.userScripts(for: pageContentSettings)
            )
        } else {
            let configuration = WKWebViewConfiguration()
            configureWebViewConfiguration(configuration)
            resolvedWebView = BrowserWebView(frame: .zero, configuration: configuration)
        }

        let tab = BrowserTab(
            id: id,
            webView: resolvedWebView,
            title: title,
            url: url,
            favicon: favicon
        )

        tab.attachUIDelegate(self)
        tab.onStateDidChange = { [weak self] tab in
            self?.tabStateDidChange(tab)
        }
        tab.onNavigationDidFinish = { [weak self] tab in
            self?.tabNavigationDidFinish(tab)
        }
        tab.onURLDidChange = { [weak self] tab, url in
            self?.tabURLDidChange(tab, url: url)
        }
        tab.onFaviconDidLoad = { [weak self] tab, favicon in
            self?.tabFaviconDidLoad(tab, favicon: favicon)
        }
        tab.onFullscreenStateDidChange = { [weak self] _ in
            self?.refreshElementFullscreenState()
        }
        tab.onDownloadDidBegin = { [weak self] tab, download, request in
            self?.beginDownload(download, request: request, in: tab.webView)
        }
        tab.onExternalApplicationNavigationRequest = { [weak self] tab, url, sourceURL in
            self?.promptToOpenExternalApplication(url, from: tab, sourceURL: sourceURL)
        }
        tab.onLoginRequest = { [weak self] tab, challenge, answer in
            self?.askForLogin(challenge, in: tab, answer: answer) ?? false
        }
        tab.onNavigationDidCommit = { [weak self] tab in
            if tab.id == self?.selectedTabID { self?.activePageCommits &+= 1 }
            self?.pageContentRuntime.cancelPasskeys(tabID: tab.id)
            self?.hidePageContentOverlays(tabID: tab.id)
            self?.pageContentRuntime.forgetFrames(tabID: tab.id)
        }

        return tab
    }

    private func configureWebViewConfiguration(_ configuration: WKWebViewConfiguration) {
        configuration.websiteDataStore = websiteDataStore
        BrowserWebView.configure(
            configuration,
            consoleMessageHandler: BrowserConsoleScriptMessageHandler(browser: self),
            pageEventMessageHandler: BrowserPageEventScriptMessageHandler(browser: self),
            mediaMessageHandler: BrowserMediaScriptMessageHandler(browser: self),
            pageContentMessageHandler: PageContentMessageHandler(browser: self),
            pageScripts: componentPageScripts,
            builtInScripts: PageContentScripts.userScripts(for: pageContentSettings)
        )
    }

    func applyPageScriptsToOpenTabs() {
        let builtIn = PageContentScripts.userScripts(for: pageContentSettings)
        for tab in tabs {
            BrowserWebView.replaceConfiguredScripts(
                on: tab.webView.configuration.userContentController,
                includeConsoleBridge: true,
                includeMediaBridge: true,
                pageScripts: componentPageScripts,
                builtInScripts: builtIn
            )
        }
    }

    private func appendConsoleMessage(level: String, message: String, url: String?, source: String) {
        consoleMessages.append(BrowserConsoleMessage(
            date: Date(),
            level: level,
            message: message,
            url: url,
            source: source
        ))

        if consoleMessages.count > Self.consoleMessageLimit {
            consoleMessages.removeFirst(consoleMessages.count - Self.consoleMessageLimit)
        }
        if isConsoleVisible {
            consoleRevision &+= 1
        }
    }

    private func copyToPasteboard(_ value: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(value, forType: .string)
    }

    // All entry points (navigation, native context menu and explicit requests)
    // join the same lifecycle here, before WebKit asks for a destination.
    func beginDownload(
        _ download: WKDownload,
        request: URLRequest?,
        in webView: WKWebView,
        destinationDirectory: URL? = nil
    ) {
        guard downloadIDsByDownload[ObjectIdentifier(download)] == nil else { return }
        let request = request ?? download.originalRequest
        guard let sourceURL = request?.url, BrowserNavigation.isAllowedDownloadURL(sourceURL) else {
            download.cancel { _ in }
            return
        }
        let id = registerDownload(request: request, in: webView, destinationDirectory: destinationDirectory)
        attach(download, toExistingID: id, destinationDirectory: destinationDirectory ?? downloadDirectory)
    }

    private func registerDownload(request: URLRequest?, in webView: WKWebView, destinationDirectory: URL?) -> UUID {
        let id = UUID()
        downloadContexts[id] = DownloadContext(request: request, webView: webView,
                                               destinationDirectory: destinationDirectory ?? downloadDirectory)
        downloads.insert(
            BrowserDownload(
                id: id, sourceURL: request?.url, destinationURL: nil,
                suggestedFilename: request?.url?.lastPathComponent.nonEmpty ?? "Download",
                receivedBytes: 0, expectedBytes: nil, startedAt: Date(),
                finishedAt: nil, status: .inProgress, errorMessage: nil
            ), at: 0
        )
        showDownloadToast(for: downloads[0])
        persistDownload(id: id)
        return id
    }

    func startDownload(_ request: URLRequest, in webView: WKWebView, destinationDirectory: URL? = nil) {
        guard let url = request.url, BrowserNavigation.isAllowedDownloadURL(url) else { return }
        let id = registerDownload(request: request, in: webView, destinationDirectory: destinationDirectory)
        startTransfer(id: id, context: downloadContexts[id]!)
    }

    private func attach(
        _ download: WKDownload,
        toExistingID id: BrowserDownload.ID,
        destinationDirectory: URL? = nil
    ) {
        download.delegate = self
        activeDownloads[id] = download
        let downloadObjectID = ObjectIdentifier(download)
        downloadIDsByDownload[downloadObjectID] = id
        if let destinationDirectory {
            destinationDirectoriesByDownload[downloadObjectID] = destinationDirectory
        }
        observeDownloadProgress(download, id: id)
    }

    func download(
        _ download: WKDownload,
        decideDestinationUsing response: URLResponse,
        suggestedFilename: String,
        completionHandler: @escaping @MainActor @Sendable (URL?) -> Void
    ) {
        let objectID = ObjectIdentifier(download)
        guard let id = downloadIDsByDownload[objectID],
              downloads.first(where: { $0.id == id })?.status == .inProgress else {
            completionHandler(nil)
            return
        }
        do {
            if let response = response as? HTTPURLResponse, response.statusCode >= 400 {
                throw NSError(domain: "AriaDownload", code: response.statusCode,
                              userInfo: [NSLocalizedDescriptionKey: "The server refused the download (HTTP \(response.statusCode))."])
            }
            let directory = destinationDirectoriesByDownload[objectID] ?? downloadDirectory
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let destinationURL = uniqueDownloadURL(for: suggestedFilename, in: directory)
            reservedDownloadURLs[objectID] = destinationURL
            update(download) { item in
                item.suggestedFilename = suggestedFilename
                item.destinationURL = destinationURL
                item.expectedBytes = response.expectedContentLength > 0 ? response.expectedContentLength : nil
            }
            refreshDownloadToast(download)
            persistDownload(download)
            completionHandler(destinationURL)
        } catch {
            failDownload(download, error: error, resumeData: nil)
            completionHandler(nil)
        }
    }

    func downloadDidFinish(_ download: WKDownload) {
        guard let id = downloadIDsByDownload[ObjectIdentifier(download)],
              let item = downloads.first(where: { $0.id == id }), item.status == .inProgress else { return }
        guard let destinationURL = item.destinationURL,
              let attributes = try? FileManager.default.attributesOfItem(atPath: destinationURL.path),
              let size = attributes[.size] as? NSNumber else {
            failDownload(download, error: NSError(domain: "AriaDownload", code: 1,
                         userInfo: [NSLocalizedDescriptionKey: "The downloaded file could not be found."]), resumeData: nil)
            return
        }
        update(download) { item in
            item.status = .finished
            item.finishedAt = Date()
            item.receivedBytes = size.int64Value
            item.speedBytesPerSecond = nil
            item.retryAvailable = false
            item.errorMessage = nil
        }
        refreshDownloadToast(download)
        persistDownload(download)
        removeActiveDownload(download)
        downloadContexts.removeValue(forKey: id)
    }

    func download(
        _ download: WKDownload,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping @MainActor @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        completionHandler(.performDefaultHandling, nil)
    }

    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        failDownload(download, error: error, resumeData: resumeData)
    }

    private func failDownload(_ download: WKDownload, error: Error, resumeData: Data?) {
        guard let id = downloadIDsByDownload[ObjectIdentifier(download)],
              let context = downloadContexts[id] else { return }
        if let resumeData { context.resumeData = resumeData }
        update(download) { item in
            item.status = .failed
            item.finishedAt = Date()
            item.speedBytesPerSecond = nil
            item.retryAvailable = context.canRetry
            item.errorMessage = Self.isCancellationError(error) ? "Canceled" : error.localizedDescription
            if !context.canRetry {
                item.errorMessage = (item.errorMessage ?? "Download failed") + " Start it again from the website; the original export cannot be replayed safely."
            }
        }
        refreshDownloadToast(download)
        persistDownload(download)
        removeActiveDownload(download)
    }

    private func update(_ download: WKDownload, mutate: (inout BrowserDownload) -> Void) {
        guard let id = downloadIDsByDownload[ObjectIdentifier(download)],
              let index = downloads.firstIndex(where: { $0.id == id }) else {
            return
        }

        mutate(&downloads[index])
    }

    private func updateDownload(id: BrowserDownload.ID, mutate: (inout BrowserDownload) -> Void) {
        guard let index = downloads.firstIndex(where: { $0.id == id }) else {
            return
        }

        mutate(&downloads[index])
        showDownloadToast(for: downloads[index])
    }

    private func markDownloadCanceled(id: BrowserDownload.ID) {
        updateDownload(id: id) { item in
            guard item.status == .inProgress else {
                return
            }

            item.status = .failed
            item.finishedAt = Date()
            item.speedBytesPerSecond = nil
            item.errorMessage = "Canceled"
            item.retryAvailable = false
        }
        persistDownload(id: id)
    }

    private static func isCancellationError(_ error: Error) -> Bool {
        let nsError = error as NSError
        return nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled
    }

    private func observeDownloadProgress(_ download: WKDownload, id: BrowserDownload.ID) {
        let progress = download.progress
        activeDownloadProgressSnapshots[id] = (receivedBytes: 0, date: Date())

        let completedObservation = progress.observe(\.completedUnitCount, options: [.initial, .new]) { [weak self] progress, _ in
            Task { @MainActor in
                self?.updateDownloadProgress(id: id, progress: progress)
            }
        }
        let totalObservation = progress.observe(\.totalUnitCount, options: [.initial, .new]) { [weak self] progress, _ in
            Task { @MainActor in
                self?.updateDownloadProgress(id: id, progress: progress)
            }
        }

        activeDownloadProgressObservations[id] = [completedObservation, totalObservation]
    }

    private func updateDownloadProgress(id: BrowserDownload.ID, progress: Progress) {
        guard activeDownloads[id]?.progress === progress,
              let index = downloads.firstIndex(where: { $0.id == id }),
              downloads[index].status == .inProgress else {
            return
        }

        let receivedBytes = max(progress.completedUnitCount, 0)
        let expectedBytes = progress.totalUnitCount > 0 ? progress.totalUnitCount : nil
        let now = Date()
        let isFinishedChunk = expectedBytes.map { receivedBytes >= $0 } ?? false
        let expectedJustKnown = downloads[index].expectedBytes == nil && expectedBytes != nil
        if let lastPublish = lastDownloadUIPublishByID[id],
           !isFinishedChunk,
           !expectedJustKnown,
           now.timeIntervalSince(lastPublish) < 0.25 {
            return
        }
        lastDownloadUIPublishByID[id] = now

        let previousSnapshot = activeDownloadProgressSnapshots[id]

        var speedBytesPerSecond = downloads[index].speedBytesPerSecond
        if let previousSnapshot {
            let elapsed = now.timeIntervalSince(previousSnapshot.date)
            let byteDelta = receivedBytes - previousSnapshot.receivedBytes
            if elapsed >= 0.35, byteDelta >= 0 {
                speedBytesPerSecond = Int64(Double(byteDelta) / elapsed)
                activeDownloadProgressSnapshots[id] = (receivedBytes: receivedBytes, date: now)
            }
        } else {
            activeDownloadProgressSnapshots[id] = (receivedBytes: receivedBytes, date: now)
        }

        var updated = downloads[index]
        guard updated.receivedBytes != receivedBytes
                || updated.expectedBytes != expectedBytes
                || updated.speedBytesPerSecond != speedBytesPerSecond else {
            return
        }
        updated.receivedBytes = receivedBytes
        updated.expectedBytes = expectedBytes
        updated.speedBytesPerSecond = speedBytesPerSecond
        downloads[index] = updated
        showDownloadToast(for: updated)
    }

    private func removeActiveDownload(_ download: WKDownload) {
        let downloadObjectID = ObjectIdentifier(download)
        guard let id = downloadIDsByDownload.removeValue(forKey: downloadObjectID) else {
            return
        }

        activeDownloads.removeValue(forKey: id)
        activeDownloadProgressObservations.removeValue(forKey: id)
        activeDownloadProgressSnapshots.removeValue(forKey: id)
        lastDownloadUIPublishByID.removeValue(forKey: id)
        destinationDirectoriesByDownload.removeValue(forKey: downloadObjectID)
        reservedDownloadURLs.removeValue(forKey: downloadObjectID)
    }

    private func showToast(_ toast: BrowserToast) {
        cancelToastDismissal(id: toast.id)
        if let first = toasts.first, first.id == toast.id {
            toasts[0] = toast
            return
        }
        var next = toasts
        next.removeAll { $0.id == toast.id }
        next.insert(toast, at: 0)
        toasts = next
    }

    private func removeToast(id: BrowserToast.ID) {
        cancelToastDismissal(id: id)
        mediaPermissionRequests.removeValue(forKey: id)
        toastIDsByTag = toastIDsByTag.filter { $0.value != id }
        if let toast = toasts.first(where: { $0.id == id }), let downloadID = toast.downloadID {
            toastIDsByDownloadID.removeValue(forKey: downloadID)
        }
        toasts.removeAll { $0.id == id }
    }

    private func dismissToast(forDownloadID downloadID: BrowserDownload.ID) {
        guard let toastID = toastIDsByDownloadID[downloadID] else {
            return
        }

        removeToast(id: toastID)
    }

    private func resolveMediaPermissionToast(id: BrowserToast.ID, decision: WKPermissionDecision) {
        guard let request = mediaPermissionRequests.removeValue(forKey: id) else {
            removeToast(id: id)
            return
        }

        setMediaPermissionDecision(
            decision == .grant,
            for: request.deviceKinds,
            originKey: request.originKey
        )
        request.handler(decision)
        removeToast(id: id)
    }

    private func showDownloadToast(for download: BrowserDownload) {
        let toastID = toastIDsByDownloadID[download.id] ?? UUID()
        toastIDsByDownloadID[download.id] = toastID

        showToast(BrowserToast(
            id: toastID,
            kind: .download,
            title: download.displayName,
            message: download.detailText,
            iconSystemName: downloadIconSystemName(for: download.status),
            status: toastStatus(for: download.status),
            progressFraction: download.progressFraction,
            downloadID: download.id
        ))

        if download.status != .inProgress {
            scheduleToastDismissal(id: toastID, after: 5)
        }
    }

    private func refreshDownloadToast(_ download: WKDownload) {
        guard let id = downloadIDsByDownload[ObjectIdentifier(download)],
              let item = downloads.first(where: { $0.id == id }) else {
            return
        }

        showDownloadToast(for: item)
    }

    private func scheduleToastDismissal(id: BrowserToast.ID, after delay: TimeInterval) {
        cancelToastDismissal(id: id)
        toastDismissalTasks[id] = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            await MainActor.run {
                self?.removeToast(id: id)
            }
        }
    }

    private func cancelToastDismissal(id: BrowserToast.ID) {
        toastDismissalTasks[id]?.cancel()
        toastDismissalTasks.removeValue(forKey: id)
    }

    private func downloadIconSystemName(for status: BrowserDownloadStatus) -> String {
        switch status {
        case .inProgress:
            return "arrow.down.circle"
        case .finished:
            return "checkmark.circle.fill"
        case .failed:
            return "exclamationmark.circle.fill"
        }
    }

    private func toastStatus(for downloadStatus: BrowserDownloadStatus) -> BrowserToastStatus {
        switch downloadStatus {
        case .inProgress:
            return .pending
        case .finished:
            return .success
        case .failed:
            return .failure
        }
    }

    private func persistDownload(_ download: WKDownload) {
        guard let id = downloadIDsByDownload[ObjectIdentifier(download)] else {
            return
        }

        persistDownload(id: id)
    }

    private func persistDownload(id: BrowserDownload.ID) {
        guard let item = downloads.first(where: { $0.id == id }) else {
            return
        }

        Task { [persistence] in
            await AddonServiceBridge.saveDownload(item, fallback: persistence)
        }
    }

    private func persistMediaPermissionDecision(originKey: String, kind: BrowserMediaDeviceKind, isAllowed: Bool) {
        Task { [persistence] in
            await AddonServiceBridge.saveMediaPermissionDecision(
                origin: originKey,
                deviceKind: kind.rawValue,
                isAllowed: isAllowed,
                fallback: persistence
            )
        }
    }

    private func uniqueDownloadURL(
        for suggestedFilename: String,
        in downloadsDirectory: URL
    ) -> URL {
        let fileManager = FileManager.default
        let sanitizedName = sanitizedFilename(suggestedFilename.nonEmpty ?? "Download")
        let baseURL = downloadsDirectory.appendingPathComponent(sanitizedName, isDirectory: false)

        guard fileManager.fileExists(atPath: baseURL.path) || reservedDownloadURLs.values.contains(baseURL) else {
            return baseURL
        }

        let name = baseURL.deletingPathExtension().lastPathComponent
        let pathExtension = baseURL.pathExtension

        for index in 2...999 {
            let candidateName = pathExtension.isEmpty ? "\(name) \(index)" : "\(name) \(index).\(pathExtension)"
            let candidateURL = downloadsDirectory.appendingPathComponent(candidateName, isDirectory: false)
            if !fileManager.fileExists(atPath: candidateURL.path), !reservedDownloadURLs.values.contains(candidateURL) {
                return candidateURL
            }
        }

        return downloadsDirectory.appendingPathComponent("\(UUID().uuidString)-\(sanitizedName.prefix(50))", isDirectory: false)
    }

    private static var downloadsDirectory: URL {
        let fileManager = FileManager.default
        return fileManager.urls(for: .downloadsDirectory, in: .userDomainMask).first
            ?? fileManager.homeDirectoryForCurrentUser.appendingPathComponent("Downloads", isDirectory: true)
    }

    private func sanitizedFilename(_ filename: String) -> String {
        let invalidCharacters = CharacterSet(charactersIn: "/\\:")
            .union(.newlines)
            .union(.controlCharacters)
        let components = filename.components(separatedBy: invalidCharacters)
        var name = components.joined(separator: "-").trimmingCharacters(in: .whitespacesAndNewlines)
        if name.isEmpty || name == "." || name == ".." { name = "Download" }
        // Leave room for collision suffixes within the filesystem component limit.
        while name.utf8.count > 230 { name.removeLast() }
        return name
    }

    private func load(_ url: URL, in tab: BrowserTab) {
        guard BrowserNavigation.isAllowedNavigationURL(url) else {
            return
        }

        let isHosted = tab.webView.superview != nil
        guard mountedTabIDs.contains(tab.id) || isHosted else {
            tab.prepareDeferredLoad(url)
            pendingTabLoads[tab.id] = url
            requestMount(for: tab.id)
            persistSession()
            return
        }

        tab.load(url)
    }

    private func requestMount(for tabID: BrowserTab.ID) {
        var tabIDs = mountRequestedTabIDs
        tabIDs.insert(tabID)
        mountRequestedTabIDs = tabIDs
    }

    private func tabStateDidChange(_: BrowserTab) {
        tabStateRevision += 1
        persistSession()
    }

    private func updateActiveTabZoom(tabID: BrowserTab.ID? = nil, _ update: (BrowserTab) -> Void) {
        guard let targetTab = resolvedTab(id: tabID) else {
            return
        }

        let previousZoom = targetTab.pageZoom
        update(targetTab)

        guard targetTab.pageZoom != previousZoom else {
            return
        }

        showZoomHUD(for: targetTab)
    }

    private func showZoomHUD(for tab: BrowserTab) {
        let hud = BrowserZoomHUD(percentText: tab.pageZoomPercentText)
        zoomHUDDismissalTask?.cancel()
        zoomHUD = hud

        zoomHUDDismissalTask = Task { @MainActor [weak self, hudID = hud.id] in
            try? await Task.sleep(nanoseconds: 900_000_000)

            guard !Task.isCancelled,
                  self?.zoomHUD?.id == hudID else {
                return
            }

            self?.zoomHUD = nil
        }
    }

    private func tabNavigationDidFinish(_ tab: BrowserTab) {
        syncBookmark(for: tab)
        persistSession()
        refreshHistoryMetadataIfNeeded()
    }

    private func tabURLDidChange(_ tab: BrowserTab, url: URL) {
        syncBookmark(for: tab)
        persistSession()

        let urlString = url.absoluteString
        if historyURLByTabID[tab.id] == urlString {
            return
        }

        let title = tab.displayTitle
        let tabID = tab.id
        historyURLByTabID[tabID] = urlString
        enqueueHistoryRecord(tabID: tabID, url: url, title: title)
    }

    private func refreshHistoryMetadataIfNeeded() {
        isHistoryDirty = true
        if isHistoryVisible || address.isEditing {
            refreshHistoryEntries()
        }
    }

    private func enqueueHistoryRecord(
        tabID: BrowserTab.ID,
        url: URL,
        title: String
    ) {
        let previousTask = historyRecordTasksByTabID[tabID]
        let generation = profileGeneration
        let task = Task { [weak self, persistence] in
            await previousTask?.value
            guard !Task.isCancelled else {
                return
            }

            let sourceTask = await MainActor.run { () -> Task<Void, Never>? in
                guard let self,
                      self.profileGeneration == generation,
                      let sourceTabID = self.historyCursorSourceByTabID[tabID] else {
                    return nil
                }

                return self.historyRecordTasksByTabID[sourceTabID]
            }
            await sourceTask?.value
            guard !Task.isCancelled else {
                return
            }

            let treeRelationship = await MainActor.run { () -> BrowserPendingHistoryRelationship? in
                guard let self, self.profileGeneration == generation else { return nil }
                self.adoptPendingHistoryCursorSource(for: tabID)
                return self.historyTreeRelationship(for: tabID, url: url)
            }

            guard let treeRelationship else {
                await MainActor.run {
                    guard let self, self.profileGeneration == generation else { return }
                    self.refreshHistoryMetadataIfNeeded()
                }
                return
            }

            let visitID = await AddonServiceBridge.recordHistoryVisit(
                url: url,
                title: title,
                tabID: tabID,
                journeyID: treeRelationship.journeyID,
                parentVisitID: treeRelationship.parentVisitID,
                fallback: persistence
            )

            await MainActor.run {
                guard let self, self.profileGeneration == generation else { return }
                if let visitID {
                    self.recordHistoryTreeVisit(visitID, for: tabID, url: url, relationship: treeRelationship)
                }
                self.refreshHistoryMetadataIfNeeded()
            }
        }
        historyRecordTasksByTabID[tabID] = task
    }

    private func historyTreeRelationship(
        for tabID: BrowserTab.ID,
        url: URL
    ) -> BrowserPendingHistoryRelationship? {
        var cursor = historyCursorByTabID[tabID] ?? BrowserHistoryCursor(journeyID: UUID())
        defer {
            historyCursorByTabID[tabID] = cursor
        }

        if cursor.moveToExistingVisit(for: url) {
            return nil
        }

        cursor.removeForwardBranch()
        return BrowserPendingHistoryRelationship(
            journeyID: cursor.journeyID,
            parentVisitID: cursor.currentVisitID
        )
    }

    private func adoptPendingHistoryCursorSource(for tabID: BrowserTab.ID) {
        guard let sourceTabID = historyCursorSourceByTabID.removeValue(forKey: tabID) else {
            return
        }

        if let sourceCursor = historyCursorByTabID[sourceTabID] {
            historyCursorByTabID[tabID] = sourceCursor.cursorForChildTab()
        } else {
            historyCursorByTabID[tabID] = BrowserHistoryCursor(journeyID: UUID())
        }
    }

    private func recordHistoryTreeVisit(
        _ visitID: Int64,
        for tabID: BrowserTab.ID,
        url: URL,
        relationship: BrowserPendingHistoryRelationship
    ) {
        var cursor = historyCursorByTabID[tabID] ?? BrowserHistoryCursor(journeyID: relationship.journeyID)
        cursor.journeyID = relationship.journeyID
        cursor.append(visitID, url: url)
        historyCursorByTabID[tabID] = cursor
        historyURLByTabID[tabID] = url.absoluteString
    }

    private func refreshElementFullscreenState() {
        isElementFullscreenActive = activeTab?.isElementFullscreenActive == true
    }

    private func persistSession() {
        guard !isApplyingStoredState else {
            return
        }

        let generation = profileGeneration
        let sessionID = windowSessionID
        sessionPersistenceTask?.cancel()
        sessionPersistenceTask = Task { [weak self, persistence] in
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled,
                  let self,
                  self.profileGeneration == generation else {
                return
            }
            let snapshot = self.sessionSnapshot()
            await AddonServiceBridge.saveSession(
                sessionID: sessionID,
                tabs: snapshot.tabs,
                selectedTabID: snapshot.selectedTabID,
                fallback: persistence
            )
        }
    }

    private func sessionSnapshot() -> (tabs: [BrowserTabSnapshot], selectedTabID: UUID?) {
        let bookmarkedTabIDs = Set(bookmarks.compactMap(\.tabID))
        let selectedBookmarkID = selectedTabID.flatMap(bookmarkID(owning:))
        let sessionTabs = tabs.filter { !bookmarkedTabIDs.contains($0.id) }
        let persistedSelectedTabID = selectedBookmarkID
            ?? (sessionTabs.contains { $0.id == selectedTabID } ? selectedTabID : sessionTabs.first?.id)
        let snapshots = sessionTabs.enumerated().map { index, tab in
            BrowserTabSnapshot(
                id: tab.id,
                position: index,
                title: tab.displayTitle,
                url: tab.url
            )
        }

        return (snapshots, persistedSelectedTabID)
    }

    private func tabFaviconDidLoad(_ tab: BrowserTab, favicon: NSImage) {
        syncBookmark(for: tab)

        guard let pageURL = tab.url,
              let origin = BrowserNavigation.originKey(for: pageURL),
              let cgImage = favicon.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            return
        }

        let generation = profileGeneration
        Task.detached(priority: .utility) { [weak self, persistence] in
            guard let imageData = Self.encodeCompressedFaviconPNG(cgImage) else {
                return
            }
            // Don't store one profile's favicon in another after a switch.
            let stillCurrent = await MainActor.run { self?.profileGeneration == generation }
            guard stillCurrent else { return }
            await AddonServiceBridge.saveFavicon(
                origin: origin,
                pageURL: pageURL,
                imageData: imageData,
                fallback: persistence
            )
            await MainActor.run {
                guard let self, self.profileGeneration == generation else { return }
                self.isHistoryDirty = true
                if self.isHistoryVisible || self.address.isEditing {
                    self.refreshHistoryEntries()
                }
            }
        }
    }

    private func persistBookmark(_ bookmark: BrowserBookmark, position: Int) {
        let storedBookmark = StoredBrowserBookmark(
            id: bookmark.id,
            position: position,
            title: bookmark.title,
            url: bookmark.url
        )
        Task { [persistence] in
            await AddonServiceBridge.saveBookmark(storedBookmark, fallback: persistence)
        }
    }

    private func promptToEditBookmarkURL(id: BrowserBookmark.ID, draftURL: String?, problem: String? = nil) {
        guard let bookmark = bookmarks.first(where: { $0.id == id }) else {
            return
        }
        if hasNoticesAddon {
            ask(title: problem == nil ? "Edit Bookmark URL" : "Unable to Update Bookmark",
                message: problem ?? bookmark.displayTitle, icon: problem == nil ? "bookmark" : "exclamationmark.triangle",
                source: bookmark.displayTitle,
                fields: [BrowserNoticeField(id: "url", placeholder: "https://example.com", value: draftURL ?? bookmark.url.absoluteString)],
                actions: [BrowserNoticeAction(id: "cancel", label: "Cancel"), BrowserNoticeAction(id: "save", label: "Save", primary: true)],
                tabID: nil, fallback: {},
                answer: { [weak self] action, values in
                    guard action == "save" else { return }
                    self?.saveEditedBookmarkURL(id: id, address: values["url"] ?? "", attachedTo: nil)
                })
            return
        }

        let textField = NSTextField(frame: NSRect(x: 0, y: 0, width: 360, height: 24))
        textField.stringValue = draftURL ?? bookmark.url.absoluteString
        textField.placeholderString = "https://example.com"

        let alert = NSAlert()
        alert.messageText = "Edit Bookmark URL"
        alert.informativeText = bookmark.displayTitle
        alert.accessoryView = textField
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")

        let window = activeTab?.webView.window ?? NSApp.keyWindow
        runAlert(alert, attachedTo: window) { [weak self] response in
            guard response == .alertFirstButtonReturn else {
                return
            }

            self?.saveEditedBookmarkURL(
                id: id,
                address: textField.stringValue,
                attachedTo: window
            )
        }
    }

    private func saveEditedBookmarkURL(id: BrowserBookmark.ID, address: String, attachedTo window: NSWindow?) {
        guard let url = BrowserNavigation.bookmarkURL(from: address) else {
            presentBookmarkURLError(
                message: "Enter a valid HTTP or HTTPS URL.",
                id: id,
                draftURL: address,
                attachedTo: window
            )
            return
        }

        guard !bookmarks.contains(where: {
            $0.id != id && BrowserNavigation.isSameBookmarkPage($0.url, url)
        }) else {
            presentBookmarkURLError(
                message: "That page is already bookmarked.",
                id: id,
                draftURL: address,
                attachedTo: window
            )
            return
        }

        guard let bookmarkIndex = bookmarks.firstIndex(where: { $0.id == id }) else {
            return
        }

        if bookmarks[bookmarkIndex].url == url {
            return
        }

        bookmarkFaviconTasks[id]?.cancel()
        bookmarkFaviconTasks.removeValue(forKey: id)
        bookmarks[bookmarkIndex].url = url
        bookmarks[bookmarkIndex].favicon = nil

        let bookmark = bookmarks[bookmarkIndex]
        persistBookmark(bookmark, position: bookmarkIndex)

        if let tabID = bookmark.tabID,
           let tab = tabs.first(where: { $0.id == tabID }) {
            load(url, in: tab)
        } else {
            loadBookmarkFaviconIfNeeded(bookmark)
        }

        persistSession()
    }

    private func presentBookmarkURLError(
        message: String,
        id: BrowserBookmark.ID,
        draftURL: String,
        attachedTo window: NSWindow?
    ) {
        if hasNoticesAddon {
            promptToEditBookmarkURL(id: id, draftURL: draftURL, problem: message)
            return
        }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Unable to Update Bookmark"
        alert.informativeText = message
        alert.addButton(withTitle: "OK")

        runAlert(alert, attachedTo: window) { [weak self] _ in
            self?.promptToEditBookmarkURL(id: id, draftURL: draftURL)
        }
    }

    @discardableResult
    private func syncBookmark(for tab: BrowserTab) -> BrowserBookmark.ID? {
        guard let bookmarkIndex = bookmarks.firstIndex(where: { $0.tabID == tab.id }) else {
            return nil
        }

        guard let url = tab.currentURL,
              BrowserNavigation.isAllowedNavigationURL(url) else {
            return bookmarks[bookmarkIndex].id
        }

        var bookmark = bookmarks[bookmarkIndex]
        var didUpdateBookmark = false
        var shouldPersistBookmark = false

        let didChangeURL = bookmark.url != url
        if didChangeURL {
            bookmark.url = url
            bookmark.favicon = tab.favicon
            bookmarkFaviconTasks[bookmark.id]?.cancel()
            bookmarkFaviconTasks.removeValue(forKey: bookmark.id)
            didUpdateBookmark = true
            shouldPersistBookmark = true
        }

        let title = tab.displayTitle
        if bookmark.title != title, didChangeURL || tab.currentURL != nil {
            bookmark.title = title
            didUpdateBookmark = true
            shouldPersistBookmark = true
        }

        if let favicon = tab.favicon, bookmark.favicon !== favicon {
            bookmark.favicon = favicon
            didUpdateBookmark = true
        }

        if didUpdateBookmark {
            bookmarks[bookmarkIndex] = bookmark
        }

        if shouldPersistBookmark {
            persistBookmark(bookmark, position: bookmarkIndex)
        }

        return bookmark.id
    }

    private func removeBookmark(id: BrowserBookmark.ID) {
        bookmarkFaviconTasks[id]?.cancel()
        bookmarkFaviconTasks.removeValue(forKey: id)
        bookmarks.removeAll { $0.id == id }

        let remainingBookmarks = bookmarks.enumerated().map { index, bookmark in
            StoredBrowserBookmark(
                id: bookmark.id,
                position: index,
                title: bookmark.title,
                url: bookmark.url
            )
        }
        Task { [persistence] in
            await AddonServiceBridge.deleteBookmarkAndReindex(
                id: id,
                remainingBookmarks: remainingBookmarks,
                fallback: persistence
            )
        }
    }

    private func bookmark(for url: URL) -> BrowserBookmark? {
        bookmarks.first { BrowserNavigation.isSameBookmarkPage($0.url, url) }
    }

    private func bookmarkID(owning tabID: BrowserTab.ID) -> BrowserBookmark.ID? {
        bookmarks.first { $0.tabID == tabID }?.id
    }

    private func clearBookmarkTabBinding(for tabID: BrowserTab.ID) {
        guard let bookmarkIndex = bookmarks.firstIndex(where: { $0.tabID == tabID }) else {
            return
        }

        bookmarks[bookmarkIndex].tabID = nil
    }

    private func insertionIndexForBookmark(at bookmarkIndex: Int) -> Int {
        let earlierBookmarkTabIDs = Set(bookmarks.prefix(bookmarkIndex).compactMap(\.tabID))
        let index = tabs.lastIndex { earlierBookmarkTabIDs.contains($0.id) }
        return index.map { tabs.index(after: $0) } ?? tabs.startIndex
    }

    private func insertTab(_ tab: BrowserTab, after sourceTabID: BrowserTab.ID?) {
        guard let sourceTabID,
              let sourceIndex = tabs.firstIndex(where: { $0.id == sourceTabID }) else {
            tabs.append(tab)
            return
        }

        tabs.insert(tab, at: tabs.index(after: sourceIndex))
    }

    /// The tab above the one closed at `closedIndex`, or the new first tab when the first was closed.
    private func replacementSelectedTabID(closedIndex: Int) -> BrowserTab.ID? {
        guard !tabs.isEmpty else {
            return nil
        }

        return tabs[min(max(closedIndex - 1, 0), tabs.count - 1)].id
    }

    private func rememberClosedTab(_ tab: BrowserTab, position: Int) {
        recentlyClosedTabs.append(RecentlyClosedTab(
            id: tab.id,
            title: tab.title,
            url: pendingTabLoads[tab.id] ?? tab.currentURL,
            position: position,
            parentTabID: parentTabIDByTabID[tab.id]
        ))

        if recentlyClosedTabs.count > Self.recentlyClosedTabLimit {
            recentlyClosedTabs.removeFirst(recentlyClosedTabs.count - Self.recentlyClosedTabLimit)
        }
    }

    private func loadBookmarkFaviconIfNeeded(_ bookmark: BrowserBookmark) {
        guard bookmark.favicon == nil, bookmarkFaviconTasks[bookmark.id] == nil else {
            return
        }

        let bookmarkID = bookmark.id
        let pageURL = bookmark.url
        bookmarkFaviconTasks[bookmarkID] = Task { [weak self] in
            let image = await BrowserTab.fetchFavicon(for: pageURL, webView: nil)

            await MainActor.run {
                guard let self else {
                    return
                }

                self.bookmarkFaviconTasks.removeValue(forKey: bookmarkID)

                guard let image,
                      let index = self.bookmarks.firstIndex(where: { $0.id == bookmarkID }) else {
                    return
                }

                self.bookmarks[index].favicon = image
            }
        }
    }

    func tab(for webView: WKWebView) -> BrowserTab? {
        tabs.first { $0.webView === webView }
    }

    private var activeOriginKey: String? {
        guard let url = activeTab?.currentURL else {
            return nil
        }

        return BrowserNavigation.originKey(for: url)
    }

    private func runAlert(_ alert: NSAlert, attachedTo window: NSWindow?, completion: @escaping (NSApplication.ModalResponse) -> Void) {
        if let window {
            alert.beginSheetModal(for: window, completionHandler: completion)
        } else {
            completion(alert.runModal())
        }
    }

    private static func applicationDisplayName(at url: URL) -> String {
        if let bundle = Bundle(url: url) {
            for key in ["CFBundleDisplayName", "CFBundleName"] {
                if let value = bundle.object(forInfoDictionaryKey: key) as? String {
                    let trimmedValue = value.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmedValue.isEmpty {
                        return trimmedValue
                    }
                }
            }
        }

        let displayName = FileManager.default.displayName(atPath: url.path)
        if displayName.hasSuffix(".app") {
            return String(displayName.dropLast(4))
        }

        return displayName
    }

    private static func externalApplicationSourceDescription(for url: URL?) -> String {
        guard let url,
              let scheme = url.scheme?.lowercased(),
              let host = url.host(),
              !host.isEmpty,
              scheme == "http" || scheme == "https" else {
            return "This page"
        }

        let port = url.port.map { ":\($0)" } ?? ""
        return "\(scheme)://\(host)\(port)"
    }

    private func dialogTitle(for frame: WKFrameInfo) -> String {
        frame.request.url?.host() ?? "This webpage"
    }

    private func originDescription(_ origin: WKSecurityOrigin) -> String {
        let port = origin.port == 0 ? "" : ":\(origin.port)"
        return "\(origin.`protocol`)://\(origin.host)\(port)"
    }

    private func originKey(for origin: WKSecurityOrigin) -> String {
        let port = origin.port == 0 ? "" : ":\(origin.port)"
        return "\(origin.`protocol`)://\(origin.host)\(port)"
    }

    private func setMediaPermissionDecision(_ isAllowed: Bool, for kinds: Set<BrowserMediaDeviceKind>, originKey: String) {
        var decisions = mediaPermissionDecisionsByOrigin[originKey] ?? [:]
        for kind in kinds {
            decisions[kind] = isAllowed
            persistMediaPermissionDecision(originKey: originKey, kind: kind, isAllowed: isAllowed)
        }
        mediaPermissionDecisionsByOrigin[originKey] = decisions
    }

    private func mediaDeviceKinds(for type: WKMediaCaptureType) -> Set<BrowserMediaDeviceKind> {
        switch type {
        case .camera:
            return [.camera]
        case .microphone:
            return [.microphone]
        case .cameraAndMicrophone:
            return [.camera, .microphone]
        @unknown default:
            return [.camera, .microphone]
        }
    }

    private func mediaCaptureDescription(_ type: WKMediaCaptureType) -> String {
        switch type {
        case .camera:
            return "Camera"
        case .microphone:
            return "Microphone"
        case .cameraAndMicrophone:
            return "Camera and Microphone"
        @unknown default:
            return "Media Devices"
        }
    }

    private func mediaCaptureIconSystemName(_ type: WKMediaCaptureType) -> String {
        switch type {
        case .camera:
            return "video.fill"
        case .microphone:
            return "mic.fill"
        case .cameraAndMicrophone:
            return "video.badge.waveform.fill"
        @unknown default:
            return "record.circle"
        }
    }

}

private struct RecentlyClosedTab {
    // Store only restoration details so closing a tab can release its web view.
    let id: BrowserTab.ID
    let title: String
    let url: URL?
    let position: Int
    let parentTabID: BrowserTab.ID?
}

private struct BrowserPendingHistoryRelationship {
    let journeyID: UUID
    let parentVisitID: Int64?
}

private struct BrowserHistoryCursor {
    private struct Entry {
        let visitID: Int64
        let urlString: String
    }

    var journeyID: UUID
    private var path: [Entry] = []
    private var currentIndex = -1

    init(journeyID: UUID) {
        self.journeyID = journeyID
    }

    var currentVisitID: Int64? {
        guard path.indices.contains(currentIndex) else {
            return nil
        }

        return path[currentIndex].visitID
    }

    mutating func append(_ visitID: Int64, url: URL) {
        removeForwardBranch()
        path.append(Entry(visitID: visitID, urlString: url.absoluteString))
        currentIndex = path.count - 1
    }

    mutating func moveToExistingVisit(for url: URL) -> Bool {
        guard let matchingIndex = path.lastIndex(where: { $0.urlString == url.absoluteString }) else {
            return false
        }

        currentIndex = matchingIndex
        return true
    }

    mutating func removeForwardBranch() {
        guard currentIndex + 1 < path.count else {
            return
        }

        path.removeSubrange((currentIndex + 1)..<path.count)
    }

    func cursorForChildTab() -> BrowserHistoryCursor {
        var cursor = self
        cursor.removeForwardBranch()
        return cursor
    }
}

private struct BrowserMediaPermissionRequest {
    let originKey: String
    let deviceKinds: Set<BrowserMediaDeviceKind>
    let handler: (WKPermissionDecision) -> Void
}

/// Sensitive request headers/bodies and opaque WebKit resume data are deliberately
/// session-only. Never turn a persisted history URL into a replacement GET request.
@MainActor
private final class DownloadContext {
    let request: URLRequest?
    weak var sourceWebView: WKWebView?
    let websiteDataStore: WKWebsiteDataStore
    let userAgent: String?
    let destinationDirectory: URL
    var resumeData: Data?
    var attempt = UUID()

    init(request: URLRequest?, webView: WKWebView, destinationDirectory: URL) {
        self.request = request
        sourceWebView = webView
        websiteDataStore = webView.configuration.websiteDataStore
        userAgent = webView.customUserAgent
        self.destinationDirectory = destinationDirectory
    }

    var canRetry: Bool {
        if resumeData != nil { return true }
        guard let request, let url = request.url,
              BrowserNavigation.isAllowedDownloadURL(url), request.httpBodyStream == nil else { return false }
        if url.scheme == "blob" && sourceWebView == nil { return false }
        let method = request.httpMethod?.uppercased() ?? "GET"
        // WebKit may omit a streamed POST body in originalRequest. Reopening the
        // export is safer than silently issuing an empty POST or a different GET.
        return method == "GET" || method == "HEAD" || request.httpBody != nil
    }

    func webViewForRetry() -> WKWebView {
        if let sourceWebView { return sourceWebView }
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = websiteDataStore
        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.customUserAgent = userAgent
        return webView
    }
}


/// A hidden download-only navigation preserves HTTP bodies and initializes
/// cookie handling when the originating webview has been released.
/// No response is rendered or scripted, and the browsing tab is never navigated.
@MainActor
private final class DownloadRequestLoader: NSObject, WKNavigationDelegate {
    private let webView: WKWebView
    private let request: URLRequest
    private let didStart: (WKDownload) -> Void
    private let didFail: (Error) -> Void
    private var finished = false

    init(request: URLRequest, source: WKWebView, didStart: @escaping (WKDownload) -> Void,
         didFail: @escaping (Error) -> Void) {
        self.request = request
        self.didStart = didStart
        self.didFail = didFail
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = source.configuration.websiteDataStore
        webView = WKWebView(frame: .zero, configuration: configuration)
        webView.customUserAgent = source.customUserAgent
        super.init()
        webView.navigationDelegate = self
    }

    func start() {
        if webView.load(request) == nil { fail(URLError(.cannotLoadFromNetwork)) }
    }

    func cancel() {
        finished = true
        webView.stopLoading()
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse,
                 decisionHandler: @escaping @MainActor @Sendable (WKNavigationResponsePolicy) -> Void) {
        decisionHandler(.download)
    }

    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
        guard !finished else { download.cancel { _ in }; return }
        finished = true
        didStart(download)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { fail(error) }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { fail(error) }

    private func fail(_ error: Error) {
        guard !finished else { return }
        finished = true
        didFail(error)
    }
}

/// The address being typed into an address field. Every field shows it, and list providers like
/// Suggestions rank what matches it.
struct AddressEditing: Equatable, Sendable {
    enum Mode: String, Sendable {
        /// Changes the address of the page showing.
        case navigate
        /// Opens what's typed in a new tab.
        case newTab = "new"
    }

    var isEditing = false
    var mode: Mode = .navigate
    /// What's typed. Lists that filter by the address read this.
    var text = ""
    /// Text an add-on shows in the field instead of what's typed, like the row the arrow keys are on.
    var preview: String?
    /// Counts up each time editing starts, so the field showing it takes the keyboard.
    var focus = 0
    /// The tab that was active when editing started.
    var tabID: UUID?

    /// What the address field shows.
    var shown: String { preview ?? text }
}
