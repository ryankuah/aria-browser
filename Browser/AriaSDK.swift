import AppKit
import Foundation

/// Structured SDK layer exposing browser capabilities (downloads, history, tabs,
/// bookmarks, page, engines, database, settings, console, notices, clipboard) to
/// component add-ons with centralized security policy and memoized state encoding.
@MainActor
final class AriaSDK {

    // MARK: Security & Capability Policy

    enum Policy {
        /// Host-critical commands that add-ons cannot hijack when invoked from menus or built-in keybinds.
        static let protectedHostCommands: Set<String> = [
            "customize",
            "settings",
            "openKeybinds",
            "openProfiles",
            "resetLayout",
        ]

        /// System-level shortcuts that add-ons cannot hijack.
        static let reservedSystemShortcuts: [KeyShortcut] = [
            KeyShortcut("cmd+q"),
            KeyShortcut("cmd+h"),
            KeyShortcut("cmd+opt+h"),
            KeyShortcut("cmd+m"),
            KeyShortcut("cmd+,"),
        ].compactMap { $0 }

        static func isReservedSystemShortcut(_ shortcut: KeyShortcut) -> Bool {
            reservedSystemShortcuts.contains(shortcut)
        }

        /// Commands that require an explicit pointer click (never keyboard, input change, or lifecycle).
        static let pointerOnlyCommands: Set<String> = ["openDownload", "respondNotice", "autofillChoose", "videoControl"]

        /// Commands that interact with Finder / OS settings / modal prompts, credentials, or arbitrary page JS,
        /// rejecting automatic lifecycle, input-change, or page-event triggers.
        static let interactiveOnlyCommands = Set([
            "revealDownload",
            "openDownloadsFolder",
            "openDatabaseFolder",
            "makeDefaultBrowser",
            "editBookmark",
            "evalPage",
            "switchProfile",
        ]).union(passwordCommands.subtracting(["refreshPasswords"]))

        /// Commands gated on a specific `uses` section when invoked by a component.
        static let databaseCommands: Set<String> = [
            "refreshDatabase",
            "queryDatabase",
            "executeDatabase",
            "clearDatabaseQuery",
            "setDatabaseKV",
            "removeDatabaseKV",
            "clearDatabaseKV",
            "setDatabaseSetting",
            "openDatabaseFolder",
        ]

        static let passwordCommands: Set<String> = [
            "refreshPasswords",
            "savePassword",
            "fillPassword",
            "copyPassword",
            "copyPasswordUsername",
            "deletePassword",
        ]

        /// Add-on-provided UI commands that have no native fallback unless an active component handles them.
        static let addonOnlyCommands: Set<String> = [
            "find",
            "editAddress",
            "console",
            "history",
            "downloads",
        ]

        static func denialReason(_ command: String, origin: ActionOrigin, callerComponent: String, callerUses: Set<String>) -> String? {
            if pointerOnlyCommands.contains(command), origin != .userAction {
                return "Command \"\(command)\" requires a direct click."
            }
            if interactiveOnlyCommands.contains(command), origin == .lifecycle || origin == .inputChange || origin == .pageEvent {
                return "Command \"\(command)\" requires user interaction."
            }
            if !callerComponent.isEmpty, let required = requiredSection(for: command), !callerUses.contains(required) {
                return "Command \"\(command)\" requires uses: [\"\(required)\"]."
            }
            return nil
        }

        static func requiredSection(for command: String) -> String? {
            if databaseCommands.contains(command) { return "db" }
            if passwordCommands.contains(command) { return "passwords" }
            return nil
        }

        static func isAllowed(_ command: String, origin: ActionOrigin) -> Bool {
            if pointerOnlyCommands.contains(command) {
                return origin == .userAction
            }
            if interactiveOnlyCommands.contains(command) {
                return origin != .lifecycle && origin != .inputChange && origin != .pageEvent
            }
            return true
        }

        static func isAuthorized(_ command: String, callerComponent: String, callerUses: Set<String>) -> Bool {
            guard !callerComponent.isEmpty else { return true }
            if let required = requiredSection(for: command) {
                return callerUses.contains(required)
            }
            return true
        }

        static func allowsAddonOverride(_ command: String, from component: String) -> Bool {
            if component.isEmpty && protectedHostCommands.contains(command) {
                return false
            }
            return true
        }
    }

    // MARK: Cached Encoders

    private var cachedHistoryRevision: UInt64?
    private var cachedHistorySection: AnyJSON?
    private var cachedDatabaseRevision: UInt64?
    private var cachedDatabaseSection: AnyJSON?
    /// The console's messages only change by being added, trimmed or cleared, so its ends identify it.
    private struct ConsoleKey: Equatable { var first: UUID?, last: UUID?, count: Int }
    private var cachedConsoleKey: ConsoleKey?
    private var cachedConsoleSection: AnyJSON?

    // MARK: State Assembly

    func state(for browser: BrowserState, isDefaultBrowser: Bool, isDark: Bool, uses: Set<String>,
               includeHistoryData: Bool = true) -> RuntimeState {
        let tab = browser.activeTab
        let base: [String: AnyJSON] = [
            "tabCount": AnyJSON(browser.tabs.count),
            "activeDownloadCount": AnyJSON(browser.downloads.filter { $0.status == .inProgress }.count),
            "hasPage": AnyJSON(tab != nil),
            "canGoBack": AnyJSON(tab?.canGoBack ?? false),
            "canGoForward": AnyJSON(tab?.canGoForward ?? false),
            "isLoading": AnyJSON(tab?.isLoading ?? false),
            "url": AnyJSON(tab?.addressText ?? ""),
            "host": AnyJSON(tab?.url?.host ?? ""),
            "title": AnyJSON(tab?.displayTitle ?? ""),
            "isFullscreen": AnyJSON(browser.isElementFullscreenActive),
            // The system's: Aria follows macOS for light and dark mode and the accent color.
            "appearance": [
                "dark": AnyJSON(isDark),
                "accent": AnyJSON(NSColor.controlAccentColor.hexString),
            ],
        ]

        var sections: [String: AnyJSON] = [:]
        if uses.contains("tabs") {
            sections["tabs"] = Tabs.encodeState(browser)
        }
        if uses.contains("bookmarks") {
            sections["bookmarks"] = Bookmarks.encodeState(browser)
        }
        if uses.contains("downloads") {
            sections["downloads"] = Downloads.encodeState(browser)
        }
        if uses.contains("history") {
            sections["history"] = includeHistoryData
                ? encodedHistorySection(for: browser)
                : ["visits": .array([]), "journeys": .array([])]
        }
        if uses.contains("page") {
            sections["page"] = Page.encodeState(browser)
        }
        if uses.contains("settings") {
            sections["settings"] = Settings.encodeState(browser, isDefaultBrowser: isDefaultBrowser)
        }
        if uses.contains("profiles") {
            sections["profiles"] = Profiles.encodeState(ProfileStore.shared)
        }
        if uses.contains("db") {
            sections["db"] = encodedDatabaseSection(for: browser)
        }
        if uses.contains("passwords") {
            sections["passwords"] = Passwords.encodeState(browser)
        }
        if uses.contains("console") {
            sections["console"] = encodedConsoleSection(for: browser)
        }
        if uses.contains("notices") {
            sections["notices"] = Notices.encodeState(browser)
        }
        if uses.contains("address") {
            sections["address"] = Address.encodeState(browser)
        }
        if uses.contains("inputs") {
            sections["inputs"] = .object(browser.inputs.mapValues(AnyJSON.string))
        }
        return RuntimeState(base: base, sections: sections)
    }

