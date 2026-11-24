import AppKit
import Foundation

/// Structured SDK layer exposing browser capabilities (downloads, history, tabs,
/// bookmarks, page, settings, scripts, console, notices, clipboard) to component
/// add-ons with centralized security policy and memoized state encoding.
@MainActor
final class AriaSDK {

    // MARK: Security & Capability Policy

    enum Policy {
        /// Host-critical commands that add-ons cannot hijack when invoked from menus or built-in keybinds.
        static let protectedHostCommands: Set<String> = ["customize", "settings"]

        /// Commands that require an explicit pointer click (never keyboard, input change, or lifecycle).
        static let pointerOnlyCommands: Set<String> = ["openDownload"]

        /// Commands that interact with Finder / OS settings / modal prompts and reject lifecycle or input changes.
        static let interactiveOnlyCommands: Set<String> = [
            "revealDownload",
            "openDownloadsFolder",
            "openScriptsFolder",
            "makeDefaultBrowser",
            "editBookmark",
        ]

        /// Add-on-provided UI commands that have no native fallback unless an active component handles them.
        static let addonOnlyCommands: Set<String> = [
            "find",
            "editAddress",
            "console",
            "history",
            "downloads",
            "quickSettings",
        ]

        static func isAllowed(_ command: String, origin: ActionOrigin) -> Bool {
            if pointerOnlyCommands.contains(command) {
                return origin == .userAction
            }
            if interactiveOnlyCommands.contains(command) {
                return origin != .lifecycle && origin != .inputChange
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

    // MARK: State Assembly

    func state(for browser: BrowserState, isDefaultBrowser: Bool, uses: Set<String>, includeHistoryData: Bool = true) -> RuntimeState {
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
            "appearance": [
                "dark": AnyJSON(!browser.accentPrefersDarkForeground),
                "accent": AnyJSON(browser.accentColorHex),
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
        if uses.contains("scripts") {
            sections["scripts"] = Scripts.encodeState(browser)
        }
        if uses.contains("console") {
            sections["console"] = Console.encodeState(browser)
        }
        if uses.contains("notices") {
            sections["notices"] = Notices.encodeState(browser)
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

    // MARK: Favicons

    func favicon(_ token: String, in browser: BrowserState) -> NSImage? {
        let parts = token.split(separator: ":", maxSplits: 1).map(String.init)
        guard parts.count == 2 else { return nil }
        let value = parts[1]
        switch parts[0] {
        case "tab":
            return browser.tabs.first { $0.id.uuidString == value }?.favicon
        case "bookmark":
            guard let bookmark = browser.bookmarks.first(where: { $0.id.uuidString == value }) else { return nil }
            return bookmark.favicon ?? bookmark.tabID.flatMap { id in browser.tabs.first { $0.id == id }?.favicon }
        case "site":
            return browser.autocompleteSites.first { $0.host == value }?.favicon
        case "page":
            return browser.autocompletePages.first { $0.url.absoluteString == value }?.favicon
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

    // MARK: Command Dispatch

    @discardableResult
    func execute(
        _ name: String,
        _ arg: AnyJSON?,
        in browser: BrowserState,
        defaultBrowser: DefaultBrowserController
    ) -> Bool {
        if Page.execute(name, arg, in: browser) { return true }
        if Tabs.execute(name, arg, in: browser) { return true }
        if Bookmarks.execute(name, arg, in: browser) { return true }
        if Downloads.execute(name, arg, in: browser) { return true }
        if History.execute(name, arg, in: browser) { return true }
        if Settings.execute(name, arg, in: browser, defaultBrowser: defaultBrowser) { return true }
        if Scripts.execute(name, arg, in: browser) { return true }
        if Console.execute(name, arg, in: browser) { return true }
        if Notices.execute(name, arg, in: browser) { return true }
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
            .array(browser.visibleTabs.map { tab in
                [
                    "id": AnyJSON(tab.id.uuidString),
                    "title": AnyJSON(tab.displayTitle),
                    "url": AnyJSON(tab.addressText),
                    "host": AnyJSON(tab.url?.host ?? ""),
                    "subtitle": AnyJSON(tab.displaySubtitle),
                    "isActive": AnyJSON(tab.id == browser.selectedTabID),
                    "isLoading": AnyJSON(tab.isLoading),
                    "isAudible": AnyJSON(tab.isPlayingAudio),
                    "isMuted": AnyJSON(tab.isMuted),
                    "isBookmarked": AnyJSON(browser.isTabBookmarked(id: tab.id)),
                    "favicon": AnyJSON("tab:\(tab.id.uuidString)"),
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
            .array(browser.bookmarks.map { bookmark in
                [
                    "id": AnyJSON(bookmark.id.uuidString),
                    "title": AnyJSON(bookmark.displayTitle),
                    "url": AnyJSON(bookmark.url.absoluteString),
                    "host": AnyJSON(bookmark.url.host ?? ""),
                    "tabId": AnyJSON(bookmark.tabID?.uuidString),
                    "isOpen": AnyJSON(bookmark.tabID != nil),
                    "isActive": AnyJSON(browser.isBookmarkActive(id: bookmark.id)),
                    "favicon": AnyJSON("bookmark:\(bookmark.id.uuidString)"),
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
                "find": ["query": AnyJSON(browser.findQuery), "matched": browser.findMatched.map(AnyJSON.bool) ?? .null],
                "failed": AnyJSON(tab?.pageFailure != nil),
            ]
        }

        static func execute(_ name: String, _ arg: AnyJSON?, in browser: BrowserState) -> Bool {
            let text = arg?.string ?? ""
            switch name {
            case "back": browser.goBack()
            case "forward": browser.goForward()
            case "reload": browser.reloadOrStop()
            case "stop": if browser.activeTab?.isLoading == true { browser.reloadOrStop() }
            case "retry": browser.retryActivePageFailure()
            case "zoomIn": browser.zoomInActiveTab()
            case "zoomOut": browser.zoomOutActiveTab()
            case "resetZoom": browser.resetActiveTabZoom()
            case "copyLink": browser.copyActivePageLink()
            case "togglePermission":
                if let kind = BrowserMediaDeviceKind(rawValue: text) {
                    browser.toggleActivePageMediaPermission(kind)
                }
            case "find":
                browser.find(arg?["query"]?.string ?? text, backwards: arg?["backwards"]?.bool ?? false)
            case "findNext": browser.findAgain(backwards: false)
            case "findPrevious": browser.findAgain(backwards: true)
            case "clearFind": browser.clearActiveFindSelection()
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
                "passwordAutofill": AnyJSON(browser.isPasswordAutofillEnabled),
                "passwordSavePrompt": AnyJSON(browser.isPasswordSavePromptEnabled),
                "removeQuarantine": AnyJSON(browser.isDownloadQuarantineRemovalEnabled),
                "isDefaultBrowser": AnyJSON(isDefaultBrowser),
                "downloadsFolder": AnyJSON(browser.downloadsDirectoryDisplayPath),
                "scriptsFolder": AnyJSON(browser.userScriptsDirectoryDisplayPath),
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
            case "setPasswordAutofill":
                browser.setPasswordAutofillEnabled(arg?.bool ?? !browser.isPasswordAutofillEnabled)
            case "setPasswordSavePrompt":
                browser.setPasswordSavePromptEnabled(arg?.bool ?? !browser.isPasswordSavePromptEnabled)
            case "makeDefaultBrowser":
                defaultBrowser.setAsDefaultBrowser()
            default:
                return false
            }
            return true
        }
    }

    @MainActor
    enum Scripts {
        static func encodeState(_ browser: BrowserState) -> AnyJSON {
            .array(browser.userScripts.map { script in
                var entry: [String: AnyJSON] = [
                    "id": AnyJSON(script.id),
                    "name": AnyJSON(script.displayName),
                    "enabled": AnyJSON(script.isEnabled),
                ]
                if let item = script.sidebarItem {
                    entry["button"] = ["icon": AnyJSON(item.systemName), "label": AnyJSON(item.label)]
                }
                return .object(entry)
            })
        }

        static func execute(_ name: String, _ arg: AnyJSON?, in browser: BrowserState) -> Bool {
            switch name {
            case "runScript":
                browser.performUserScriptSidebarAction(id: arg?.string ?? "")
            case "setScriptEnabled":
                if let id = arg?["id"]?.string, let enabled = arg?["enabled"]?.bool {
                    browser.setUserScriptEnabled(id: id, isEnabled: enabled)
                }
            case "reloadScripts":
                browser.refreshUserScripts()
            case "openScriptsFolder":
                browser.openUserScriptsFolder()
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
            .array(browser.toasts.filter { $0.kind == .download }.map { toast in
                [
                    "id": AnyJSON(toast.id.uuidString),
                    "title": AnyJSON(toast.title),
                    "message": AnyJSON(toast.message),
                    "icon": AnyJSON(toast.iconSystemName),
                    "status": AnyJSON(statusString(toast.status)),
                    "progress": AnyJSON(toast.progressFraction.map { ($0 * 100).rounded() / 100 }),
                    "downloadId": AnyJSON(toast.downloadID?.uuidString),
                ]
            })
        }

        static func execute(_ name: String, _ arg: AnyJSON?, in browser: BrowserState) -> Bool {
            guard name == "dismissNotice" else { return false }
            if let uuid = arg?.string.flatMap(UUID.init(uuidString:)),
               browser.toasts.contains(where: { $0.id == uuid && $0.kind == .download }) {
                browser.dismissToast(id: uuid)
            }
            return true
        }

        private static func statusString(_ status: BrowserToastStatus) -> String {
            switch status {
            case .pending: "pending"
            case .success: "success"
            case .failure: "failure"
            }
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
