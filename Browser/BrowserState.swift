import AppKit
import Darwin
import Foundation
import Security
import SwiftUI
import WebKit

@MainActor
final class BrowserState: NSObject, ObservableObject, WKUIDelegate, WKDownloadDelegate {
    private static let consoleMessageLimit = 500
    private static let recentlyClosedTabLimit = 20
    private static let pendingAutofillUsernameLifetime: TimeInterval = 10 * 60
    private static let userScriptFileMigrationSettingKey = "userScriptFileMigrationCompleted"
    private static let passwordAutofillSettingKey = "passwordAutofillEnabled"
    private static let passwordSavePromptSettingKey = "passwordSavePromptEnabled"
    private static let downloadQuarantineRemovalSettingKey = "downloadQuarantineRemovalEnabled"
    private static let quarantineAttributeName = "com.apple.quarantine"

    @Published private(set) var tabs: [BrowserTab] = []
    @Published private(set) var bookmarks: [BrowserBookmark] = []
    @Published private(set) var historyVisits: [BrowserHistoryVisit] = []
    @Published private(set) var historyJourneys: [BrowserHistoryJourney] = []
    @Published private(set) var autocompleteSites: [BrowserAutocompleteSite] = []
    @Published private(set) var autocompletePages: [BrowserAutocompletePage] = []
    @Published private(set) var downloads: [BrowserDownload] = []
    @Published private(set) var consoleMessages: [BrowserConsoleMessage] = []
    @Published private(set) var toasts: [BrowserToast] = []
    @Published private(set) var loginCredentials: [StoredLoginCredential] = []
    @Published private(set) var zoomHUD: BrowserZoomHUD?
    @Published var selectedTabID: BrowserTab.ID? {
        didSet {
            refreshElementFullscreenState()
        }
    }
    @Published private(set) var hasLoadedStartupData = false
    @Published private(set) var bezelStyle: BrowserBezelStyle = .defaultStyle
    @Published private(set) var searchEngine: BrowserSearchEngine = .google
    @Published private(set) var isPasswordAutofillEnabled = true
    @Published private(set) var isPasswordSavePromptEnabled = true
    @Published private(set) var isDownloadQuarantineRemovalEnabled = true
    @Published private(set) var userScripts: [BrowserUserScript] = []
    @Published private var mountRequestedTabIDs: Set<BrowserTab.ID> = []
    @Published private var tabStateRevision = 0
    @Published private var mediaPermissionDecisionsByOrigin: [String: [BrowserMediaDeviceKind: Bool]] = [:]
    @Published private(set) var isElementFullscreenActive = false
    /// What find in page last looked for, and whether it was on the page. Nil before a search.
    @Published private(set) var findQuery = ""
    @Published private(set) var findMatched: Bool?

    let sdk = AriaSDK()
    private(set) var historyRevision: UInt64 = 0
    private(set) var historyVisitFaviconsByID: [Int64: NSImage] = [:]
    private(set) var historyNodeFaviconsByID: [Int64: NSImage] = [:]

    private let persistence: BrowserPersistenceStore
    private let downloadDirectory: URL
    private let userScriptBridgeToken = UUID().uuidString
    private var startupLoadTask: Task<Void, Never>?
    private var historyRefreshTask: Task<Void, Never>?
    private var sessionPersistenceTask: Task<Void, Never>?
    private var userScriptWatcherTask: Task<Void, Never>?
    private var userScriptDirectorySignature: String?
    private var mountedTabIDs: Set<BrowserTab.ID> = []
    private var pendingTabLoads: [BrowserTab.ID: URL] = [:]
    private var bookmarkFaviconTasks: [BrowserBookmark.ID: Task<Void, Never>] = [:]
    private var activeDownloads: [BrowserDownload.ID: WKDownload] = [:]
    private var activeDownloadProgressObservations: [BrowserDownload.ID: [NSKeyValueObservation]] = [:]
    private var activeDownloadProgressSnapshots: [BrowserDownload.ID: (receivedBytes: Int64, date: Date)] = [:]
    private var downloadIDsByDownload: [ObjectIdentifier: BrowserDownload.ID] = [:]
    private var destinationDirectoriesByDownload: [ObjectIdentifier: URL] = [:]
    private var pendingDownloadRequests: [UUID: DownloadRequestLoader] = [:]
    private var downloadContexts: [BrowserDownload.ID: DownloadContext] = [:]
    private var reservedDownloadURLs: [ObjectIdentifier: URL] = [:]
    private var toastIDsByDownloadID: [BrowserDownload.ID: BrowserToast.ID] = [:]
    private var mediaPermissionRequests: [BrowserToast.ID: BrowserMediaPermissionRequest] = [:]
    private var externalApplicationPromptURLs: Set<String> = []
    private var credentialSaveRequests: [BrowserToast.ID: BrowserCredentialSaveRequest] = [:]
    private var pendingAutofillUsernames: [BrowserAutofillContext: PendingAutofillUsername] = [:]
    private var promptedAutofillFormKeys: Set<String> = []
    private var filledAutofillFormKeys: Set<String> = []
    private var toastDismissalTasks: [BrowserToast.ID: Task<Void, Never>] = [:]
    private var zoomHUDDismissalTask: Task<Void, Never>?
    private var recentlyClosedTabs: [RecentlyClosedTab] = []
    private var isApplyingStoredState = false
    private var historyCursorByTabID: [BrowserTab.ID: BrowserHistoryCursor] = [:]
    private var historyURLByTabID: [BrowserTab.ID: String] = [:]
    private var historyRecordTasksByTabID: [BrowserTab.ID: Task<Void, Never>] = [:]
    private var historyCursorSourceByTabID: [BrowserTab.ID: BrowserTab.ID] = [:]
    private var parentTabIDByTabID: [BrowserTab.ID: BrowserTab.ID] = [:]

    var activeTab: BrowserTab? {
        tabs.first { $0.id == selectedTabID }
    }

    var accentColorHex: String {
        BrowserAppearance.accentColorHex
    }

    var accentNSColor: NSColor {
        NSColor(hexString: accentColorHex) ?? NSColor.black
    }

    var accentColor: Color {
        Color(nsColor: accentNSColor)
    }

    var accentPrefersDarkForeground: Bool {
        accentNSColor.prefersDarkForeground
    }

    var visibleTabs: [BrowserTab] {
        tabs.filter { bookmarkID(owning: $0.id) == nil }
    }