    private func encodedHistorySection(for browser: BrowserState) -> AnyJSON {
        if cachedHistoryRevision == browser.historyRevision, let cachedHistorySection {
            return cachedHistorySection
        }
        let encoded = History.encodeState(browser)
        cachedHistoryRevision = browser.historyRevision
        cachedHistorySection = encoded
        return encoded
    }

    private func encodedConsoleSection(for browser: BrowserState) -> AnyJSON {
        let messages = browser.consoleMessages
        let key = ConsoleKey(first: messages.first?.id, last: messages.last?.id, count: messages.count)
        if cachedConsoleKey == key, let cachedConsoleSection {
            return cachedConsoleSection
        }
        let encoded = Console.encodeState(browser)
        cachedConsoleKey = key
        cachedConsoleSection = encoded
        return encoded
    }

    private func encodedDatabaseSection(for browser: BrowserState) -> AnyJSON {
        if cachedDatabaseRevision == browser.databaseRevision, let cachedDatabaseSection {
            return cachedDatabaseSection
        }
        let encoded = Database.encodeState(browser)
        cachedDatabaseRevision = browser.databaseRevision
        cachedDatabaseSection = encoded
        return encoded
    }

    // MARK: Favicons

    func favicon(_ token: String, in browser: BrowserState) -> NSImage? {
        // A list provider's own image. Only data: URLs, which load nothing: a component can't reach the
        // network, and an image address would let it send what it reads somewhere.
        if token.hasPrefix("data:image/") { return Self.dataImage(token) }
        let parts = token.split(separator: ":", maxSplits: 1).map(String.init)
        guard parts.count == 2 else { return nil }
        let value = parts[1]
        switch parts[0] {
        case "tab":
            guard let uuid = UUID(uuidString: value) else { return nil }
            return browser.tabs.first { $0.id == uuid }?.favicon
        case "bookmark":
            guard let uuid = UUID(uuidString: value),
                  let bookmark = browser.bookmarks.first(where: { $0.id == uuid }) else { return nil }
            return bookmark.favicon ?? bookmark.tabID.flatMap { id in browser.tabs.first { $0.id == id }?.favicon }
        case "historyVisit":
            guard let id = Int64(value) else { return nil }
            return browser.historyVisitFaviconsByID[id]
        case "historyNode":
            guard let id = Int64(value) else { return nil }
            return browser.historyNodeFaviconsByID[id]
        default:
            return nil
        }
    }

    private static var dataImages: [String: NSImage] = [:]
    private static var dataImageOrder: [String] = []

    /// Decodes a `data:image/...;base64,` URL, keeping the last few.
    private static func dataImage(_ url: String) -> NSImage? {
        if let cached = dataImages[url] { return cached }
        guard url.count < 512 * 1024, let comma = url.firstIndex(of: ","),
              url[..<comma].hasSuffix(";base64"),
              let data = Data(base64Encoded: String(url[url.index(after: comma)...])),
              let image = NSImage(data: data) else { return nil }
        if dataImages.count >= 64, let evicted = dataImageOrder.first {
            dataImageOrder.removeFirst()
            dataImages.removeValue(forKey: evicted)
        }
        dataImages[url] = image
        dataImageOrder.append(url)
        return image
    }

    // MARK: Command Dispatch

    @discardableResult
    func execute(
        _ name: String,
        _ arg: AnyJSON?,
        from callerComponent: String = "",
        callerUses: Set<String> = [],
        in browser: BrowserState,
        defaultBrowser: DefaultBrowserController
    ) -> Bool {
        guard Policy.isAuthorized(name, callerComponent: callerComponent, callerUses: callerUses) else {
            return true
        }
        if Page.execute(name, arg, in: browser) { return true }
        if Tabs.execute(name, arg, in: browser) { return true }
        if Profiles.execute(name, arg) { return true }
        if Database.execute(name, arg, callerComponent: callerComponent, in: browser) { return true }
        if Passwords.execute(name, arg, in: browser) { return true }
        if Bookmarks.execute(name, arg, in: browser) { return true }
        if Downloads.execute(name, arg, in: browser) { return true }
        if History.execute(name, arg, in: browser) { return true }
        if Settings.execute(name, arg, in: browser, defaultBrowser: defaultBrowser) { return true }
        if Console.execute(name, arg, in: browser) { return true }
        if Notices.execute(name, arg, callerComponent: callerComponent, in: browser) { return true }
        if Window.execute(name, arg, in: browser) { return true }
        if Address.execute(name, arg, in: browser) { return true }
        if Clipboard.execute(name, arg) { return true }

        // Add-on-drawn prompts, pages and panels. No-op unless an active component handles them.
        if Policy.addonOnlyCommands.contains(name) {
            return true
        }
        return false
    }

    // MARK: Domain Modules

    @MainActor
    enum Downloads {
        static func encodeState(_ browser: BrowserState) -> AnyJSON {
            .array(browser.downloads.map { download in
                [
                    "id": AnyJSON(download.id.uuidString),
                    "name": AnyJSON(download.displayName),
                    "status": AnyJSON(statusString(download.status)),
                    "receivedBytes": AnyJSON(Double(download.receivedBytes)),
                    "expectedBytes": AnyJSON(download.expectedBytes.map(Double.init)),
                    "speedBytesPerSecond": AnyJSON(download.speedBytesPerSecond.map(Double.init)),
                    "progress": AnyJSON(download.progressFraction.map { ($0 * 100).rounded() / 100 }),
                    "detail": AnyJSON(download.detailText),
                    "canCancel": AnyJSON(download.canCancel),
                    "canRetry": AnyJSON(download.canRetry),
                    "source": AnyJSON(download.sourceURL?.absoluteString),
                ]
            })
        }

