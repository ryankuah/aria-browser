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
    private static let recentlyClosedPageLimit = 20

    /// Pages live for the lifetime of the window, independently of the layout.
    @Published var pages = PageRegistry()
    private var behavior: BehaviorGraph { LayoutStore.shared.behavior }
    var focusedPageID: UUID? {
        get { pages.focused }
        set {
            guard pages.focused != newValue else { return }
            pages.focused = newValue
            refreshElementFullscreenState()
            syncPageMediaPolling()
        }
    }
    func parentPage(of id: UUID) -> UUID? { pages.parents[id] }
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
    /// Live targets published by page detector add-ons, keyed by page anchor ID.
    @Published var pageTargets: [String: PageTargetOverlay] = [:]
    private var registeredDetectorWorlds: Set<String> = [PageContentScripts.Detector.field.rawValue, PageContentScripts.Detector.video.rawValue]
    @Published private var mountRequestedPageIDs: Set<BrowserPage.ID> = []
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
    let eventWindowID = UUID().uuidString
    private var windowSessionID: String = BrowserDatabase.defaultSessionID
    private var windowCloseObserver: NSObjectProtocol?
    private weak var observedWindow: NSWindow?
    private var startupLoadTask: Task<Void, Never>?
    private var historyRefreshTask: Task<Void, Never>?
    private var databaseRefreshTask: Task<Void, Never>?
    private var passwordRefreshTask: Task<Void, Never>?
    private var sessionPersistenceTask: Task<Void, Never>?
    private var mountedPageIDs: Set<BrowserPage.ID> = []
    private var pendingPageLoads: [BrowserPage.ID: URL] = [:]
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
        let pageID: BrowserPage.ID?
        /// Takes the button picked, or nil when dismissed, and what was typed into each field.
        let answer: (String?, [String: String]) -> Void
    }
    private var externalApplicationPromptURLs: Set<String> = []
    private var toastDismissalTasks: [BrowserToast.ID: Task<Void, Never>] = [:]
    private var zoomHUDDismissalTask: Task<Void, Never>?
    private var recentlyClosedPages: [RecentlyClosedPage] = []
    private var isApplyingStoredState = false
    private var historyCursorByPageID: [BrowserPage.ID: BrowserHistoryCursor] = [:]
    private var historyURLByPageID: [BrowserPage.ID: String] = [:]
    private var historyRecordTasksByPageID: [BrowserPage.ID: Task<Void, Never>] = [:]
    private var historyCursorSourceByPageID: [BrowserPage.ID: BrowserPage.ID] = [:]

    var activeDownloadIDs: Set<UUID> {
        Set(activeDownloads.keys).union(pendingDownloadRequests.keys)
    }

    var focusedPage: BrowserPage? {
        pages.open.first { $0.id == focusedPageID }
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
                browser.applyPageScriptsToOpenPages()
            }
        }
        loadPersistedState()
    }

    // Freeze outgoing policy while its profile still owns the active packages.
    private var leavingProfile: (id: String, snapshot: WindowSnapshot?)?

    func prepareForProfileChange() {
        guard leavingProfile == nil else { return }
        sessionPersistenceTask?.cancel()
        leavingProfile = (activeProfileID, capturesSession ? sessionSnapshot() : nil)
    }

    private var capturesSession: Bool {
        hasLoadedStartupData && behavior.components.contains { component in
            component.hooks.contains { $0.hook == "session.capture" && $0.value == "allow" }
        }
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
        for task in historyRecordTasksByPageID.values { task.cancel() }
        historyRecordTasksByPageID.removeAll()
        pageContentRuntime.cancelAll()
        for tab in pages.open {
            tab.prepareForClose()
        }

        guard let registrationID = windowRegistrationID else { return }
        windowRegistrationID = nil
        let closingSessionID = windowSessionID
        let store = persistence
        let successor = BrowserWindowCoordinator.shared.unregister(id: registrationID)

        if closingSessionID != BrowserDatabase.defaultSessionID {
            // Only the primary session is restored at launch, so a closed secondary window's pages go with it.
            sessionPersistenceTask?.cancel()
            sessionPersistenceTask = nil
            Task { await store.deleteSession(sessionID: closingSessionID) }
        } else if let successor {
            sessionPersistenceTask?.cancel()
            sessionPersistenceTask = nil
            successor.adoptPrimarySession()
        }
    }

    /// Moves this window's pages into the primary session after the primary window closed.
    func adoptPrimarySession() {
        let previous = windowSessionID
        guard previous != BrowserDatabase.defaultSessionID else { return }
        windowSessionID = BrowserDatabase.defaultSessionID
        sessionPersistenceTask?.cancel()
        sessionPersistenceTask = nil
        let store = persistence
        let snapshot = capturesSession ? sessionSnapshot() : nil
        Task {
            if let snapshot {
                await store.saveSession(snapshot, sessionID: BrowserDatabase.defaultSessionID, replacing: previous)
            }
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
        let outgoingSnapshot = leavingProfile?.id == activeProfileID
            ? leavingProfile?.snapshot : (capturesSession ? sessionSnapshot() : nil)
        leavingProfile = nil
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
                await outgoingPersistence.saveSession(outgoingSnapshot, sessionID: outgoingSessionID)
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

        for tab in pages.open {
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
        pageTargets = [:]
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
        pages = PageRegistry()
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
        historyRecordTasksByPageID.values.forEach { $0.cancel() }
        historyCursorSourceByPageID.removeAll()
        toastDismissalTasks.values.forEach { $0.cancel() }
        zoomHUDDismissalTask?.cancel()
        if let registrationID = windowRegistrationID {
            Task { @MainActor in
                BrowserWindowCoordinator.shared.unregister(id: registrationID)
            }
        }
    }

    func newPage(url: URL? = nil) {
        _ = createPage(url: url, persist: true)
    }

    func openInternalPage(_ page: BrowserInternalPage) {
        if page.isSettings {
            if let existingSettingsPage = pages.open.first(where: { BrowserInternalPage.page(for: $0.url)?.isSettings == true }) {
                if BrowserInternalPage.page(for: existingSettingsPage.url) != page {
                    existingSettingsPage.load(page.url)
                }
                focusPage(id: existingSettingsPage.id)
                return
            }
        }
        if let existing = pages.open.first(where: { BrowserInternalPage.page(for: $0.url) == page }) {
            focusPage(id: existing.id)
            return
        }
        _ = createPage(
            url: page.url,
            persist: true,
            parentPageID: focusedPageID
        )
    }

    func closeInternalPage(_ page: BrowserInternalPage) {
        if let focusedPage, BrowserInternalPage.page(for: focusedPage.url) == page {
            closePage(id: focusedPage.id)
            return
        }
        if let existing = pages.open.first(where: { BrowserInternalPage.page(for: $0.url) == page }) {
            closePage(id: existing.id)
        }
    }

    func openExternalURL(_ url: URL) {
        guard BrowserNavigation.isAllowedExternalURL(url) else {
            return
        }

        newPage(url: url)
    }

    private func promptToOpenExternalApplication(_ url: URL, from tab: BrowserPage, sourceURL: URL?) {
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
            pageID: tab.id,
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
    private func createPage(
        url: URL?,
        persist: Bool,
        parentPageID: BrowserPage.ID? = nil
    ) -> BrowserPage {
        let sourcePageID = focusedPageID
        let tab = makePage(url: url)
        historyCursorByPageID[tab.id] = BrowserHistoryCursor(journeyID: UUID())
        if let parentPageID,
           pages.open.contains(where: { $0.id == parentPageID }) {
            pages.parents[tab.id] = parentPageID
        }
        pages.insert(tab, source: sourcePageID, graph: behavior)
        focusedPageID = tab.id

        if persist {
            persistSession()
        }

        if let url {
            load(url, in: tab)
        }

        return tab
    }

    func closePage(id: BrowserPage.ID) {
        guard let index = pages.open.firstIndex(where: { $0.id == id }) else {
            return
        }

        let closingPage = pages.open[index]
        cancelDialogs(forPage: id)
        pageContentRuntime.cancel(pageID: id)
        hidePageContentOverlays(pageID: id)
        let graph = behavior
        let next = pages.successor(after: index, graph: graph)
        if pages.decision("page.remember", for: closingPage, graph: graph) == "allow" {
            rememberClosedPage(closingPage, position: index)
        }
        closingPage.prepareForClose()

        let wasSelected = focusedPageID == id
        _ = pages.forget(id)
        mountRequestedPageIDs.remove(id)
        mountedPageIDs.remove(id)
        pendingPageLoads.removeValue(forKey: id)
        historyCursorByPageID.removeValue(forKey: id)
        historyURLByPageID.removeValue(forKey: id)
        historyRecordTasksByPageID.removeValue(forKey: id)?.cancel()
        historyCursorSourceByPageID.removeValue(forKey: id)

        pages.open.remove(at: index)

        if wasSelected { focusedPageID = next }

        refreshElementFullscreenState()
        persistSession()
    }

    func closeFocusedPage() {
        guard let focusedPage else {
            return
        }

        closePage(id: focusedPage.id)
    }

    var recentlyClosed: [AnyJSON] {
        recentlyClosedPages.reversed().map { page in
            ["id": AnyJSON(page.id.uuidString), "url": AnyJSON(page.url?.absoluteString),
             "title": AnyJSON(page.title), "position": AnyJSON(page.position)]
        }
    }

    func restoreClosedPage(_ id: UUID) {
        guard let index = recentlyClosedPages.firstIndex(where: { $0.id == id }),
              !pages.open.contains(where: { $0.id == id }) else { return }
        let closedPage = recentlyClosedPages.remove(at: index)
        let tab = makePage(
            id: closedPage.id,
            title: closedPage.title,
            url: closedPage.url
        )
        historyCursorByPageID[tab.id] = BrowserHistoryCursor(journeyID: UUID())
        if let parentPageID = closedPage.parentPageID, pages.open.contains(where: { $0.id == parentPageID }) {
            pages.parents[tab.id] = parentPageID
        }

        let insertionIndex = min(closedPage.position, pages.open.count)
        pages.open.insert(tab, at: insertionIndex)
        focusedPageID = tab.id

        if let url = closedPage.url {
            load(url, in: tab)
        }

        persistSession()
    }

    private func resolvedPage(id: BrowserPage.ID?) -> BrowserPage? {
        guard let id else { return focusedPage }
        return pages.open.first { $0.id == id }
    }

    func copyActivePageLink(pageID: BrowserPage.ID? = nil) {
        guard let url = resolvedPage(id: pageID)?.currentURL else {
            return
        }

        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(url.absoluteString, forType: .string)
    }

    func focusPage(id: BrowserPage.ID) {
        guard pages.open.contains(where: { $0.id == id }) else {
            return
        }

        focusedPageID = id
        persistSession()
    }

    func movePage(id: UUID, before target: UUID?) {
        guard id != target, let index = pages.open.firstIndex(where: { $0.id == id }),
              target == nil || pages.open.contains(where: { $0.id == target }) else { return }
        let page = pages.open.remove(at: index)
        pages.open.insert(page, at: pages.open.firstIndex { $0.id == target } ?? pages.open.count)
        persistSession()
    }

    func navigateAddress(_ address: String, openSearchInNewPage: Bool = false) -> Bool {
        guard let destination = BrowserNavigation.resolve(address, searchEngine: searchEngine) else {
            return false
        }

        if let focusedPage, !(openSearchInNewPage && destination.isSearch) {
            load(destination.url, in: focusedPage)
        } else {
            newPage(url: destination.url)
        }

        return true
    }

    func openNewPage(from address: String) -> Bool {
        guard let url = BrowserNavigation.url(from: address, searchEngine: searchEngine) else {
            return false
        }

        newPage(url: url)
        return true
    }

    /// Saving a URL never changes the open pages, their order or their presentation.
    func saveBookmark(url: URL, title: String, favicon: NSImage? = nil) {
        guard BrowserNavigation.isAllowedExternalURL(url) else { return }
        if bookmarks.contains(where: { BrowserNavigation.isSameBookmarkPage($0.url, url) }) { return }
        let value = BrowserBookmark(id: UUID(), title: title, url: url, favicon: favicon)
        bookmarks.append(value)
        persistBookmark(value, position: bookmarks.count - 1)
        loadBookmarkFaviconIfNeeded(value)
    }

    func savePageBookmark(id: UUID) {
        guard let page = pages.open.first(where: { $0.id == id }), let url = page.currentURL else { return }
        saveBookmark(url: url, title: page.displayTitle, favicon: page.favicon)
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

    func shouldMountWebView(for tab: BrowserPage) -> Bool {
        if BrowserNavigation.isInternalPageURL(tab.url) {
            return false
        }

        return tab.url != nil || mountRequestedPageIDs.contains(tab.id) || mountedPageIDs.contains(tab.id)
    }

    func webViewDidMount(for pageID: BrowserPage.ID) {
        mountedPageIDs.insert(pageID)

        guard let tab = pages.open.first(where: { $0.id == pageID }) else {
            return
        }

        tab.setActiveForMediaPolling(tab.id == focusedPageID)
        tab.startMediaPlaybackMonitoring()

        if let url = pendingPageLoads.removeValue(forKey: pageID) {
            load(url, in: tab)
        }
    }

    private func syncPageMediaPolling() {
        for tab in pages.open {
            tab.setActiveForMediaPolling(tab.id == focusedPageID)
        }
    }

    func goBack(pageID: BrowserPage.ID? = nil) {
        resolvedPage(id: pageID)?.goBack()
    }

    func goForward(pageID: BrowserPage.ID? = nil) {
        resolvedPage(id: pageID)?.goForward()
    }

    func reloadOrStop(pageID: BrowserPage.ID? = nil) {
        resolvedPage(id: pageID)?.reloadOrStop()
    }

    func retryActivePageFailure(pageID: BrowserPage.ID? = nil) {
        resolvedPage(id: pageID)?.retryPageFailure()
    }

    func zoomInFocusedPage(pageID: BrowserPage.ID? = nil) {
        updateFocusedPageZoom(pageID: pageID) { tab in
            tab.zoomIn()
        }
    }

    func zoomOutFocusedPage(pageID: BrowserPage.ID? = nil) {
        updateFocusedPageZoom(pageID: pageID) { tab in
            tab.zoomOut()
        }
    }

    func resetFocusedPageZoom(pageID: BrowserPage.ID? = nil) {
        updateFocusedPageZoom(pageID: pageID) { tab in
            tab.resetZoom()
        }
    }

    func findInActivePage(_ query: String, backwards: Bool, pageID: BrowserPage.ID? = nil, completion: @escaping (Bool) -> Void) {
        guard let targetPage = resolvedPage(id: pageID) else {
            completion(false)
            return
        }

        targetPage.findInPage(query, backwards: backwards, completion: completion)
    }

    func clearActiveFindSelection(pageID: BrowserPage.ID? = nil) {
        resolvedPage(id: pageID)?.clearFindSelection()
        findQuery = ""
        findMatched = nil
    }

    /// Finds `query` in `pageID` (or the active page) and remembers it, so find next and previous can repeat it.
    func find(_ query: String, backwards: Bool = false, pageID: BrowserPage.ID? = nil) {
        findQuery = query
        guard !query.isEmpty else {
            findMatched = nil
            resolvedPage(id: pageID)?.clearFindSelection()
            return
        }
        findInActivePage(query, backwards: backwards, pageID: pageID) { [weak self] matched in
            guard self?.findQuery == query else { return }
            self?.findMatched = matched
        }
    }

    func findAgain(backwards: Bool, pageID: BrowserPage.ID? = nil) {
        find(findQuery, backwards: backwards, pageID: pageID)
    }

    /// Asks the find fields to take the keyboard.
    func focusFind() {
        findFocus += 1
    }

    // MARK: Address editing

    /// Starts typing an address: in `.navigate` mode for the page showing, or `.newPage` mode for a new tab.
    func beginAddress(_ mode: AddressEditing.Mode, text: String, owner: String? = nil, list: String? = nil) {
        clearSelection(address.list)
        address = AddressEditing(owner: owner, list: list, isEditing: true, mode: mode, text: text, focus: address.focus + 1, pageID: focusedPageID)
        clearSelection(address.list)
    }

    func typeAddress(_ text: String) {
        guard address.text != text || !address.isEditing || address.preview != nil else { return }
        if !address.isEditing { address.pageID = focusedPageID }
        address.isEditing = true
        address.text = text
        address.preview = nil
        clearSelection(address.list)
    }

    /// Shows `text` in the address field without changing what's typed, so lists that filter by the
    /// address keep their rows. Nil shows what's typed again. Typing carries on from the shown text.
    func previewAddress(_ text: String?) {
        guard address.isEditing, address.preview != text else { return }
        address.preview = text
    }

    func endAddress() {
        guard address.isEditing || !address.text.isEmpty else { return }
        clearSelection(address.list)
        address = AddressEditing(focus: address.focus)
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
    }

    /// Highlights row `rowID` of the list `list`, or clears highlight when `rowID` is nil.
    func selectListRow(_ list: String, _ rowID: String?) {
        if listSelection[list] != rowID { listSelection[list] = rowID }
    }

    private func clearSelection(_ list: String?) {
        if let list { selectListRow(list, nil) }
    }

    /// Gives the keyboard back to the page showing.
    func focusActivePage() {
        guard let webView = focusedPage?.webView, let window = webView.window else { return }
        window.makeFirstResponder(webView)
    }

    func toggleMutePage(id: BrowserPage.ID) {
        pages.open.first(where: { $0.id == id })?.toggleMuted()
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
              let tab = pages.open.first(where: { $0.webView === webView }) else {
            return
        }

        tab.receiveMediaState(body, frameInfo: frameInfo)
    }

    func receivePageEventMessage(_ body: Any, webView: BrowserWebView?, frameInfo: WKFrameInfo, world: String?) {
        guard let webView,
              let tab = pages.open.first(where: { $0.webView === webView }),
              let rawJSON = body as? String else {
            return
        }

        receivePageEventJSON(rawJSON, tab: tab, frameInfo: frameInfo, world: world)
    }

    private func receivePageEventJSON(_ rawJSON: String, tab: BrowserPage, frameInfo: WKFrameInfo?, world: String?) {
        guard let data = rawJSON.data(using: .utf8),
              let parsed = try? JSONDecoder().decode(AnyJSON.self, from: data),
              let component = parsed["component"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines),
              !component.isEmpty, world == BrowserWebView.componentWorld(component).name,
              componentPageScripts.contains(where: { $0.component == component && $0.isRunnable }),
              let name = parsed["name"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines),
              !name.isEmpty else {
            return
        }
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
            "pageId": AnyJSON(tab.id.uuidString),
            "isFocusedPage": AnyJSON(tab.id == focusedPageID),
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

    /// History may not have a visible UI. An on-demand reader must still see
    /// the current native records, including recent visits made while hidden.
    func prepareHistorySnapshot() async {
        let generation = profileGeneration
        for record in historyRecordTasksByPageID.values { await record.value }
        guard generation == profileGeneration else { return }
        if isHistoryDirty || historyVisits.isEmpty { refreshHistoryEntries() }
        await historyRefreshTask?.value
        if isHistoryDirty && generation == profileGeneration {
            refreshHistoryEntries()
            await historyRefreshTask?.value
        }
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
            let snapshot = await persistence.loadHistorySnapshot(limit: limit)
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
            await persistence.saveSetting(key: "bezelStyle", value: resolvedStyle.rawValue)
        }
    }

    func setSearchEngine(_ engine: BrowserSearchEngine) {
        guard searchEngine != engine else {
            return
        }

        searchEngine = engine
        Task { [persistence] in
            await persistence.saveSetting(key: "searchEngine", value: engine.rawValue)
        }
    }

    // MARK: - Component Page Scripts & Evaluation

    /// Opens `url` in a new tab for `kernel.browser`, leaving the current tab active when `background` is set.
    func openKernelPage(url: URL, background: Bool) -> BrowserPage {
        guard background, let source = focusedPageID else {
            return createPage(url: url, persist: true, parentPageID: focusedPageID)
        }
        let tab = makePage(url: url)
        insertChildPage(tab, after: source)
        loadKernelURL(url, in: tab)
        persistSession()
        return tab
    }

    /// Loads `url` in `tab` for `kernel.browser`. Only the active tab's WebView is on screen, so a
    /// background tab loads offscreen instead of waiting to be shown; an agent can then read it.
    func loadKernelURL(_ url: URL, in tab: BrowserPage) {
        guard tab.id != focusedPageID, BrowserNavigation.isAllowedNavigationURL(url) else {
            load(url, in: tab)
            return
        }
        pendingPageLoads.removeValue(forKey: tab.id)
        tab.load(url)
        persistSession()
    }

    /// Starts the load a restored background tab is waiting to make until it's shown. False if it has none.
    func startDeferredKernelLoad(for tab: BrowserPage) -> Bool {
        guard let url = pendingPageLoads.removeValue(forKey: tab.id) else { return false }
        tab.load(url)
        return true
    }

    func updateComponentPageScripts(_ scripts: [ComponentPageScript]) {
        guard scripts != componentPageScripts else { return }
        let previous = Set(componentPageScripts.map(\.component))
        componentPageScripts = scripts
        applyPageScriptsToOpenPages(removing: previous)
    }

    func evaluatePageJavaScript(_ code: String, pageID: BrowserPage.ID? = nil) {
        let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let targetPage = pageID.flatMap { id in pages.open.first { $0.id == id } } ?? focusedPage
        guard let targetPage, BrowserInternalPage.page(for: targetPage.url) == nil else {
            return
        }
        targetPage.evaluatePageJavaScript(trimmed)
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
            await persistence.saveSetting(key: k, value: value)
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
            let loaded = await persistence.loadLoginCredentials()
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
        Task { @MainActor [weak self, persistence] in
            let failure = await persistence.saveLoginCredential(
                record, password: password, replacing: staleIDs
            )
            guard let self, self.profileGeneration == generation else { return }
            if let failure {
                self.passwordLastError = "Couldn't save the password: \(failure)"
                self.passwordsRevision &+= 1
            }
            let refreshed = await persistence.loadLoginCredentials()
            guard self.profileGeneration == generation else { return }
            self.loginCredentials = refreshed
            self.passwordsRevision &+= 1
        }
    }

    /// The saved password for a login, read from the database.
    func loginPassword(id: UUID) async -> String? {
        let generation = profileGeneration
        let password = await persistence.loginPassword(id: id)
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
            await persistence.markLoginCredentialUsed(id: id)
        }
    }

    func fillLoginCredential(id: UUID) {
        guard let credential = loginCredentials.first(where: { $0.id == id }) else {
            return
        }
        guard let tab = focusedPage,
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
            _ = await persistence.deleteLoginCredential(id: id)
            guard let self, self.profileGeneration == generation else { return }
            let refreshed = await persistence.loadLoginCredentials()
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
        bookmarks = storedBookmarks.map { stored in
            BrowserBookmark(
                id: stored.id,
                title: stored.title,
                url: stored.url,
                favicon: existingFavicons[stored.id]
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
        guard let window = focusedPage?.webView.window, window.attachedSheet == nil else { return }
        let title = "Allow \(originKey) to use your \(kind.rawValue)?"
        ask(kind: .mediaPermission, title: title, message: "You can turn it off again from the same place.",
            icon: kind == .camera ? "video" : "mic", source: originKey,
            actions: [BrowserNoticeAction(id: "deny", label: "Cancel"), BrowserNoticeAction(id: "allow", label: "Allow", primary: true)],
            pageID: focusedPage?.id,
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
        pageID: BrowserPage.ID?,
        fallback: () -> Void,
        answer: @escaping (String?, [String: String]) -> Void
    ) -> BrowserToast.ID? {
        guard hasNoticesAddon else {
            fallback()
            return nil
        }
        let id = UUID()
        pendingDialogs[id] = PendingDialog(pageID: pageID, answer: answer)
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

    private func cancelDialogs(forPage pageID: BrowserPage.ID) {
        for (id, pending) in pendingDialogs where pending.pageID == pageID {
            answerDialog(id: id, actionID: nil)
        }
    }

    private func cancelAllDialogs() {
        for id in Array(pendingDialogs.keys) { answerDialog(id: id, actionID: nil) }
    }

    /// Asks for a site's username and password with a sign-in card. False when there's no notification
    /// list to show it, so WebKit handles the request itself.
    private func askForLogin(_ challenge: URLAuthenticationChallenge, in tab: BrowserPage,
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
            pageID: tab.id,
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
        configuration.userContentController.removeScriptMessageHandler(forName: "browserMedia")
        configuration.userContentController.add(
            BrowserMediaScriptMessageHandler(browser: self),
            name: "browserMedia"
        )

        let newWebView = BrowserWebView(frame: .zero, configuration: configuration)

        let newPage = makePage(webView: newWebView)
        insertChildPage(newPage, after: tab(for: webView)?.id)
        focusedPageID = newPage.id
        requestMount(for: newPage.id)
        persistSession()

        return newWebView
    }

    /// Synchronous disposition rules keep clicks out of the async script queue.
    func routeLink(_ request: URLRequest, from source: BrowserPage, flags: NSEvent.ModifierFlags) -> Bool {
        guard pages.open.contains(where: { $0 === source }), let url = request.url,
              BrowserNavigation.isAllowedExternalURL(url) else { return false }
        let keys = [(NSEvent.ModifierFlags.command, "cmd"), (.shift, "shift"), (.option, "opt"), (.control, "ctrl")]
            .compactMap { flags.contains($0.0) ? $0.1 : nil }
        let key = keys.isEmpty ? "click" : keys.joined(separator: "+")
        let graph = behavior
        let route = graph.decide("link.route", url: url, workspace: pages.workspace, tags: pages.tags(for: source.id, graph: graph),
                                 focused: source.id == focusedPageID, gesture: key,
                                 crossOrigin: source.url.flatMap(BrowserNavigation.originKey(for:)) != BrowserNavigation.originKey(for: url))
        let action = route.flatMap(LinkDestination.init(rawValue:)) ?? pages.links[key] ?? (flags.contains(.command) ? .background : .source)
        switch action {
        case .source: return false
        case .adjacent:
            guard pages.visible.contains(source.id),
                  let target = pages.adjacent ?? pages.visible.first(where: { $0 != source.id }),
                  target != source.id, pages.visible.contains(target),
                  let tab = openWebPages.first(where: { $0.id == target }) else { return false }
            pendingPageLoads.removeValue(forKey: target)
            tab.load(request)
        case .background, .foreground:
            let child = makePage(url: url)
            insertChildPage(child, after: source.id)
            if action == .foreground { focusedPageID = child.id }
            child.load(request)
        }
        persistSession()
        return true
    }

    private func insertChildPage(_ newPage: BrowserPage, after sourcePageID: BrowserPage.ID?) {
        if let sourcePageID {
            historyCursorSourceByPageID[newPage.id] = sourcePageID
            pages.parents[newPage.id] = sourcePageID
        } else {
            historyCursorByPageID[newPage.id] = BrowserHistoryCursor(journeyID: UUID())
        }
        pages.insert(newPage, source: sourcePageID, graph: behavior)
    }

    func webViewDidClose(_ webView: WKWebView) {
        guard let tab = tab(for: webView) else {
            return
        }

        closePage(id: tab.id)
    }

    func webView(
        _ webView: WKWebView,
        runJavaScriptAlertPanelWithMessage message: String,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping @MainActor @Sendable () -> Void
    ) {
        let title = dialogTitle(for: frame)
        ask(title: "\(title) says", message: message, icon: "exclamationmark.bubble", source: title,
            actions: [BrowserNoticeAction(id: "ok", label: "OK", primary: true)], pageID: tab(for: webView)?.id,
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
            pageID: tab(for: webView)?.id,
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
            pageID: tab(for: webView)?.id,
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
            _ = LayoutStore.shared
            let startupData = await persistence.loadStartupData(
                sessionID: sessionID,
                liveDownloadIDs: liveDownloadIDs,
                liveSessionIDs: liveSessionIDs
            )
            await LayoutStore.shared.waitForDefinitions()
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
        applyStoredBrowserState(bookmarks: startupData.bookmarks, session: startupData.session, presentation: startupData.presentation)
        if let presentation = startupData.presentation, behavior.choices["session.restore"] != nil { pages.restore(presentation) }

        isApplyingStoredState = false
        hasLoadedStartupData = true
    }

    private func applyStoredBrowserState(bookmarks storedBookmarks: [StoredBrowserBookmark], session: StoredBrowserSession?, presentation: AnyJSON? = nil) {
        isApplyingStoredState = true
        resetStoredBrowserState()
        bookmarks = storedBookmarks.map { storedBookmark in
            BrowserBookmark(
                id: storedBookmark.id,
                title: storedBookmark.title,
                url: storedBookmark.url,
                favicon: nil
            )
        }
        bookmarks.forEach(loadBookmarkFaviconIfNeeded)
        restoreSession(session, presentation: presentation)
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
            applyPageScriptsToOpenPages()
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

    private func restoreSession(_ session: StoredBrowserSession?, presentation: AnyJSON?) {
        guard let session, !session.pages.isEmpty || session.focusedPageID != nil else {
            pages.open = []
            focusedPageID = nil
            _ = createPage(url: nil, persist: false)
            return
        }

        let graph = behavior
        var decodedFaviconsByOrigin: [String: NSImage] = [:]
        let workspace = presentation?["workspace"]?.string
        let channels = graph.channels
        let restoredPages = session.pages.filter { stored in
            let selected = stored.id == session.focusedPageID
            let tags = Set(channels.compactMap { channel, source in
                presentation?["metadata"]?[source]?[stored.id.uuidString] != nil ? channel : nil
            })
            return graph.decide("session.restore", url: stored.url, workspace: workspace, tags: tags, focused: selected) == "allow"
        }
            .sorted { $0.position < $1.position }
            .map { storedPage -> BrowserPage in
                let favicon: NSImage?
                if let origin = storedPage.url.flatMap(BrowserNavigation.originKey(for:)),
                   let cached = decodedFaviconsByOrigin[origin] {
                    favicon = cached
                } else if let data = storedPage.faviconData, let image = NSImage(data: data) {
                    if let origin = storedPage.url.flatMap(BrowserNavigation.originKey(for:)) {
                        decodedFaviconsByOrigin[origin] = image
                    }
                    favicon = image
                } else {
                    favicon = nil
                }
                let tab = makePage(
                    id: storedPage.id,
                    title: storedPage.title,
                    url: storedPage.url,
                    favicon: favicon
                )
                historyCursorByPageID[tab.id] = BrowserHistoryCursor(journeyID: UUID())
                if let url = storedPage.url {
                    pendingPageLoads[tab.id] = url
                }
                return tab
            }

        pages.open = restoredPages
        switch graph.decide("session.focus", workspace: workspace) {
        case "first": focusedPageID = restoredPages.first?.id
        case "last": focusedPageID = restoredPages.last?.id
        default: focusedPageID = restoredPages.contains { $0.id == session.focusedPageID } ? session.focusedPageID : restoredPages.first?.id
        }
        if pages.open.isEmpty {
            _ = createPage(url: nil, persist: false)
        }
    }

    private func resetStoredBrowserState() {
        bookmarkFaviconTasks.values.forEach { $0.cancel() }
        bookmarkFaviconTasks.removeAll()
        mountedPageIDs.removeAll()
        pendingPageLoads.removeAll()
        mountRequestedPageIDs = []
        historyCursorByPageID.removeAll()
        historyURLByPageID.removeAll()
        historyRecordTasksByPageID.values.forEach { $0.cancel() }
        historyRecordTasksByPageID.removeAll()
        historyCursorSourceByPageID.removeAll()
        pages.parents.removeAll()
        recentlyClosedPages.removeAll()
        pages.open = []
        bookmarks = []
        focusedPageID = nil
        isElementFullscreenActive = false
    }

    private func makePage(
        id: BrowserPage.ID = UUID(),
        webView: BrowserWebView? = nil,
        title: String = "New Tab",
        url: URL? = nil,
        favicon: NSImage? = nil
    ) -> BrowserPage {
        let resolvedWebView: BrowserWebView
        if let webView {
            resolvedWebView = webView
            BrowserWebView.configureWorlds(webView.configuration.userContentController, scripts: componentPageScripts,
                                           handler: BrowserPageEventScriptMessageHandler(browser: self))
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

        let tab = BrowserPage(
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
        tab.onLink = { [weak self] source, request, flags in
            self?.routeLink(request, from: source, flags: flags) ?? false
        }
        tab.onExternalApplicationNavigationRequest = { [weak self] tab, url, sourceURL in
            self?.promptToOpenExternalApplication(url, from: tab, sourceURL: sourceURL)
        }
        tab.onLoginRequest = { [weak self] tab, challenge, answer in
            self?.askForLogin(challenge, in: tab, answer: answer) ?? false
        }
        tab.onNavigationDidCommit = { [weak self] tab in
            if tab.id == self?.focusedPageID { self?.activePageCommits &+= 1 }
            self?.pageContentRuntime.cancelPasskeys(pageID: tab.id)
            self?.hidePageContentOverlays(pageID: tab.id)
            self?.pageContentRuntime.forgetFrames(pageID: tab.id)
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

    func applyPageScriptsToOpenPages(removing previous: Set<String> = []) {
        let builtIn = PageContentScripts.userScripts(for: pageContentSettings)
        let previousDetectors = registeredDetectorWorlds
        let activeDetectors = Set(PageContentScripts.Detector.activeWorlds.map(\.rawValue))
        registeredDetectorWorlds = activeDetectors
        for tab in pages.open {
            BrowserWebView.configureDetectorWorlds(tab.webView.configuration.userContentController,
                                                   handler: PageContentMessageHandler(browser: self),
                                                   previous: previousDetectors)
            BrowserWebView.configureWorlds(tab.webView.configuration.userContentController, scripts: componentPageScripts,
                                           handler: BrowserPageEventScriptMessageHandler(browser: self), previous: previous)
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
            await persistence.saveDownload(item)
        }
    }

    private func persistMediaPermissionDecision(originKey: String, kind: BrowserMediaDeviceKind, isAllowed: Bool) {
        Task { [persistence] in
            await persistence.saveMediaPermissionDecision(
                origin: originKey,
                deviceKind: kind.rawValue,
                isAllowed: isAllowed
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

    private func load(_ url: URL, in tab: BrowserPage) {
        guard BrowserNavigation.isAllowedNavigationURL(url) else {
            return
        }

        let isHosted = tab.webView.superview != nil
        guard mountedPageIDs.contains(tab.id) || isHosted else {
            tab.prepareDeferredLoad(url)
            pendingPageLoads[tab.id] = url
            requestMount(for: tab.id)
            persistSession()
            return
        }

        tab.load(url)
    }

    private func requestMount(for pageID: BrowserPage.ID) {
        var pageIDs = mountRequestedPageIDs
        pageIDs.insert(pageID)
        mountRequestedPageIDs = pageIDs
    }

    private func tabStateDidChange(_: BrowserPage) {
        tabStateRevision += 1
        persistSession()
    }

    private func updateFocusedPageZoom(pageID: BrowserPage.ID? = nil, _ update: (BrowserPage) -> Void) {
        guard let targetPage = resolvedPage(id: pageID) else {
            return
        }

        let previousZoom = targetPage.pageZoom
        update(targetPage)

        guard targetPage.pageZoom != previousZoom else {
            return
        }

        showZoomHUD(for: targetPage)
    }

    private func showZoomHUD(for tab: BrowserPage) {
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

    private func tabNavigationDidFinish(_ tab: BrowserPage) {
        persistSession()
        refreshHistoryMetadataIfNeeded()
    }

    private func tabURLDidChange(_ tab: BrowserPage, url: URL) {
        persistSession()

        let urlString = url.absoluteString
        if historyURLByPageID[tab.id] == urlString {
            return
        }

        let title = tab.displayTitle
        let pageID = tab.id
        historyURLByPageID[pageID] = urlString
        guard pages.decision("history.record", for: tab, graph: behavior) == "allow" else { return }
        enqueueHistoryRecord(pageID: pageID, url: url, title: title)
    }

    private func refreshHistoryMetadataIfNeeded() {
        isHistoryDirty = true
        if isHistoryVisible || address.isEditing {
            refreshHistoryEntries()
        }
    }

    private func enqueueHistoryRecord(
        pageID: BrowserPage.ID,
        url: URL,
        title: String
    ) {
        let previousTask = historyRecordTasksByPageID[pageID]
        let generation = profileGeneration
        let task = Task { [weak self, persistence] in
            await previousTask?.value
            guard !Task.isCancelled else {
                return
            }

            let sourceTask = await MainActor.run { () -> Task<Void, Never>? in
                guard let self,
                      self.profileGeneration == generation,
                      let sourcePageID = self.historyCursorSourceByPageID[pageID] else {
                    return nil
                }

                return self.historyRecordTasksByPageID[sourcePageID]
            }
            await sourceTask?.value
            guard !Task.isCancelled else {
                return
            }

            let treeRelationship = await MainActor.run { () -> BrowserPendingHistoryRelationship? in
                guard let self, self.profileGeneration == generation else { return nil }
                self.adoptPendingHistoryCursorSource(for: pageID)
                return self.historyTreeRelationship(for: pageID, url: url)
            }

            guard let treeRelationship else {
                await MainActor.run {
                    guard let self, self.profileGeneration == generation else { return }
                    self.refreshHistoryMetadataIfNeeded()
                }
                return
            }

            let visitID = await persistence.recordHistoryVisit(
                url: url,
                title: title,
                pageID: pageID,
                journeyID: treeRelationship.journeyID,
                parentVisitID: treeRelationship.parentVisitID
            )

            await MainActor.run {
                guard let self, self.profileGeneration == generation else { return }
                if let visitID {
                    self.recordHistoryTreeVisit(visitID, for: pageID, url: url, relationship: treeRelationship)
                }
                self.refreshHistoryMetadataIfNeeded()
            }
        }
        historyRecordTasksByPageID[pageID] = task
    }

    private func historyTreeRelationship(
        for pageID: BrowserPage.ID,
        url: URL
    ) -> BrowserPendingHistoryRelationship? {
        var cursor = historyCursorByPageID[pageID] ?? BrowserHistoryCursor(journeyID: UUID())
        defer {
            historyCursorByPageID[pageID] = cursor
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

    private func adoptPendingHistoryCursorSource(for pageID: BrowserPage.ID) {
        guard let sourcePageID = historyCursorSourceByPageID.removeValue(forKey: pageID) else {
            return
        }

        if let sourceCursor = historyCursorByPageID[sourcePageID] {
            historyCursorByPageID[pageID] = sourceCursor.cursorForChildPage()
        } else {
            historyCursorByPageID[pageID] = BrowserHistoryCursor(journeyID: UUID())
        }
    }

    private func recordHistoryTreeVisit(
        _ visitID: Int64,
        for pageID: BrowserPage.ID,
        url: URL,
        relationship: BrowserPendingHistoryRelationship
    ) {
        var cursor = historyCursorByPageID[pageID] ?? BrowserHistoryCursor(journeyID: relationship.journeyID)
        cursor.journeyID = relationship.journeyID
        cursor.append(visitID, url: url)
        historyCursorByPageID[pageID] = cursor
        historyURLByPageID[pageID] = url.absoluteString
    }

    private func refreshElementFullscreenState() {
        isElementFullscreenActive = focusedPage?.isElementFullscreenActive == true
    }

    func persistSession() {
        guard capturesSession, leavingProfile == nil, !isApplyingStoredState else { return }
        let generation = profileGeneration
        let sessionID = windowSessionID
        sessionPersistenceTask?.cancel()
        sessionPersistenceTask = Task { [weak self, persistence] in
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled, let self, self.profileGeneration == generation,
                  self.windowSessionID == sessionID, self.capturesSession, self.leavingProfile == nil else { return }
            await persistence.saveSession(self.sessionSnapshot(), sessionID: sessionID)
        }
    }

    func flushSession() async {
        guard capturesSession, leavingProfile == nil else { return }
        sessionPersistenceTask?.cancel()
        let store = persistence
        await store.saveSession(sessionSnapshot(), sessionID: windowSessionID)
    }

    func sessionSnapshot() -> WindowSnapshot {
        let graph = behavior
        let saved = pages.open.filter { pages.decision("session.capture", for: $0, graph: graph) == "allow" }
        let focused = saved.contains { $0.id == focusedPageID } ? focusedPageID : saved.first?.id
        let items = saved.enumerated().map { position, page in
            BrowserPageSnapshot(id: page.id, position: position, title: page.displayTitle,
                               url: pendingPageLoads[page.id] ?? page.url)
        }
        var captured = pages
        captured.open = saved
        captured.restore(pages.snapshot)
        return WindowSnapshot(pages: items, focused: focused, presentation: captured.snapshot)
    }

    private func tabFaviconDidLoad(_ tab: BrowserPage, favicon: NSImage) {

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
            await persistence.saveFavicon(
                origin: origin,
                pageURL: pageURL,
                imageData: imageData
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
            await persistence.saveBookmark(storedBookmark)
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
                pageID: nil, fallback: {},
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

        let window = focusedPage?.webView.window ?? NSApp.keyWindow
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

        loadBookmarkFaviconIfNeeded(bookmark)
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

    func removeBookmark(id: UUID) {
        guard bookmarks.contains(where: { $0.id == id }) else { return }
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
            await persistence.deleteBookmarkAndReindex(id: id, remainingBookmarks: remainingBookmarks)
        }
    }

    private func rememberClosedPage(_ tab: BrowserPage, position: Int) {
        recentlyClosedPages.append(RecentlyClosedPage(
            id: tab.id,
            title: tab.title,
            url: pendingPageLoads[tab.id] ?? tab.currentURL,
            position: position,
            parentPageID: pages.parents[tab.id]
        ))

        if recentlyClosedPages.count > Self.recentlyClosedPageLimit {
            recentlyClosedPages.removeFirst(recentlyClosedPages.count - Self.recentlyClosedPageLimit)
        }
    }

    private func loadBookmarkFaviconIfNeeded(_ bookmark: BrowserBookmark) {
        guard bookmark.favicon == nil, bookmarkFaviconTasks[bookmark.id] == nil else {
            return
        }

        let bookmarkID = bookmark.id
        let pageURL = bookmark.url
        bookmarkFaviconTasks[bookmarkID] = Task { [weak self] in
            let image = await BrowserPage.fetchFavicon(for: pageURL, webView: nil)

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

    func tab(for webView: WKWebView) -> BrowserPage? {
        pages.open.first { $0.webView === webView }
    }

    private var activeOriginKey: String? {
        guard let url = focusedPage?.currentURL else {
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

private struct RecentlyClosedPage {
    // Store only restoration details so closing a tab can release its web view.
    let id: BrowserPage.ID
    let title: String
    let url: URL?
    let position: Int
    let parentPageID: BrowserPage.ID?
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

    func cursorForChildPage() -> BrowserHistoryCursor {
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

/// A single keyboard focus, bound to one field and its own list of results.
struct AddressEditing: Equatable, Sendable {
    enum Mode: String, Sendable {
        /// Changes the address of the page showing.
        case navigate
        /// Opens what's typed in a new tab.
        case newPage = "new"
    }

    var owner: String?
    var list: String?
    var isEditing = false
    var mode: Mode = .navigate
    /// What's typed. Lists that filter by the address read this.
    var text = ""
    /// Text an add-on shows in the field instead of what's typed, like the row the arrow keys are on.
    var preview: String?
    /// Counts up each time editing starts, so the field showing it takes the keyboard.
    var focus = 0
    /// The tab that was active when editing started.
    var pageID: UUID?

    /// What the address field shows.
    var shown: String { preview ?? text }
}