    var sortedLoginCredentials: [StoredLoginCredential] {
        loginCredentials.sorted { left, right in
            let leftHost = left.displayHost.localizedCaseInsensitiveCompare(right.displayHost)
            if leftHost != .orderedSame {
                return leftHost == .orderedAscending
            }

            let leftUsername = left.displayUsername.localizedCaseInsensitiveCompare(right.displayUsername)
            if leftUsername != .orderedSame {
                return leftUsername == .orderedAscending
            }

            return left.updatedAt > right.updatedAt
        }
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

    var userScriptsDirectoryDisplayPath: String {
        let path = (try? BrowserUserScriptStore.directoryURL().path) ?? "Userscripts"
        let homePath = FileManager.default.homeDirectoryForCurrentUser.path

        if path.hasPrefix(homePath + "/") {
            return "~" + path.dropFirst(homePath.count)
        }

        return path
    }

    var userScriptSidebarItems: [BrowserUserScriptSidebarItem] {
        userScripts.compactMap(\.sidebarItem)
    }

    func openDownloadsFolder() {
        NSWorkspace.shared.activateFileViewerSelecting([downloadDirectory])
    }

    func copyDownloadsDirectoryPath() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(downloadDirectory.path, forType: .string)
    }

    override init() {
        downloadDirectory = Self.downloadsDirectory
        persistence = BrowserPersistenceStore()
        super.init()
        loadPersistedState()
    }

    deinit {
        startupLoadTask?.cancel()
        sessionPersistenceTask?.cancel()
        userScriptWatcherTask?.cancel()
        bookmarkFaviconTasks.values.forEach { $0.cancel() }
        historyRecordTasksByTabID.values.forEach { $0.cancel() }
        historyCursorSourceByTabID.removeAll()
        toastDismissalTasks.values.forEach { $0.cancel() }
        zoomHUDDismissalTask?.cancel()
    }

    func newTab(url: URL? = nil) {
        _ = createTab(url: url, persist: true)
    }