        static func execute(_ name: String, _ arg: AnyJSON?, in browser: BrowserState) -> Bool {
            let uuid = (arg?.string).flatMap(UUID.init(uuidString:))
            switch name {
            case "openDownload":
                if let uuid { browser.openDownloadedFile(id: uuid) }
            case "revealDownload", "copyDownloadPath", "copyDownloadSource":
                guard let uuid, let download = browser.downloads.first(where: { $0.id == uuid }) else { break }
                switch name {
                case "revealDownload": browser.showDownloadInFinder(download)
                case "copyDownloadPath": browser.copyDownloadFilePath(download)
                default: browser.copyDownloadSourceURL(download)
                }
            case "cancelDownload":
                if let uuid { browser.cancelDownload(id: uuid) }
            case "retryDownload":
                if let uuid { browser.retryDownload(id: uuid) }
            case "openDownloadsFolder":
                browser.openDownloadsFolder()
            default:
                return false
            }
            return true
        }

        /// Downloads as a downloads list shows them, newest first.
        static func listItems(_ browser: BrowserState) -> [AnyJSON] {
            browser.downloads.map { download in
                let status: String = switch download.status {
                case .inProgress: "pending"
                case .finished: "success"
                case .failed: "failure"
                }
                let icon = switch download.status {
                case .inProgress: "arrow.down.circle"
                case .finished: "checkmark.circle.fill"
                case .failed: "exclamationmark.triangle.fill"
                }
                return [
                    "id": AnyJSON(download.id.uuidString),
                    "kind": "download",
                    "icon": AnyJSON(icon),
                    "title": AnyJSON(download.displayName),
                    "message": AnyJSON(download.detailText),
                    "status": AnyJSON(status),
                    "progress": AnyJSON(download.progressFraction),
                    "downloadId": AnyJSON(download.id.uuidString),
                    "canCancel": AnyJSON(download.canCancel),
                    "canRetry": AnyJSON(download.canRetry),
                    "sourceUrl": AnyJSON(download.sourceURL?.absoluteString),
                ]
            }
        }

        static func statusString(_ status: BrowserDownloadStatus) -> String {
            switch status {
            case .inProgress: "downloading"
            case .finished: "finished"
            case .failed: "failed"
            }
        }
    }

    @MainActor
    enum History {
        private static let dateTimeFormatter: DateFormatter = {
            let formatter = DateFormatter()
            formatter.dateStyle = .short
            formatter.timeStyle = .short
            formatter.doesRelativeDateFormatting = true
            return formatter
        }()

        private static let timeFormatter: DateFormatter = {
            let formatter = DateFormatter()
            formatter.dateStyle = .none
            formatter.timeStyle = .short
            return formatter
        }()

        static func encodeState(_ browser: BrowserState) -> AnyJSON {
            let visits = browser.historyVisits.sorted {
                if $0.visitedAt == $1.visitedAt { return $0.id > $1.id }
                return $0.visitedAt > $1.visitedAt
            }
            func encodeNode(_ node: BrowserHistoryTreeNode) -> AnyJSON {
                [
                    "id": AnyJSON(String(node.id)),
                    "title": AnyJSON(node.displayTitle),
                    "url": AnyJSON(node.url.absoluteString),
                    "displayUrl": AnyJSON(node.displayURL),
                    "host": AnyJSON(node.url.host ?? ""),
                    "visitedAt": AnyJSON(node.visitedAt.timeIntervalSince1970),
                    "dateText": AnyJSON(dateTimeFormatter.string(from: node.visitedAt)),
                    "time": AnyJSON(timeFormatter.string(from: node.visitedAt)),
                    "favicon": AnyJSON("historyNode:\(node.id)"),
                    "children": .array(node.children.map(encodeNode)),
                ]
            }
            return [
                "visits": .array(visits.map { visit in
                    [
                        "id": AnyJSON(String(visit.id)),
                        "title": AnyJSON(visit.displayTitle),
                        "url": AnyJSON(visit.url.absoluteString),
                        "displayUrl": AnyJSON(visit.displayURL),
                        "host": AnyJSON(visit.url.host ?? ""),
                        "visitedAt": AnyJSON(visit.visitedAt.timeIntervalSince1970),
                        "dateText": AnyJSON(dateTimeFormatter.string(from: visit.visitedAt)),
                        "time": AnyJSON(timeFormatter.string(from: visit.visitedAt)),
                        "favicon": AnyJSON("historyVisit:\(visit.id)"),
                    ]
                }),
                "journeys": .array(browser.historyJourneys.map { journey in
                    [
                        "id": AnyJSON(journey.id.uuidString),
                        "title": AnyJSON(journey.displayTitle),
                        "startedAt": AnyJSON(journey.startedAt.timeIntervalSince1970),
                        "lastVisitedAt": AnyJSON(journey.lastVisitedAt.timeIntervalSince1970),
                        "dateText": AnyJSON(dateTimeFormatter.string(from: journey.lastVisitedAt)),
                        "roots": .array(journey.roots.map(encodeNode)),
                    ]
                }),
            ]
        }

        static func execute(_ name: String, _ arg: AnyJSON?, in browser: BrowserState) -> Bool {
            switch name {
            case "refreshHistory":
                if let requested = arg?.number, let limit = Int(exactly: requested), limit > 0 {
                    browser.refreshHistoryEntries(limit: min(limit, 2000))
                } else {
                    browser.refreshHistoryEntries()
                }
            default:
                return false
            }
            return true
        }
    }

    @MainActor
    enum Tabs {
        static func encodeState(_ browser: BrowserState) -> AnyJSON {
            let bookmarkedTabIDs = Set(browser.bookmarks.compactMap(\.tabID))
            let bookmarkedURLs = browser.bookmarks.map(\.url)
            let visibleTabs = browser.tabs.filter { !bookmarkedTabIDs.contains($0.id) }
            return .array(visibleTabs.map { tab in
                let idString = tab.id.uuidString
                let isBookmarked = bookmarkedTabIDs.contains(tab.id)
                    || (tab.url.map { url in bookmarkedURLs.contains { BrowserNavigation.isSameBookmarkPage($0, url) } } ?? false)
                return [
                    "id": AnyJSON(idString),
                    "title": AnyJSON(tab.displayTitle),
                    "url": AnyJSON(tab.addressText),
                    "host": AnyJSON(tab.url?.host ?? ""),
                    "subtitle": AnyJSON(tab.displaySubtitle),
                    "isActive": AnyJSON(tab.id == browser.selectedTabID),
                    "isLoading": AnyJSON(tab.isLoading),
                    "isAudible": AnyJSON(tab.isPlayingAudio),
                    "isMuted": AnyJSON(tab.isMuted),
                    "isBookmarked": AnyJSON(isBookmarked),
                    "favicon": AnyJSON("tab:\(idString)"),
                ]
            })
        }

        static func execute(_ name: String, _ arg: AnyJSON?, in browser: BrowserState) -> Bool {
            let text = arg?.string ?? ""
            let uuid = UUID(uuidString: text)
            switch name {
            case "newTab":
                if text.isEmpty { browser.newTab() } else { _ = browser.openNewTab(from: text) }
            case "closeTab":
                if let uuid { browser.closeTab(id: uuid) } else if arg == nil { browser.closeActiveTab() }
            case "reopenTab":
                browser.reopenLastClosedTab()
            case "selectTab", "switchToTab":
                if let uuid { browser.selectTab(id: uuid) }
            case "selectItem":
                if let value = arg?.number, let index = Int(exactly: value) {
                    browser.selectNavigationItem(atShortcutIndex: index)
                }
            case "moveTab":
                if let id = arg?["id"]?.string.flatMap(UUID.init(uuidString:)) {
                    browser.moveVisibleTab(id: id, before: arg?["before"]?.string.flatMap(UUID.init(uuidString:)))
                }
            case "muteTab":
                if let id = uuid ?? browser.activeTab?.id { browser.toggleMuteTab(id: id) }
            case "bookmarkTab":
                if let id = uuid ?? browser.activeTab?.id { browser.bookmarkTab(id: id) }
            case "unpinTab":
                if let uuid { browser.unpinTab(id: uuid) }
            default:
                return false
            }
            return true
        }
    }

    @MainActor
    enum Bookmarks {
        static func encodeState(_ browser: BrowserState) -> AnyJSON {
            let selectedTabID = browser.selectedTabID
            return .array(browser.bookmarks.map { bookmark in
                let idString = bookmark.id.uuidString
                return [
                    "id": AnyJSON(idString),
                    "title": AnyJSON(bookmark.displayTitle),
                    "url": AnyJSON(bookmark.url.absoluteString),
                    "host": AnyJSON(bookmark.url.host ?? ""),
                    "tabId": AnyJSON(bookmark.tabID?.uuidString),
                    "isOpen": AnyJSON(bookmark.tabID != nil),
                    "isActive": AnyJSON(bookmark.tabID != nil && bookmark.tabID == selectedTabID),
                    "favicon": AnyJSON("bookmark:\(idString)"),
                ]
            })
        }

        static func execute(_ name: String, _ arg: AnyJSON?, in browser: BrowserState) -> Bool {
            guard let uuid = arg?.string.flatMap(UUID.init(uuidString:)) else {
                return ["openBookmark", "editBookmark", "copyBookmark", "removeBookmark"].contains(name)
            }
            switch name {
            case "openBookmark": browser.openBookmark(id: uuid)
            case "editBookmark": browser.promptToEditBookmarkURL(id: uuid)
            case "copyBookmark": browser.copyBookmarkURL(id: uuid)
            case "removeBookmark": browser.unpinBookmark(id: uuid)
            default: return false
            }
            return true
        }
    }

    @MainActor
    enum Page {
        static func encodeState(_ browser: BrowserState) -> AnyJSON {
            let tab = browser.activeTab
            let permissions = browser.activeMediaPermissionSnapshot
            let failureJSON: AnyJSON = tab?.pageFailure.map { failure in
                [
                    "title": AnyJSON(failure.title),
                    "message": AnyJSON(failure.message),
                    "detail": AnyJSON(failure.detail),
                    "url": AnyJSON(failure.url?.absoluteString ?? ""),
                    "isCertificateError": AnyJSON(failure.isCertificateError),
                ]
            } ?? .null
            return [
                "zoom": AnyJSON(Double(tab?.pageZoom ?? 1)),
                "zoomText": AnyJSON(tab?.pageZoomPercentText ?? "100%"),
                "zoomFlash": AnyJSON(browser.zoomHUD?.percentText),
                "security": AnyJSON(securityString(tab?.originSecurityState ?? .noPage)),
                "securityLabel": AnyJSON((tab?.originSecurityState ?? .noPage).accessibilityLabel),
                "securityIcon": AnyJSON((tab?.originSecurityState ?? .noPage).iconSystemName),
                "canSetPermissions": AnyJSON(permissions.hasActivePage),
                "camera": AnyJSON(permissions.isCameraAllowed),
                "microphone": AnyJSON(permissions.isMicrophoneAllowed),
                "find": ["query": AnyJSON(browser.findQuery), "matched": browser.findMatched.map(AnyJSON.bool) ?? .null,
                         "focus": AnyJSON(browser.findFocus)],
                "failed": AnyJSON(tab?.pageFailure != nil),
                "failure": failureJSON,
            ]
        }

        static func execute(_ name: String, _ arg: AnyJSON?, in browser: BrowserState) -> Bool {
            let text = arg?.string ?? ""
            let targetTabID = (arg?["tabId"]?.string ?? arg?.string).flatMap(UUID.init(uuidString:))
            switch name {
            case "back": browser.goBack(tabID: targetTabID)
            case "forward": browser.goForward(tabID: targetTabID)
            case "reload": browser.reloadOrStop(tabID: targetTabID)
            case "stop":
                let target = targetTabID.flatMap { id in browser.tabs.first { $0.id == id } } ?? browser.activeTab
                if target?.isLoading == true { browser.reloadOrStop(tabID: target?.id) }
            case "retry": browser.retryActivePageFailure(tabID: targetTabID)
            case "zoomIn": browser.zoomInActiveTab(tabID: targetTabID)
            case "zoomOut": browser.zoomOutActiveTab(tabID: targetTabID)
            case "resetZoom": browser.resetActiveTabZoom(tabID: targetTabID)
            case "copyLink": browser.copyActivePageLink(tabID: targetTabID)
            case "togglePermission":
                if let kind = BrowserMediaDeviceKind(rawValue: text) {
                    browser.toggleActivePageMediaPermission(kind)
                }
            case "find":
                let findTabID = arg?["tabId"]?.string.flatMap(UUID.init(uuidString:))
                browser.find(arg?["query"]?.string ?? text, backwards: arg?["backwards"]?.bool ?? false, tabID: findTabID)
            case "findNext": browser.findAgain(backwards: false, tabID: targetTabID)
            case "findPrevious": browser.findAgain(backwards: true, tabID: targetTabID)
            case "clearFind": browser.clearActiveFindSelection(tabID: targetTabID)
            case "evalPage":
                let code = arg?["code"]?.string ?? text
                let tabID = arg?["tabId"]?.string.flatMap(UUID.init(uuidString:))
                browser.evaluatePageJavaScript(code, tabID: tabID)
            default:
                return false
            }
            return true
        }

        private static func securityString(_ state: OriginSecurityState) -> String {
            switch state {
            case .noPage: "none"
            case .secure: "secure"
            case .local: "local"
            case .insecure: "insecure"
            case .certificateError: "certificateError"
            }
        }
    }

    @MainActor
    enum Profiles {
        static func encodeState(_ store: ProfileStore) -> AnyJSON {
            [
                "activeId": AnyJSON(store.activeProfileID),
                "activeName": AnyJSON(store.activeProfile.name),
                "items": .array(store.profiles.map { profile in
                    [
                        "id": AnyJSON(profile.id),
                        "name": AnyJSON(profile.name),
                        "icon": AnyJSON(profile.icon),
                        "accent": AnyJSON(profile.accentHex),
                        "isActive": AnyJSON(profile.id == store.activeProfileID),
                        "isDefault": AnyJSON(profile.isDefault),
                    ]
                }),
            ]
        }