    func openInternalPage(_ page: BrowserInternalPage) {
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
        let sourceDescription = Self.externalApplicationSourceDescription(for: sourceURL ?? tab.webView.url ?? tab.url)
        let schemeDescription = url.scheme?.lowercased() ?? "external"

        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.icon = NSWorkspace.shared.icon(forFile: applicationURL.path)
        alert.messageText = "Open \(applicationName)?"
        alert.informativeText = "\(sourceDescription) wants to open a \(schemeDescription) link in \(applicationName)."
        alert.addButton(withTitle: "Open")
        alert.addButton(withTitle: "Cancel")

        runAlert(alert, attachedTo: tab.webView.window) { [weak self] response in
            self?.externalApplicationPromptURLs.remove(promptURLString)

            guard response == .alertFirstButtonReturn else {
                return
            }

            NSWorkspace.shared.open(url)
        }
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
        removePendingAutofillUsernames(for: tabs[index].webView)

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

        let tab = makeTab(id: closedTab.id, title: closedTab.title, url: closedTab.url)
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

    func copyActivePageLink() {
        guard let url = activeTab?.webView.url ?? activeTab?.url else {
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
              let url = tab.webView.url ?? tab.url,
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
              let url = tab.webView.url ?? tab.url,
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

    func isTabBookmarked(id: BrowserTab.ID) -> Bool {
        if bookmarkID(owning: id) != nil {
            return true
        }

        guard let tab = tabs.first(where: { $0.id == id }) else {
            return false
        }

        return isBookmarked(tab.webView.url ?? tab.url)
    }

    func isBookmarked(_ url: URL?) -> Bool {
        guard let url else {
            return false
        }

        return bookmark(for: url) != nil
    }

    func isBookmarkActive(id: BrowserBookmark.ID) -> Bool {
        guard let selectedTabID else {
            return false
        }

        return bookmarks.first(where: { $0.id == id })?.tabID == selectedTabID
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

        tab.startMediaPlaybackMonitoring()

        if let url = pendingTabLoads.removeValue(forKey: tabID) {
            load(url, in: tab)
        }
    }

    func goBack() {
        activeTab?.goBack()
    }

    func goForward() {
        activeTab?.goForward()
    }

    func reloadOrStop() {
        activeTab?.reloadOrStop()
    }

    func retryActivePageFailure() {
        activeTab?.retryPageFailure()
    }

    func zoomInActiveTab() {
        updateActiveTabZoom { tab in
            tab.zoomIn()
        }
    }

    func zoomOutActiveTab() {
        updateActiveTabZoom { tab in
            tab.zoomOut()
        }
    }

    func resetActiveTabZoom() {
        updateActiveTabZoom { tab in
            tab.resetZoom()
        }
    }

    func findInActivePage(_ query: String, backwards: Bool, completion: @escaping (Bool) -> Void) {
        guard let activeTab else {
            completion(false)
            return
        }

        activeTab.findInPage(query, backwards: backwards, completion: completion)
    }

    func clearActiveFindSelection() {
        activeTab?.clearFindSelection()
        findQuery = ""
        findMatched = nil
    }

    /// Finds `query` in the active page and remembers it, so find next and previous can repeat it.
    func find(_ query: String, backwards: Bool = false) {
        findQuery = query
        guard !query.isEmpty else {
            findMatched = nil
            activeTab?.clearFindSelection()
            return
        }
        findInActivePage(query, backwards: backwards) { [weak self] matched in
            guard self?.findQuery == query else { return }
            self?.findMatched = matched
        }
    }

    func findAgain(backwards: Bool) {
        find(findQuery, backwards: backwards)
    }

    func toggleMuteTab(id: BrowserTab.ID) {
        tabs.first(where: { $0.id == id })?.toggleMuted()
    }

    func clearConsoleMessages() {
        consoleMessages = []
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

    func receiveAutofillMessage(_ body: Any, webView: BrowserWebView?, frameInfo: WKFrameInfo) {
        guard let webView,
              let payload = body as? [String: Any],
              let messageType = payload["type"] as? String,
              let frameOrigin = Self.credentialOriginParts(for: frameInfo.request.url),
              let rawPayloadOrigin = payload["origin"] as? String,
              let payloadOriginURL = URL(string: rawPayloadOrigin),
              let payloadOrigin = Self.credentialOriginParts(for: payloadOriginURL),
              payloadOrigin.origin == frameOrigin.origin else {
            return
        }

        switch messageType {
        case "usernameSubmitted":
            handleAutofillUsernameSubmitted(payload, webView: webView, origin: frameOrigin)
        case "formDetected":
            handleAutofillFormDetected(payload, webView: webView, frameInfo: frameInfo, origin: frameOrigin)
        case "credentialsSubmitted":
            handleAutofillCredentialsSubmitted(payload, webView: webView, origin: frameOrigin)
        default:
            return
        }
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
        historyRefreshTask = Task { [weak self, persistence] in
            defer { self?.historyRefreshTask = nil }
            async let visits = persistence.loadHistoryVisits(limit: limit)
            async let treeNodes = persistence.loadHistoryTreeNodes(limit: limit)
            let loadedVisits = await visits
            let loadedNodes = await treeNodes
            self?.applyHistoryVisits(loadedVisits)
            self?.applyHistoryTreeNodes(loadedNodes)
        }
    }

    func refreshAutocompleteData(siteLimit: Int = 500, pageLimit: Int = 1000) {
        Task { [weak self, persistence] in
            async let sites = persistence.loadAutocompleteSites(limit: siteLimit)
            async let pages = persistence.loadAutocompletePages(limit: pageLimit)
            let loadedSites = await sites
            let loadedPages = await pages
            self?.applyAutocompleteSites(loadedSites)
            self?.applyAutocompletePages(loadedPages)
        }
    }

    func openHistoryURL(_ url: URL, inNewTab: Bool) {
        if inNewTab {
            newTab(url: url)
        } else if let activeTab {
            load(url, in: activeTab)
        } else {
            newTab(url: url)
        }
    }

    func copyHistoryURL(_ url: URL) {
        copyToPasteboard(url.absoluteString)
    }

    func allowMediaPermissionToast(id: BrowserToast.ID) {
        resolveMediaPermissionToast(id: id, decision: .grant)
    }

    func denyMediaPermissionToast(id: BrowserToast.ID) {
        resolveMediaPermissionToast(id: id, decision: .deny)
    }

    func confirmCredentialToast(id: BrowserToast.ID) {
        guard let request = credentialSaveRequests.removeValue(forKey: id) else {
            removeToast(id: id)
            return
        }

        removeToast(id: id)
        Task { [weak self, persistence] in
            do {
                if request.isUpdate {
                    do {
                        try BrowserCredentialKeychain.updatePassword(request.password, for: request.credential)
                    } catch BrowserCredentialKeychainError.unhandledStatus(let status) where status == errSecItemNotFound {
                        try BrowserCredentialKeychain.savePassword(request.password, for: request.credential)
                    }
                } else {
                    try BrowserCredentialKeychain.savePassword(request.password, for: request.credential)
                }
            } catch {
                self?.showCredentialStatusToast(
                    title: "Could Not Save Password",
                    message: "The password was not saved.",
                    status: .failure
                )
                return
            }

            let didSaveMetadata = await persistence.saveLoginCredential(request.credential)
            if !didSaveMetadata {
                if !request.isUpdate {
                    try? BrowserCredentialKeychain.deletePassword(for: request.credential)
                }
                self?.showCredentialStatusToast(
                    title: "Could Not Save Password",
                    message: "The password was not saved.",
                    status: .failure
                )
                return
            }

            self?.applySavedLoginCredential(request.credential)
            self?.showCredentialStatusToast(
                title: request.isUpdate ? "Password Updated" : "Password Saved",
                message: request.credential.displayHost,
                status: .success
            )
        }
    }

    func deleteLoginCredential(id: StoredLoginCredential.ID) {
        guard let credential = loginCredentials.first(where: { $0.id == id }) else {
            return
        }

        Task { [weak self, persistence] in
            do {
                try BrowserCredentialKeychain.deletePassword(for: credential)
            } catch {
                self?.showCredentialStatusToast(
                    title: "Could Not Delete Password",
                    message: credential.displayHost,
                    status: .failure
                )
                return
            }

            let didDeleteMetadata = await persistence.deleteLoginCredential(id: id)
            guard didDeleteMetadata else {
                self?.showCredentialStatusToast(
                    title: "Could Not Delete Password",
                    message: credential.displayHost,
                    status: .failure
                )
                return
            }

            self?.removeLoginCredential(id: id)
            self?.showCredentialStatusToast(
                title: "Password Deleted",
                message: credential.displayHost,
                status: .success
            )
        }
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

    func setPasswordAutofillEnabled(_ isEnabled: Bool) {
        guard isPasswordAutofillEnabled != isEnabled else {
            return
        }

        isPasswordAutofillEnabled = isEnabled
        Task { [persistence] in
            await persistence.saveSetting(key: Self.passwordAutofillSettingKey, value: isEnabled ? "true" : "false")
        }
    }

    func setPasswordSavePromptEnabled(_ isEnabled: Bool) {
        guard isPasswordSavePromptEnabled != isEnabled else {
            return
        }

        isPasswordSavePromptEnabled = isEnabled
        Task { [persistence] in
            await persistence.saveSetting(key: Self.passwordSavePromptSettingKey, value: isEnabled ? "true" : "false")
        }
    }

    func setDownloadQuarantineRemovalEnabled(_ isEnabled: Bool) {
        guard isDownloadQuarantineRemovalEnabled != isEnabled else {
            return
        }

        isDownloadQuarantineRemovalEnabled = isEnabled
        Task { [persistence] in
            await persistence.saveSetting(key: Self.downloadQuarantineRemovalSettingKey, value: isEnabled ? "true" : "false")
        }
    }

    func setUserScriptEnabled(id: BrowserUserScript.ID, isEnabled: Bool) {
        guard let script = userScripts.first(where: { $0.id == id }),
              script.isEnabled != isEnabled else {
            return
        }

        do {
            try BrowserUserScriptStore.setEnabled(isEnabled, for: script)
            reloadUserScriptsFromDisk(reloadPages: true)
        } catch {
            NSLog("Browser user script update failed: \(error.localizedDescription)")
        }
    }

    func openUserScriptsFolder() {
        do {
            _ = try BrowserUserScriptStore.loadScripts()
            NSWorkspace.shared.open(try BrowserUserScriptStore.directoryURL())
        } catch {
            NSLog("Browser userscripts folder open failed: \(error.localizedDescription)")
        }
    }

    func copyUserScriptsDirectoryPath() {
        guard let directoryURL = try? BrowserUserScriptStore.directoryURL() else {
            return
        }

        copyToPasteboard(directoryURL.path)
    }

    func revealUserScript(id: BrowserUserScript.ID) {
        guard let script = userScripts.first(where: { $0.id == id }) else {
            return
        }

        NSWorkspace.shared.activateFileViewerSelecting([script.fileURL])
    }

    func refreshUserScripts() {
        reloadUserScriptsFromDisk(reloadPages: true)
    }

    func performUserScriptSidebarAction(id: BrowserUserScript.ID) {
        guard userScripts.contains(where: { $0.id == id && $0.sidebarItem != nil }),
              let webView = activeTab?.webView,
              let eventNameData = try? JSONEncoder().encode(
                BrowserUserScript.sidebarActionEventName(bridgeToken: userScriptBridgeToken)
              ),
              let eventName = String(data: eventNameData, encoding: .utf8),
              let idData = try? JSONEncoder().encode(id),
              let scriptID = String(data: idData, encoding: .utf8) else {
            return
        }

        webView.evaluateJavaScript(
            "window.dispatchEvent(new CustomEvent(\(eventName), { detail: { id: \(scriptID) } }));",
            in: nil,
            in: .defaultClient,
            completionHandler: nil
        )
    }

    func receiveUserScriptMessage(
        _ body: Any,
        webView: BrowserWebView?,
        frameInfo: WKFrameInfo
    ) {
        guard let payload = body as? [String: Any],
              payload["action"] as? String == "download",
              payload["token"] as? String == userScriptBridgeToken,
              let scriptID = payload["scriptID"] as? String,
              userScripts.contains(where: { $0.id == scriptID && $0.isRunnable }),
              let webView,
              tabs.contains(where: { $0.webView === webView }),
              let rawURLs = payload["urls"] as? [String] else {
            return
        }

        var seenURLs: Set<String> = []
        let urls = rawURLs.prefix(500).compactMap { rawURL -> URL? in
            guard let url = URL(string: rawURL),
                  BrowserNavigation.isAllowedDownloadURL(url),
                  seenURLs.insert(url.absoluteString).inserted else {
                return nil
            }
            return url
        }
        guard !urls.isEmpty else {
            return
        }

        let destinationDirectory = (payload["folderName"] as? String)
            .flatMap(createUniqueDownloadDirectory)

        startUserScriptDownloads(
            urls,
            in: webView,
            referringURL: frameInfo.request.url ?? webView.url,
            destinationDirectory: destinationDirectory
        )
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
        let alert = NSAlert()
        alert.messageText = "Allow \(originKey) to use your \(kind.rawValue)?"
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Allow")
        runAlert(alert, attachedTo: window) { [weak self] response in
            guard response == .alertSecondButtonReturn, self?.activeOriginKey == originKey else { return }
            self?.setMediaPermissionDecision(true, for: [kind], originKey: originKey)
        }
    }

    func dismissToast(id: BrowserToast.ID) {
        if mediaPermissionRequests[id] != nil {
            resolveMediaPermissionToast(id: id, decision: .deny)
            return
        }

        credentialSaveRequests.removeValue(forKey: id)
        removeToast(id: id)
    }

    func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        configuration.userContentController.removeScriptMessageHandler(forName: "browserConsole")
        configuration.userContentController.removeScriptMessageHandler(forName: "browserAutofill", contentWorld: .defaultClient)
        configuration.userContentController.removeScriptMessageHandler(forName: "browserMedia")
        configuration.userContentController.removeScriptMessageHandler(forName: "browserUserScript", contentWorld: .defaultClient)
        configuration.userContentController.add(
            BrowserAutofillScriptMessageHandler(browser: self),
            contentWorld: .defaultClient,
            name: "browserAutofill"
        )
        configuration.userContentController.add(
            BrowserMediaScriptMessageHandler(browser: self),
            name: "browserMedia"
        )
        configuration.userContentController.add(
            BrowserUserScriptMessageHandler(browser: self),
            contentWorld: .defaultClient,
            name: "browserUserScript"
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
        let alert = NSAlert()
        alert.messageText = dialogTitle(for: frame)
        alert.informativeText = message
        alert.addButton(withTitle: "OK")

        runAlert(alert, attachedTo: webView.window) { _ in
            completionHandler()
        }
    }

    func webView(
        _ webView: WKWebView,
        runJavaScriptConfirmPanelWithMessage message: String,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping @MainActor @Sendable (Bool) -> Void
    ) {
        let alert = NSAlert()
        alert.messageText = dialogTitle(for: frame)
        alert.informativeText = message
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "Cancel")

        runAlert(alert, attachedTo: webView.window) { response in
            completionHandler(response == .alertFirstButtonReturn)
        }
    }

    func webView(
        _ webView: WKWebView,
        runJavaScriptTextInputPanelWithPrompt prompt: String,
        defaultText: String?,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping @MainActor @Sendable (String?) -> Void
    ) {
        let textField = NSTextField(frame: NSRect(x: 0, y: 0, width: 320, height: 24))
        textField.stringValue = defaultText ?? ""

        let alert = NSAlert()
        alert.messageText = dialogTitle(for: frame)
        alert.informativeText = prompt
        alert.accessoryView = textField
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "Cancel")

        runAlert(alert, attachedTo: webView.window) { response in
            completionHandler(response == .alertFirstButtonReturn ? textField.stringValue : nil)
        }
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
            downloadID: nil
        ))
    }

    private func loadPersistedState() {
        startupLoadTask?.cancel()
        startupLoadTask = Task { [weak self, persistence] in
            let startupData = await persistence.loadStartupData()
            self?.applyStartupData(startupData)
        }
    }

    private func applyStartupData(_ startupData: BrowserStartupData) {
        isApplyingStoredState = true

        applySettings(startupData.settings)
        applyUserScripts(
            startupData.userScripts,
            hasCompletedFileMigration: Self.settingBool(
                startupData.settings[Self.userScriptFileMigrationSettingKey] ?? "false",
                defaultValue: false
            )
        )
        applyLoginCredentials(startupData.loginCredentials)
        applyMediaPermissionDecisions(startupData.mediaPermissionDecisions)
        downloads = startupData.downloads
        applyAutocompleteSites(startupData.autocompleteSites)
        applyAutocompletePages(startupData.autocompletePages)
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

        if let rawPasswordAutofillEnabled = settings[Self.passwordAutofillSettingKey] {
            isPasswordAutofillEnabled = Self.settingBool(rawPasswordAutofillEnabled, defaultValue: true)
        }

        if let rawPasswordSavePromptEnabled = settings[Self.passwordSavePromptSettingKey] {
            isPasswordSavePromptEnabled = Self.settingBool(rawPasswordSavePromptEnabled, defaultValue: true)
        }

        if let rawDownloadQuarantineRemovalEnabled = settings[Self.downloadQuarantineRemovalSettingKey] {
            isDownloadQuarantineRemovalEnabled = Self.settingBool(rawDownloadQuarantineRemovalEnabled, defaultValue: true)
        }
    }

    private func applyUserScripts(
        _ storedScripts: [StoredBrowserUserScript],
        hasCompletedFileMigration: Bool
    ) {
        do {
            let result = try BrowserUserScriptStore.prepareAndLoad(
                legacyScripts: storedScripts,
                shouldExportLegacyScripts: !hasCompletedFileMigration
            )
            userScripts = result.scripts
            userScriptDirectorySignature = try? BrowserUserScriptStore.directorySignature()
            startUserScriptWatcher()

            if !hasCompletedFileMigration {
                Task { [persistence] in
                    await persistence.completeUserScriptFileMigration(
                        settingKey: Self.userScriptFileMigrationSettingKey
                    )
                }
            }
        } catch {
            userScripts = []
            NSLog("Browser userscript load failed: \(error.localizedDescription)")
        }
    }

    private func applyLoginCredentials(_ storedCredentials: [StoredLoginCredential]) {
        loginCredentials = storedCredentials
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

    private func applyHistoryVisits(_ storedVisits: [StoredHistoryVisit]) {
        var faviconsByID: [Int64: NSImage] = [:]
        historyVisits = storedVisits.compactMap { storedVisit in
            guard BrowserNavigation.isAllowedNavigationURL(storedVisit.url) else {
                return nil
            }

            let favicon = storedVisit.faviconData.flatMap(NSImage.init(data:))
            if let favicon {
                faviconsByID[storedVisit.id] = favicon
            }
            return BrowserHistoryVisit(
                id: storedVisit.id,
                title: storedVisit.title,
                url: storedVisit.url,
                visitedAt: storedVisit.visitedAt,
                favicon: favicon
            )
        }
        historyVisitFaviconsByID = faviconsByID
        historyRevision &+= 1
    }

    private func applyHistoryTreeNodes(_ storedNodes: [StoredHistoryTreeNode]) {
        let validNodes = storedNodes.filter { BrowserNavigation.isAllowedNavigationURL($0.url) }
        let storedNodeByID = Dictionary(uniqueKeysWithValues: validNodes.map { ($0.id, $0) })
        var faviconsByID: [Int64: NSImage] = [:]
        let nodeByID = Dictionary(uniqueKeysWithValues: validNodes.map { storedNode in
            let favicon = storedNode.faviconData.flatMap(NSImage.init(data:))
            if let favicon {
                faviconsByID[storedNode.id] = favicon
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

        historyJourneys = nodesByJourneyID.compactMap { journeyID, storedJourneyNodes in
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
        historyNodeFaviconsByID = faviconsByID
        historyRevision &+= 1
    }

    private func applyAutocompleteSites(_ storedSites: [StoredAutocompleteSite]) {
        autocompleteSites = storedSites.compactMap { storedSite in
            guard BrowserNavigation.isAllowedNavigationURL(storedSite.url) else {
                return nil
            }

            return BrowserAutocompleteSite(
                host: storedSite.host,
                registrableDomain: storedSite.registrableDomain,
                subdomain: storedSite.subdomain,
                title: storedSite.title,
                url: storedSite.url,
                visitCount: storedSite.visitCount,
                lastVisitedAt: storedSite.lastVisitedAt,
                favicon: storedSite.faviconData.flatMap(NSImage.init(data:))
            )
        }
    }

    private func applyAutocompletePages(_ storedPages: [StoredAutocompletePage]) {
        autocompletePages = storedPages.compactMap { storedPage in
            guard BrowserNavigation.isAllowedNavigationURL(storedPage.url) else {
                return nil
            }

            return BrowserAutocompletePage(
                url: storedPage.url,
                title: storedPage.title,
                host: storedPage.host,
                registrableDomain: storedPage.registrableDomain,
                subdomain: storedPage.subdomain,
                visitCount: storedPage.visitCount,
                lastVisitedAt: storedPage.lastVisitedAt,
                favicon: storedPage.faviconData.flatMap(NSImage.init(data:))
            )
        }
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
        let restoredTabs = session.tabs
            .sorted { $0.position < $1.position }
            .map { storedTab in
                let tab = makeTab(
                    id: storedTab.id,
                    title: storedTab.title,
                    url: storedTab.url,
                    favicon: storedTab.faviconData.flatMap(NSImage.init(data:))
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
        pendingAutofillUsernames.removeAll()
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
            BrowserWebView.replaceConfiguredUserScripts(
                on: webView.configuration.userContentController,
                includeConsoleBridge: false,
                includeAutofillBridge: true,
                includeMediaBridge: true,
                userScriptBridgeToken: userScriptBridgeToken,
                userScripts: userScripts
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

        return tab
    }

    private func configureWebViewConfiguration(_ configuration: WKWebViewConfiguration) {
        BrowserWebView.configure(
            configuration,
            consoleMessageHandler: BrowserConsoleScriptMessageHandler(browser: self),
            autofillMessageHandler: BrowserAutofillScriptMessageHandler(browser: self),
            mediaMessageHandler: BrowserMediaScriptMessageHandler(browser: self),
            userScriptMessageHandler: BrowserUserScriptMessageHandler(browser: self),
            userScriptBridgeToken: userScriptBridgeToken,
            userScripts: userScripts
        )
    }

    private static func settingBool(_ rawValue: String, defaultValue: Bool) -> Bool {
        switch rawValue.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "true", "1", "yes", "on":
            return true
        case "false", "0", "no", "off":
            return false
        default:
            return defaultValue
        }
    }

    private static func credentialOriginParts(for url: URL?) -> BrowserCredentialOrigin? {
        guard let url,
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = url.host()?.lowercased(),
              !host.isEmpty else {
            return nil
        }

        let port = url.port
        let origin = port.map { "\(scheme)://\(host):\($0)" } ?? "\(scheme)://\(host)"
        return BrowserCredentialOrigin(
            origin: origin,
            scheme: scheme,
            host: host,
            port: port
        )
    }

    private func applyUserScriptsToOpenTabs(reloadPages: Bool) {
        for tab in tabs {
            BrowserWebView.replaceConfiguredUserScripts(
                on: tab.webView.configuration.userContentController,
                includeConsoleBridge: true,
                includeAutofillBridge: true,
                includeMediaBridge: true,
                userScriptBridgeToken: userScriptBridgeToken,
                userScripts: userScripts
            )

            if reloadPages, tab.webView.url != nil {
                tab.webView.reload()
            }
        }
    }

    private func reloadUserScriptsFromDisk(reloadPages: Bool) {
        do {
            let scripts = try BrowserUserScriptStore.loadScripts()
            userScriptDirectorySignature = try? BrowserUserScriptStore.directorySignature()
            guard scripts != userScripts else {
                return
            }

            userScripts = scripts
            applyUserScriptsToOpenTabs(reloadPages: reloadPages)
        } catch {
            NSLog("Browser userscript reload failed: \(error.localizedDescription)")
        }
    }

    private func startUserScriptWatcher() {
        guard userScriptWatcherTask == nil else {
            return
        }

        userScriptWatcherTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled, let self else {
                    return
                }

                let signature = try? BrowserUserScriptStore.directorySignature()
                if signature != self.userScriptDirectorySignature {
                    self.reloadUserScriptsFromDisk(reloadPages: true)
                }
            }
        }
    }

    private func handleAutofillFormDetected(
        _ payload: [String: Any],
        webView: BrowserWebView,
        frameInfo: WKFrameInfo,
        origin: BrowserCredentialOrigin
    ) {
        guard isPasswordAutofillEnabled,
              let formID = Self.trimmedPayloadString("formID", in: payload) else {
            return
        }

        let credentials = matchingLoginCredentials(
            for: origin,
            pendingUsername: pendingAutofillUsername(for: webView, origin: origin)
        )
        guard !credentials.isEmpty else {
            return
        }

        let formKey = credentialFormKey(webView: webView, origin: origin, formID: formID)
        if credentials.count == 1 {
            guard !filledAutofillFormKeys.contains(formKey) else {
                return
            }

            filledAutofillFormKeys.insert(formKey)
            fillLoginCredential(credentials[0], formID: formID, webView: webView, frameInfo: frameInfo)
            return
        }

        guard !promptedAutofillFormKeys.contains(formKey) else {
            return
        }

        promptedAutofillFormKeys.insert(formKey)
        promptForLoginCredentialFill(credentials, formID: formID, webView: webView, frameInfo: frameInfo, origin: origin)
    }

    private func handleAutofillUsernameSubmitted(
        _ payload: [String: Any],
        webView: BrowserWebView,
        origin: BrowserCredentialOrigin
    ) {
        guard let username = Self.trimmedPayloadString("username", in: payload) else {
            return
        }

        pruneExpiredPendingAutofillUsernames()
        pendingAutofillUsernames[autofillContext(webView: webView, origin: origin)] = PendingAutofillUsername(
            username: username,
            fieldName: Self.trimmedPayloadString("usernameFieldName", in: payload),
            capturedAt: Date()
        )
    }

    private func handleAutofillCredentialsSubmitted(
        _ payload: [String: Any],
        webView: BrowserWebView,
        origin: BrowserCredentialOrigin
    ) {
        guard let password = Self.rawPayloadString("password", in: payload),
              !password.isEmpty else {
            return
        }

        let context = autofillContext(webView: webView, origin: origin)
        let pendingUsername = pendingAutofillUsername(for: webView, origin: origin)
        let username = Self.trimmedPayloadString("username", in: payload) ?? pendingUsername?.username
        pendingAutofillUsernames.removeValue(forKey: context)

        guard isPasswordSavePromptEnabled, let username else {
            return
        }

        let usernameFieldName = Self.trimmedPayloadString("usernameFieldName", in: payload) ?? pendingUsername?.fieldName
        let passwordFieldName = Self.trimmedPayloadString("passwordFieldName", in: payload)
        let existingCredential = loginCredentials.first {
            $0.origin == origin.origin && $0.username.caseInsensitiveCompare(username) == .orderedSame
        }

        if let existingCredential,
           let currentPassword = try? BrowserCredentialKeychain.password(for: existingCredential),
           currentPassword == password {
            return
        }

        let now = Date()
        let credential = StoredLoginCredential(
            id: existingCredential?.id ?? UUID(),
            origin: origin.origin,
            scheme: origin.scheme,
            host: origin.host,
            port: origin.port,
            username: username,
            usernameFieldName: usernameFieldName,
            passwordFieldName: passwordFieldName,
            createdAt: existingCredential?.createdAt ?? now,
            updatedAt: now,
            lastUsedAt: existingCredential?.lastUsedAt
        )

        showCredentialSavePrompt(
            credential: credential,
            password: password,
            isUpdate: existingCredential != nil
        )
    }

    private func matchingLoginCredentials(
        for origin: BrowserCredentialOrigin,
        pendingUsername: PendingAutofillUsername?
    ) -> [StoredLoginCredential] {
        let credentials = loginCredentials
            .filter { $0.origin == origin.origin }
            .sorted { left, right in
                switch (left.lastUsedAt, right.lastUsedAt) {
                case let (leftUsed?, rightUsed?) where leftUsed != rightUsed:
                    return leftUsed > rightUsed
                case (_?, nil):
                    return true
                case (nil, _?):
                    return false
                default:
                    return left.updatedAt > right.updatedAt
                }
            }

        guard let pendingUsername else {
            return credentials
        }

        return credentials.filter {
            $0.username.caseInsensitiveCompare(pendingUsername.username) == .orderedSame
        }
    }

    private func promptForLoginCredentialFill(
        _ credentials: [StoredLoginCredential],
        formID: String,
        webView: BrowserWebView,
        frameInfo: WKFrameInfo,
        origin: BrowserCredentialOrigin
    ) {
        let picker = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 320, height: 28), pullsDown: false)
        for credential in credentials {
            picker.addItem(withTitle: credential.displayUsername)
        }

        let alert = NSAlert()
        alert.messageText = "Choose Password"
        alert.informativeText = "Fill a saved login for \(origin.displayHost)."
        alert.accessoryView = picker
        alert.addButton(withTitle: "Fill")
        alert.addButton(withTitle: "Cancel")

        runAlert(alert, attachedTo: webView.window) { [weak self, weak webView] response in
            guard response == .alertFirstButtonReturn,
                  let self,
                  let webView,
                  credentials.indices.contains(picker.indexOfSelectedItem) else {
                return
            }

            let selectedCredential = credentials[picker.indexOfSelectedItem]
            self.fillLoginCredential(selectedCredential, formID: formID, webView: webView, frameInfo: frameInfo)
        }
    }

    private func fillLoginCredential(
        _ credential: StoredLoginCredential,
        formID: String,
        webView: BrowserWebView,
        frameInfo: WKFrameInfo
    ) {
        let password: String
        do {
            password = try BrowserCredentialKeychain.password(for: credential)
        } catch {
            showCredentialStatusToast(
                title: "Could Not Fill Password",
                message: credential.displayHost,
                status: .failure
            )
            return
        }

        let payload: [String: String] = [
            "formID": formID,
            "username": credential.username,
            "password": password
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: payload),
              let json = String(data: data, encoding: .utf8) else {
            return
        }

        webView.evaluateJavaScript(
            "window.__browserAutofillFill && window.__browserAutofillFill(\(json));",
            in: frameInfo,
            in: .defaultClient
        ) { [weak self] result in
            guard let self else {
                return
            }

            switch result {
            case .success(let value) where Self.autofillFillSucceeded(value):
                self.markLoginCredentialUsed(credential)
            case .success, .failure:
                self.showCredentialStatusToast(
                    title: "Could Not Fill Password",
                    message: credential.displayHost,
                    status: .failure
                )
            }
        }
    }

    private func showCredentialSavePrompt(
        credential: StoredLoginCredential,
        password: String,
        isUpdate: Bool
    ) {
        guard !credentialSaveRequests.values.contains(where: {
            $0.credential.origin == credential.origin &&
                $0.credential.username.caseInsensitiveCompare(credential.username) == .orderedSame &&
                $0.password == password
        }) else {
            return
        }

        let id = UUID()
        credentialSaveRequests[id] = BrowserCredentialSaveRequest(
            credential: credential,
            password: password,
            isUpdate: isUpdate
        )
        showToast(BrowserToast(
            id: id,
            kind: .credentialPrompt,
            title: "\(isUpdate ? "Update" : "Save") password for \(credential.displayHost)?",
            message: credential.displayUsername,
            iconSystemName: "key.fill",
            status: .pending,
            progressFraction: nil,
            downloadID: nil,
            primaryActionTitle: isUpdate ? "Update" : "Save"
        ))
    }

    private func applySavedLoginCredential(_ credential: StoredLoginCredential) {
        if let index = loginCredentials.firstIndex(where: { $0.id == credential.id }) {
            loginCredentials[index] = credential
        } else if let index = loginCredentials.firstIndex(where: { $0.origin == credential.origin && $0.username == credential.username }) {
            loginCredentials[index] = credential
        } else {
            loginCredentials.append(credential)
        }
    }

    private func removeLoginCredential(id: StoredLoginCredential.ID) {
        loginCredentials.removeAll { $0.id == id }
    }

    private func markLoginCredentialUsed(_ credential: StoredLoginCredential) {
        let now = Date()
        let updatedCredential = StoredLoginCredential(
            id: credential.id,
            origin: credential.origin,
            scheme: credential.scheme,
            host: credential.host,
            port: credential.port,
            username: credential.username,
            usernameFieldName: credential.usernameFieldName,
            passwordFieldName: credential.passwordFieldName,
            createdAt: credential.createdAt,
            updatedAt: now,
            lastUsedAt: now
        )

        applySavedLoginCredential(updatedCredential)
        Task { [persistence] in
            await persistence.markLoginCredentialUsed(id: credential.id, usedAt: now)
        }
    }

    private func credentialFormKey(webView: BrowserWebView, origin: BrowserCredentialOrigin, formID: String) -> String {
        "\(ObjectIdentifier(webView).hashValue)|\(origin.origin)|\(formID)"
    }

    private func autofillContext(webView: BrowserWebView, origin: BrowserCredentialOrigin) -> BrowserAutofillContext {
        BrowserAutofillContext(webViewID: ObjectIdentifier(webView), origin: origin.origin)
    }

    private func pendingAutofillUsername(
        for webView: BrowserWebView,
        origin: BrowserCredentialOrigin
    ) -> PendingAutofillUsername? {
        pruneExpiredPendingAutofillUsernames()
        return pendingAutofillUsernames[autofillContext(webView: webView, origin: origin)]
    }

    private func pruneExpiredPendingAutofillUsernames() {
        let cutoff = Date().addingTimeInterval(-Self.pendingAutofillUsernameLifetime)
        pendingAutofillUsernames = pendingAutofillUsernames.filter { $0.value.capturedAt >= cutoff }
    }

    private func removePendingAutofillUsernames(for webView: BrowserWebView) {
        let webViewID = ObjectIdentifier(webView)
        pendingAutofillUsernames = pendingAutofillUsernames.filter { $0.key.webViewID != webViewID }
    }

    private static func autofillFillSucceeded(_ value: Any) -> Bool {
        if let boolValue = value as? Bool {
            return boolValue
        }

        if let numberValue = value as? NSNumber {
            return numberValue.boolValue
        }

        return false
    }

    private static func rawPayloadString(_ key: String, in payload: [String: Any]) -> String? {
        payload[key] as? String
    }

    private static func trimmedPayloadString(_ key: String, in payload: [String: Any]) -> String? {
        rawPayloadString(key, in: payload)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .nonEmpty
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

    private func startUserScriptDownloads(
        _ urls: [URL],
        in webView: BrowserWebView,
        referringURL: URL?,
        destinationDirectory: URL?
    ) {
        Task { @MainActor [weak self, weak webView] in
            for url in urls {
                guard let self, let webView else {
                    return
                }

                var request = URLRequest(url: url)
                request.setValue("image/avif,image/webp,image/*,*/*;q=0.8", forHTTPHeaderField: "Accept")
                if let referringURL,
                   referringURL.scheme == "http" || referringURL.scheme == "https" {
                    request.setValue(referringURL.absoluteString, forHTTPHeaderField: "Referer")
                }

                self.startDownload(request, in: webView, destinationDirectory: destinationDirectory)

                try? await Task.sleep(for: .milliseconds(120))
            }
        }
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
        clearDownloadQuarantineIfNeeded(for: destinationURL)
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

    private func clearDownloadQuarantineIfNeeded(for destinationURL: URL?) {
        guard isDownloadQuarantineRemovalEnabled, let destinationURL else {
            return
        }

        do {
            try Self.removeQuarantineAttributeIfPresent(from: destinationURL)
        } catch {
            NSLog("Browser download quarantine removal failed for \(destinationURL.path): \(error.localizedDescription)")
        }
    }

    private static func removeQuarantineAttributeIfPresent(from url: URL) throws {
        try removeSingleQuarantineAttributeIfPresent(from: url)

        guard (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true,
              let enumerator = FileManager.default.enumerator(
                at: url,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: []
              ) else {
            return
        }

        for case let childURL as URL in enumerator {
            try removeSingleQuarantineAttributeIfPresent(from: childURL)
        }
    }

    private static func removeSingleQuarantineAttributeIfPresent(from url: URL) throws {
        try url.withUnsafeFileSystemRepresentation { path in
            guard let path else {
                throw CocoaError(.fileNoSuchFile)
            }

            guard removexattr(path, quarantineAttributeName, 0) == -1 else {
                return
            }

            let code = errno
            guard code != ENOATTR else {
                return
            }

            throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
        }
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

        downloads[index].receivedBytes = receivedBytes
        downloads[index].expectedBytes = expectedBytes
        downloads[index].speedBytesPerSecond = speedBytesPerSecond
        showDownloadToast(for: downloads[index])
    }

    private func removeActiveDownload(_ download: WKDownload) {
        let downloadObjectID = ObjectIdentifier(download)
        guard let id = downloadIDsByDownload.removeValue(forKey: downloadObjectID) else {
            return
        }

        activeDownloads.removeValue(forKey: id)
        activeDownloadProgressObservations.removeValue(forKey: id)
        activeDownloadProgressSnapshots.removeValue(forKey: id)
        destinationDirectoriesByDownload.removeValue(forKey: downloadObjectID)
        reservedDownloadURLs.removeValue(forKey: downloadObjectID)
    }

    private func showToast(_ toast: BrowserToast) {
        cancelToastDismissal(id: toast.id)
        toasts.removeAll { $0.id == toast.id }
        toasts.insert(toast, at: 0)
    }

    private func showCredentialStatusToast(title: String, message: String, status: BrowserToastStatus) {
        let id = UUID()
        showToast(BrowserToast(
            id: id,
            kind: .credentialStatus,
            title: title,
            message: message,
            iconSystemName: status == .success ? "key.fill" : "exclamationmark.triangle.fill",
            status: status,
            progressFraction: nil,
            downloadID: nil
        ))
        scheduleToastDismissal(id: id, after: 5)
    }

    private func removeToast(id: BrowserToast.ID) {
        cancelToastDismissal(id: id)
        mediaPermissionRequests.removeValue(forKey: id)
        credentialSaveRequests.removeValue(forKey: id)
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

    private func createUniqueDownloadDirectory(named requestedName: String) -> URL? {
        let fileManager = FileManager.default
        let downloadsDirectory = downloadDirectory
        let sanitizedName = String(
            sanitizedFilename(requestedName.nonEmpty ?? "Downloaded Images")
                .prefix(120)
        )

        do {
            try fileManager.createDirectory(
                at: downloadsDirectory,
                withIntermediateDirectories: true
            )
        } catch {
            NSLog("Browser could not prepare the Downloads directory: \(error.localizedDescription)")
            return nil
        }

        for index in 1...999 {
            let candidateName = index == 1 ? sanitizedName : "\(sanitizedName) \(index)"
            let candidateURL = downloadsDirectory.appendingPathComponent(
                candidateName,
                isDirectory: true
            )
            guard !fileManager.fileExists(atPath: candidateURL.path) else {
                continue
            }

            do {
                try fileManager.createDirectory(
                    at: candidateURL,
                    withIntermediateDirectories: false
                )
                return candidateURL
            } catch {
                continue
            }
        }

        NSLog("Browser could not create a unique folder for userscript downloads.")
        return nil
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

        guard mountedTabIDs.contains(tab.id) || tab.webView.superview != nil else {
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

    private func updateActiveTabZoom(_ update: (BrowserTab) -> Void) {
        guard let activeTab else {
            return
        }

        let previousZoom = activeTab.pageZoom
        update(activeTab)

        guard activeTab.pageZoom != previousZoom else {
            return
        }

        showZoomHUD(for: activeTab)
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
        if historyVisits.isEmpty == false || historyJourneys.isEmpty == false {
            refreshHistoryEntries()
        }
    }

    private func enqueueHistoryRecord(
        tabID: BrowserTab.ID,
        url: URL,
        title: String
    ) {
        let previousTask = historyRecordTasksByTabID[tabID]
        let task = Task { [weak self, persistence] in
            await previousTask?.value
            guard !Task.isCancelled else {
                return
            }

            let sourceTask = await MainActor.run { () -> Task<Void, Never>? in
                guard let self,
                      let sourceTabID = self.historyCursorSourceByTabID[tabID] else {
                    return nil
                }

                return self.historyRecordTasksByTabID[sourceTabID]
            }
            await sourceTask?.value
            guard !Task.isCancelled else {
                return
            }

            let treeRelationship = await MainActor.run {
                self?.adoptPendingHistoryCursorSource(for: tabID)
                return self?.historyTreeRelationship(for: tabID, url: url)
            }

            guard let treeRelationship else {
                await MainActor.run {
                    self?.refreshHistoryMetadataIfNeeded()
                }
                return
            }

            let visitID = await persistence.recordHistoryVisit(
                url: url,
                title: title,
                tabID: tabID,
                journeyID: treeRelationship.journeyID,
                parentVisitID: treeRelationship.parentVisitID
            )

            await MainActor.run {
                if let visitID {
                    self?.recordHistoryTreeVisit(visitID, for: tabID, url: url, relationship: treeRelationship)
                }
                self?.refreshAutocompleteData()
                self?.refreshHistoryMetadataIfNeeded()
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
        isElementFullscreenActive = activeTab?.webView.isElementFullscreenActiveForChrome == true
    }

    private func persistSession() {
        guard !isApplyingStoredState else {
            return
        }

        sessionPersistenceTask?.cancel()
        sessionPersistenceTask = Task { [weak self, persistence] in
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled, let snapshot = self?.sessionSnapshot() else {
                return
            }
            await persistence.saveSession(
                tabs: snapshot.tabs,
                selectedTabID: snapshot.selectedTabID
            )
        }
    }

    private func sessionSnapshot() -> (tabs: [BrowserTabSnapshot], selectedTabID: UUID?) {
        let selectedBookmarkID = selectedTabID.flatMap(bookmarkID(owning:))
        let sessionTabs = tabs.filter { bookmarkID(owning: $0.id) == nil }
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
              let imageData = favicon.tiffRepresentation else {
            return
        }

        Task { [weak self, persistence] in
            await persistence.saveFavicon(
                origin: origin,
                pageURL: pageURL,
                imageData: imageData
            )
            await MainActor.run {
                self?.refreshAutocompleteData()
                if self?.historyVisits.isEmpty == false || self?.historyJourneys.isEmpty == false {
                    self?.refreshHistoryEntries()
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

    private func promptToEditBookmarkURL(id: BrowserBookmark.ID, draftURL: String?) {
        guard let bookmark = bookmarks.first(where: { $0.id == id }) else {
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

        guard let url = tab.webView.url ?? tab.url,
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
        if bookmark.title != title, didChangeURL || tab.webView.url != nil {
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
            await persistence.deleteBookmarkAndReindex(
                id: id,
                remainingBookmarks: remainingBookmarks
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

    private func replacementSelectedTabID(closedIndex: Int) -> BrowserTab.ID? {
        guard !tabs.isEmpty else {
            return nil
        }

        return tabs[min(closedIndex, tabs.count - 1)].id
    }

    private func rememberClosedTab(_ tab: BrowserTab, position: Int) {
        recentlyClosedTabs.append(RecentlyClosedTab(
            id: tab.id,
            title: tab.title,
            url: pendingTabLoads[tab.id] ?? tab.url ?? tab.webView.url,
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

    private func tab(for webView: WKWebView) -> BrowserTab? {
        tabs.first { $0.webView === webView }
    }

    private var activeOriginKey: String? {
        guard let url = activeTab?.webView.url ?? activeTab?.url else {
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

private struct BrowserCredentialOrigin {
    let origin: String
    let scheme: String
    let host: String
    let port: Int?

    var displayHost: String {
        host.removingWWWPrefix
    }
}

private struct BrowserAutofillContext: Hashable {
    let webViewID: ObjectIdentifier
    let origin: String
}

private struct PendingAutofillUsername {
    let username: String
    let fieldName: String?
    let capturedAt: Date
}

private struct BrowserCredentialSaveRequest: Sendable {
    let credential: StoredLoginCredential
    let password: String
    let isUpdate: Bool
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