        static func execute(_ name: String, _ arg: AnyJSON?) -> Bool {
            switch name {
            case "switchProfile":
                ProfileStore.shared.switchProfileConfirmingDownloads(to: arg?.string ?? "")
                return true
            default:
                return false
            }
        }
    }

    @MainActor
    enum Database {
        static func encodeState(_ browser: BrowserState) -> AnyJSON {
            let homePath = FileManager.default.homeDirectoryForCurrentUser.path
            let displayPath = browser.databasePath.hasPrefix(homePath + "/")
                ? "~" + browser.databasePath.dropFirst(homePath.count)
                : browser.databasePath
            return [
                "path": AnyJSON(browser.databasePath),
                "displayPath": AnyJSON(displayPath),
                "tables": .array(browser.databaseTables.map { table in
                    [
                        "name": AnyJSON(table.name),
                        "columns": .array(table.columns.map(AnyJSON.string)),
                        "rowCount": AnyJSON(table.rowCount),
                    ]
                }),
                "queries": .object(browser.databaseQueries.mapValues { result in
                    [
                        "sql": AnyJSON(result.sql),
                        "columns": .array(result.columns.map(AnyJSON.string)),
                        "rows": .array(result.rows.map(AnyJSON.object)),
                        "rowCount": AnyJSON(result.rowCount),
                        "truncated": AnyJSON(result.truncated),
                        "error": AnyJSON(result.error),
                    ]
                }),
                "kv": .object(browser.databaseKV.mapValues(AnyJSON.object)),
                "settings": .object(browser.databaseSettings.mapValues(AnyJSON.string)),
                "lastError": AnyJSON(browser.databaseLastError),
                "lastChanges": AnyJSON(browser.databaseLastChanges),
            ]
        }

        static func execute(_ name: String, _ arg: AnyJSON?, callerComponent: String = "", in browser: BrowserState) -> Bool {
            func isNamespaceAllowed(_ namespace: String) -> Bool {
                guard !callerComponent.isEmpty else { return true }
                let trimmed = namespace.trimmingCharacters(in: .whitespacesAndNewlines)
                return trimmed == LayoutDocument.baseType(callerComponent)
            }

            switch name {
            case "refreshDatabase":
                browser.refreshDatabaseState()
            case "queryDatabase":
                if let id = arg?["id"]?.string, let sql = arg?["sql"]?.string {
                    let params = arg?["params"]?.array ?? []
                    let limit = arg?["limit"]?.number.flatMap(Int.init(exactly:)) ?? 500
                    browser.runDatabaseQuery(id: id, sql: sql, params: params, limit: limit)
                }
            case "executeDatabase":
                if let sql = arg?["sql"]?.string ?? arg?.string {
                    let params = arg?["params"]?.array ?? []
                    let refreshQueryID = arg?["refreshQueryId"]?.string
                    browser.executeDatabaseSQL(sql, params: params, refreshQueryID: refreshQueryID)
                }
            case "clearDatabaseQuery":
                if let id = arg?.string {
                    browser.clearDatabaseQuery(id: id)
                }
            case "setDatabaseKV":
                if let namespace = arg?["namespace"]?.string,
                   let key = arg?["key"]?.string,
                   isNamespaceAllowed(namespace) {
                    browser.setDatabaseKV(namespace: namespace, key: key, value: arg?["value"] ?? .null)
                }
            case "removeDatabaseKV":
                if let namespace = arg?["namespace"]?.string,
                   let key = arg?["key"]?.string,
                   isNamespaceAllowed(namespace) {
                    browser.removeDatabaseKV(namespace: namespace, key: key)
                }
            case "clearDatabaseKV":
                if let namespace = arg?.string, isNamespaceAllowed(namespace) {
                    browser.clearDatabaseKV(namespace: namespace)
                }
            case "setDatabaseSetting":
                if let key = arg?["key"]?.string {
                    browser.setDatabaseSetting(key: key, value: arg?["value"]?.string ?? "")
                }
            case "openDatabaseFolder":
                browser.openDatabaseFolder()
            default:
                return false
            }
            return true
        }
    }

    @MainActor
    enum Passwords {
        static func encodeState(_ browser: BrowserState) -> AnyJSON {
            let currentOrigin = StoredLoginCredential.normalizedOrigin(for: browser.activeTab?.url)
            let matchingIDs = currentOrigin.map { origin in
                browser.loginCredentials
                    .filter { $0.normalizedOrigin == origin }
                    .map { AnyJSON($0.id.uuidString) }
            } ?? []
            return [
                "currentOrigin": AnyJSON(currentOrigin),
                "matchingIds": .array(matchingIDs),
                "lastError": AnyJSON(browser.passwordLastError),
                "items": .array(browser.loginCredentials.map { item in
                    [
                        "id": AnyJSON(item.id.uuidString),
                        "origin": AnyJSON(item.normalizedOrigin),
                        "scheme": AnyJSON(item.scheme),
                        "host": AnyJSON(item.host),
                        "displayHost": AnyJSON(item.displayHost),
                        "port": AnyJSON(item.port.map(Double.init)),
                        "username": AnyJSON(item.username),
                        "updatedAt": AnyJSON(item.updatedAt.timeIntervalSince1970 * 1000),
                        "lastUsedAt": AnyJSON(item.lastUsedAt.map { $0.timeIntervalSince1970 * 1000 }),
                    ]
                }),
            ]
        }

        static func execute(_ name: String, _ arg: AnyJSON?, in browser: BrowserState) -> Bool {
            switch name {
            case "refreshPasswords":
                browser.refreshLoginCredentials()
            case "savePassword":
                if let origin = arg?["origin"]?.string,
                   let password = arg?["password"]?.string {
                    let username = arg?["username"]?.string ?? ""
                    let usernameField = arg?["usernameFieldName"]?.string
                    let passwordField = arg?["passwordFieldName"]?.string
                    browser.saveLoginCredential(
                        origin: origin,
                        username: username,
                        password: password,
                        usernameFieldName: usernameField,
                        passwordFieldName: passwordField
                    )
                }
            case "fillPassword":
                if let id = arg?.string.flatMap(UUID.init(uuidString:)) {
                    browser.fillLoginCredential(id: id)
                }
            case "copyPassword":
                if let id = arg?.string.flatMap(UUID.init(uuidString:)) {
                    browser.copyLoginCredentialPassword(id: id)
                }
            case "copyPasswordUsername":
                if let id = arg?.string.flatMap(UUID.init(uuidString:)) {
                    browser.copyLoginCredentialUsername(id: id)
                }
            case "deletePassword":
                if let id = arg?.string.flatMap(UUID.init(uuidString:)) {
                    browser.deleteLoginCredential(id: id)
                }
            default:
                return false
            }
            return true
        }
    }

    @MainActor
    enum Settings {
        static func encodeState(_ browser: BrowserState, isDefaultBrowser: Bool) -> AnyJSON {
            [
                "bezelStyle": AnyJSON(browser.bezelStyle.rawValue),
                "bezelStyles": .array(BrowserBezelStyle.availableCases.map {
                    ["id": AnyJSON($0.rawValue), "label": AnyJSON($0.label)]
                }),
                "searchEngine": AnyJSON(browser.searchEngine.rawValue),
                "searchEngines": .array(BrowserSearchEngine.allCases.map {
                    ["id": AnyJSON($0.rawValue), "label": AnyJSON($0.label)]
                }),
                "isDefaultBrowser": AnyJSON(isDefaultBrowser),
                "downloadsFolder": AnyJSON(browser.downloadsDirectoryDisplayPath),
            ]
        }

        static func execute(
            _ name: String,
            _ arg: AnyJSON?,
            in browser: BrowserState,
            defaultBrowser: DefaultBrowserController
        ) -> Bool {
            let text = arg?.string ?? ""
            switch name {
            case "setBezelStyle":
                if let style = BrowserBezelStyle(rawValue: text) { browser.setBezelStyle(style) }
            case "setSearchEngine":
                if let engine = BrowserSearchEngine(rawValue: text) { browser.setSearchEngine(engine) }
            case "makeDefaultBrowser":
                defaultBrowser.setAsDefaultBrowser()
            default:
                return false
            }
            return true
        }
    }

    @MainActor
    enum Console {
        private static let timeFormatter: DateFormatter = {
            let formatter = DateFormatter()
            formatter.dateFormat = "HH:mm:ss.SSS"
            return formatter
        }()

        static func encodeState(_ browser: BrowserState) -> AnyJSON {
            .array(browser.consoleMessages.map { message in
                [
                    "id": AnyJSON(message.id.uuidString),
                    "level": AnyJSON(message.level),
                    "source": AnyJSON(message.source),
                    "message": AnyJSON(message.message),
                    "url": AnyJSON(message.url),
                    "time": AnyJSON(timeFormatter.string(from: message.date)),
                ]
            })
        }

        static func execute(_ name: String, _ arg: AnyJSON?, in browser: BrowserState) -> Bool {
            switch name {
            case "clearConsole":
                browser.clearConsoleMessages()
            case "copyConsole":
                let lines = browser.consoleMessages.map { message in
                    [timeFormatter.string(from: message.date), message.level.uppercased(), message.source,
                     message.message, message.url ?? ""].filter { !$0.isEmpty }.joined(separator: " ")
                }
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(lines.joined(separator: "\n"), forType: .string)
            default:
                return false
            }
            return true
        }
    }

    @MainActor
    enum Notices {
        static func encodeState(_ browser: BrowserState) -> AnyJSON {
            .array(browser.toasts.map { toast in
                [
                    "id": AnyJSON(toast.id.uuidString),
                    "kind": AnyJSON(toast.kind.rawValue),
                    "title": AnyJSON(toast.title),
                    "message": AnyJSON(toast.message),
                    "icon": AnyJSON(toast.iconSystemName),
                    "status": AnyJSON(toast.status.rawValue),
                    "progress": AnyJSON(toast.progressFraction.map { ($0 * 100).rounded() / 100 }),
                    "downloadId": AnyJSON(toast.downloadID?.uuidString),
                    "source": AnyJSON(toast.source),
                    "actions": .array(toast.actions.map { action in
                        [
                            "id": AnyJSON(action.id),
                            "label": AnyJSON(action.label),
                            "primary": AnyJSON(action.primary),
                            "destructive": AnyJSON(action.destructive),
                        ]
                    }),
                ]
            })
        }

        static func execute(_ name: String, _ arg: AnyJSON?, callerComponent: String = "", in browser: BrowserState) -> Bool {
            switch name {
            case "showNotice":
                let title = (arg?["title"]?.string ?? arg?.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let message = arg?["message"]?.string ?? ""
                guard !title.isEmpty || !message.isEmpty else { return true }
                let icon = arg?["icon"]?.string?.nonEmpty ?? "bell.fill"
                let status = arg?["status"]?.string.flatMap(BrowserToastStatus.init(rawValue:)) ?? .info
                let duration = arg?["duration"]?.number
                let source = arg?["source"]?.string?.nonEmpty
                let tag = arg?["id"]?.string?.nonEmpty
                let parsedActions: [BrowserNoticeAction] = (arg?["actions"]?.array ?? []).enumerated().compactMap { index, entry in
                    guard let label = entry["label"]?.string?.nonEmpty else { return nil }
                    let actionID = entry["id"]?.string?.nonEmpty ?? String(index)
                    var pieceActions: [PieceAction] = []
                    if let rawActions = entry["actions"],
                       let data = try? JSONEncoder().encode(rawActions),
                       let decoded = try? JSONDecoder().decode([PieceAction].self, from: data) {
                        pieceActions = decoded
                    }
                    return BrowserNoticeAction(
                        id: actionID,
                        label: label,
                        primary: entry["primary"]?.bool ?? false,
                        destructive: entry["destructive"]?.bool ?? false,
                        actions: pieceActions
                    )
                }
                browser.showCustomNotice(
                    tag: tag,
                    title: title,
                    message: message,
                    iconSystemName: icon,
                    status: status,
                    duration: duration,
                    source: source,
                    sourceComponent: callerComponent,
                    actions: parsedActions
                )
            case "dismissNotice":
                if let uuid = arg?.string.flatMap(UUID.init(uuidString:)) {
                    browser.dismissToast(id: uuid)
                }
            case "respondNotice":
                if let id = arg?["id"]?.string.flatMap(UUID.init(uuidString:)),
                   let actionID = arg?["actionId"]?.string {
                    browser.respondNotice(id: id, actionID: actionID)
                }
            case "setNoticeField":
                if let id = arg?["id"]?.string.flatMap(UUID.init(uuidString:)), let field = arg?["field"]?.string {
                    browser.setNoticeField(id: id, field: field, value: arg?["value"]?.string ?? "")
                }
            case "clearNotices":
                browser.clearNotices()
            default:
                return false
            }
            return true
        }
    }

    @MainActor
    enum Window {
        static func execute(_ name: String, _ arg: AnyJSON?, in browser: BrowserState) -> Bool {
            // Aria follows the system's appearance and accent color, so this no longer does anything.
            // It's still accepted so add-ons written for older versions don't fail.
            name == "setAccent"
        }
    }

    /// The address being typed. Address fields write it; list providers like Suggestions read it.
    @MainActor
    enum Address {
        static func encodeState(_ browser: BrowserState) -> AnyJSON {
            let address = browser.address
            return [
                "editing": AnyJSON(address.isEditing),
                "mode": AnyJSON(address.mode.rawValue),
                // What the field shows; `query` is what was typed, which lists filter by.
                "text": AnyJSON(address.shown),
                "query": AnyJSON(address.text),
                "focus": AnyJSON(address.focus),
                // The tab that was active when editing started.
                "tabId": AnyJSON(address.tabID?.uuidString),
            ]
        }

        static func execute(_ name: String, _ arg: AnyJSON?, in browser: BrowserState) -> Bool {
            switch name {
            case "typeAddress": browser.typeAddress(arg?.string ?? "")
            case "previewAddress": browser.previewAddress(arg?.string)
            default: return false
            }
            return true
        }
    }

    @MainActor
    enum Clipboard {
        static func execute(_ name: String, _ arg: AnyJSON?) -> Bool {
            guard name == "copy" else { return false }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(arg?.string ?? "", forType: .string)
            return true
        }
    }
}

// MARK: List rows

/// What each list shows, one entry per row. Parts show its `title`, `message`, `icon`, `favicon`, `badge`,
/// `source`, `progress`, `actions` and `fields`. A row also says what clicking it does (`tap`), what its
/// close button and icon do (`close`, `iconTap`), its right-click menu (`menu`) and what dragging it
/// carries (`drag`). `active` marks the current tab, bookmark or profile.
@MainActor
enum ListRows {
    static func command(_ name: String, _ arg: AnyJSON = .null) -> AnyJSON { ["command": AnyJSON(name), "arg": arg] }

    static func menuItem(_ label: String, icon: String? = nil, _ command: String, _ arg: AnyJSON = .null,
                         destructive: Bool = false, enabled: Bool = true) -> AnyJSON {
        ["label": AnyJSON(label), "icon": AnyJSON(icon), "command": AnyJSON(command), "arg": arg,
         "destructive": AnyJSON(destructive), "enabled": AnyJSON(enabled)]
    }

    static let divider: AnyJSON = ["divider": true]

    static func action(_ id: String, _ label: String, primary: Bool = false, destructive: Bool = false,
                       _ command: String, _ arg: AnyJSON) -> AnyJSON {
        ["id": AnyJSON(id), "label": AnyJSON(label), "primary": AnyJSON(primary), "destructive": AnyJSON(destructive),
         "command": AnyJSON(command), "arg": arg]
    }

    /// The rows a list of `source` shows, at most `limit` of them. Provided lists' rows come from their
    /// providers instead, so this has none for them.
    static func rows(_ source: ListSource, browser: BrowserState, limit: Int) -> [AnyJSON] {
        let limit = max(0, limit)
        switch source {
        case .notices: return Array(notices(browser).prefix(limit))
        case .downloads: return Array(downloads(browser).prefix(limit))
        case .component: return []
        case .tabs: return tabs(browser, limit: limit)
        case .bookmarks: return bookmarks(browser, limit: limit)
        case .history: return history(browser, limit: limit)
        case .profiles: return Array(profiles().prefix(limit))
        case .autofill: return Array(autofill(browser).prefix(limit))
        case .video: return Array(video(browser).prefix(limit))
        }
    }

    /// The autofill list under the field being typed in: passkeys, saved logins or a strong password, and
    /// a link to the saved passwords.
    static func autofill(_ browser: BrowserState) -> [AnyJSON] {
        guard let overlay = browser.autofillOverlay else { return [] }
        return overlay.rows.enumerated().map { index, row in
            let icon = switch row.kind {
            case "passkey": "person.badge.key.fill"
            case "manage": "ellipsis.circle"
            default: "key.fill"
            }
            var item: [String: AnyJSON] = [
                "id": AnyJSON("\(row.kind)-\(index)"), "kind": AnyJSON(row.kind), "icon": AnyJSON(icon),
                "title": AnyJSON(row.title), "tap": command("autofillChoose", AnyJSON(index)),
            ]
            if !row.message.isEmpty { item["message"] = AnyJSON(row.message) }
            if index == overlay.selected { item["selected"] = true }
            return .object(item)
        }
    }

    /// The control over the video under the pointer, as one row.
    static func video(_ browser: BrowserState) -> [AnyJSON] {
        guard let overlay = browser.videoOverlay else { return [] }
        var item: [String: AnyJSON] = [
            "id": AnyJSON("video-\(overlay.videoID)"), "kind": "video",
            "speed": AnyJSON(String(format: "%.2f×", overlay.speed)),
            "canPictureInPicture": AnyJSON(overlay.canPictureInPicture),
        ]
        for action in ["slower", "faster", "toggle", "pip", "back", "forward"] {
            item[action] = command("videoControl", AnyJSON(action))
        }
        return [.object(item)]
    }

    /// What can be done with a download right now: open or reveal it once finished, cancel it while it
    /// downloads, retry it once failed.
    static func downloadActions(_ download: BrowserDownload) -> [AnyJSON] {
        let id = AnyJSON(download.id.uuidString)
        switch download.status {
        case .finished:
            return [action("reveal", "Reveal", "revealDownload", id), action("open", "Open", primary: true, "openDownload", id)]
        case .inProgress where download.canCancel:
            return [action("cancel", "Cancel", "cancelDownload", id)]
        case .failed where download.canRetry:
            return [action("retry", "Retry", "retryDownload", id)]
        default:
            return []
        }
    }

    static func downloadMenu(_ download: BrowserDownload) -> AnyJSON {
        let id = AnyJSON(download.id.uuidString)
        var items: [AnyJSON] = []
        if download.canCancel { items.append(menuItem("Cancel", "cancelDownload", id)) }
        if download.canRetry { items.append(menuItem("Retry", "retryDownload", id)) }
        items += [
            menuItem("Open", "openDownload", id, enabled: download.status == .finished),
            menuItem("Show in Finder", icon: "folder", "revealDownload", id),
            divider,
            menuItem("Copy File Path", "copyDownloadPath", id),
            menuItem("Copy Source URL", "copyDownloadSource", id, enabled: download.sourceURL != nil),
        ]
        return .array(items)
    }

    static func notices(_ browser: BrowserState) -> [AnyJSON] {
        let encoded = AriaSDK.Notices.encodeState(browser).array ?? []
        return zip(browser.toasts, encoded).map { toast, json in
            guard case .object(var row) = json else { return json }
            row["close"] = command("dismissNotice", AnyJSON(toast.id.uuidString))
            row["fields"] = .array(toast.fields.map { field in
                ["id": AnyJSON(field.id), "placeholder": AnyJSON(field.placeholder),
                 "value": AnyJSON(field.secure ? "" : field.value), "secure": AnyJSON(field.secure)]
            })
            if toast.kind == .download, toast.actions.isEmpty,
               let download = browser.downloads.first(where: { $0.id == toast.downloadID }) {
                row["actions"] = .array(downloadActions(download))
            }
            return .object(row)
        }
    }

    static func downloads(_ browser: BrowserState) -> [AnyJSON] {
        AriaSDK.Downloads.listItems(browser).enumerated().map { index, json in
            guard case .object(var row) = json, index < browser.downloads.count else { return json }
            let download = browser.downloads[index]
            row["actions"] = .array(downloadActions(download))
            row["menu"] = downloadMenu(download)
            if download.status == .finished { row["tap"] = command("openDownload", AnyJSON(download.id.uuidString)) }
            return .object(row)
        }
    }

    static func tabs(_ browser: BrowserState, limit: Int) -> [AnyJSON] {
        let bookmarkedTabIDs = Set(browser.bookmarks.compactMap(\.tabID))
        let bookmarkedURLs = browser.bookmarks.map(\.url)
        let visibleTabs = browser.tabs.filter { !bookmarkedTabIDs.contains($0.id) }
        return visibleTabs.prefix(limit).map { tab in
            let idString = tab.id.uuidString
            let id = AnyJSON(idString)
            let bookmarked = bookmarkedTabIDs.contains(tab.id)
                || (tab.url.map { url in bookmarkedURLs.contains { BrowserNavigation.isSameBookmarkPage($0, url) } } ?? false)
            let sound = tab.isPlayingAudio || tab.isMuted
            var menu: [AnyJSON] = [
                bookmarked ? menuItem("Unpin", icon: "pin.slash", "unpinTab", id) : menuItem("Bookmark", icon: "bookmark", "bookmarkTab", id),
            ]
            if sound { menu.append(menuItem(tab.isMuted ? "Unmute Tab" : "Mute Tab", "muteTab", id)) }
            menu += [
                divider,
                menuItem("Copy Link", icon: "link", "copy", AnyJSON(tab.addressText), enabled: !tab.addressText.isEmpty),
                menuItem("Reopen Closed Tab", icon: "arrow.uturn.backward", "reopenTab"),
                menuItem("Close Tab", icon: "xmark", "closeTab", id),
            ]
            return [
                "id": id, "kind": "tab", "tabId": id,
                "title": AnyJSON(tab.displayTitle), "message": AnyJSON(tab.url?.host ?? tab.displaySubtitle),
                "favicon": AnyJSON("tab:\(idString)"), "url": AnyJSON(tab.addressText),
                "icon": AnyJSON(sound ? (tab.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill") : nil),
                "active": AnyJSON(tab.id == browser.selectedTabID), "isLoading": AnyJSON(tab.isLoading),
                "help": AnyJSON(tab.addressText.isEmpty ? tab.displayTitle : "\(tab.displayTitle)\n\(tab.addressText)"),
                "tap": command("selectTab", id),
                "close": command("closeTab", id), "closeOnHover": true,
                "iconTap": sound ? command("muteTab", id) : .null,
                "drag": AnyJSON("tab:\(idString)"),
                "menu": .array(menu),
            ]
        }
    }

    static func bookmarks(_ browser: BrowserState, limit: Int) -> [AnyJSON] {
        let selectedTabID = browser.selectedTabID
        return browser.bookmarks.prefix(limit).map { bookmark in
            let idString = bookmark.id.uuidString
            let id = AnyJSON(idString)
            let tabID = bookmark.tabID.map { AnyJSON($0.uuidString) }
            var menu: [AnyJSON] = [
                menuItem("Open Bookmark", "openBookmark", id),
                menuItem("Edit URL…", icon: "pencil", "editBookmark", id),
                menuItem("Copy URL", icon: "link", "copyBookmark", id),
            ]
            if let tabID { menu.append(menuItem("Close Tab", icon: "xmark", "closeTab", tabID)) }
            menu += [divider, menuItem("Remove Bookmark", icon: "trash", "removeBookmark", id, destructive: true)]
            return [
                "id": id, "kind": "bookmark", "tabId": tabID ?? .null,
                "title": AnyJSON(bookmark.displayTitle), "message": AnyJSON(bookmark.url.host ?? ""),
                "favicon": AnyJSON("bookmark:\(idString)"), "url": AnyJSON(bookmark.url.absoluteString),
                "active": AnyJSON(bookmark.tabID != nil && bookmark.tabID == selectedTabID), "dim": AnyJSON(bookmark.tabID == nil),
                "help": AnyJSON("\(bookmark.displayTitle)\n\(bookmark.url.absoluteString)"),
                "tap": command("openBookmark", id),
                "close": tabID.map { command("closeTab", $0) } ?? .null, "closeOnHover": true,
                "menu": .array(menu),
            ]
        }
    }

    private static let ageFormatter: RelativeDateTimeFormatter = {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .abbreviated
        return formatter
    }()

    private static var cachedHistoryKey: (profileID: String, revision: UInt64)?
    private static var cachedUniqueVisits: [BrowserHistoryVisit] = []

    static func history(_ browser: BrowserState, limit: Int) -> [AnyJSON] {
        let key = (browser.activeProfileID, browser.historyRevision)
        let visits: [BrowserHistoryVisit]
        if let cachedHistoryKey, cachedHistoryKey == key {
            visits = cachedUniqueVisits
        } else {
            var seen = Set<URL>()
            visits = browser.historyVisits.sorted { $0.visitedAt > $1.visitedAt }.filter { seen.insert($0.url).inserted }
            cachedHistoryKey = key
            cachedUniqueVisits = visits
        }
        let now = Date()
        return visits.prefix(limit).map { visit in
            let url = AnyJSON(visit.url.absoluteString)
            return [
                "id": AnyJSON(String(visit.id)), "kind": "visit",
                "title": AnyJSON(visit.displayTitle), "message": AnyJSON(visit.displayURL),
                "favicon": AnyJSON("historyVisit:\(visit.id)"), "url": url,
                "badge": AnyJSON(ageFormatter.localizedString(for: visit.visitedAt, relativeTo: now)),
                "help": AnyJSON("\(visit.displayTitle)\n\(visit.url.absoluteString)"),
                "tap": command("newTab", url),
                "menu": [
                    menuItem("Open in New Tab", icon: "plus", "newTab", url),
                    menuItem("Open in Current Tab", icon: "arrow.forward", "navigate", url),
                    divider,
                    menuItem("Copy Link", icon: "link", "copy", url),
                ],
            ]
        }
    }

    static func profiles() -> [AnyJSON] {
        let store = ProfileStore.shared
        return store.profiles.map { profile in
            let id = AnyJSON(profile.id)
            return [
                "id": id, "kind": "profile",
                "title": AnyJSON(profile.name), "icon": AnyJSON(profile.icon.isEmpty ? "person.crop.circle" : profile.icon),
                "active": AnyJSON(profile.id == store.activeProfileID),
                "tap": command("switchProfile", id),
            ]
        }
    }
}
