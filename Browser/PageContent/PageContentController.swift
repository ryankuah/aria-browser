import AppKit
import CryptoKit
import LocalAuthentication
import OSLog
import WebKit

typealias PageReply = @MainActor @Sendable (Any?, String?) -> Void

/// Requests from pages that are waiting on an answer, and what autofill remembers between pages.
@MainActor
final class PageContentRuntime {
    struct PasskeyRequest {
        let pageRequestID: String
        let tabID: BrowserTab.ID
        let rpID: String
        let origin: String
        let challenge: Data
        let allow: Set<String>
        /// Waits for a passkey to be picked from the autofill list, as `mediation: "conditional"` asks.
        let isConditional: Bool
        let reply: PageReply
        var cardID: BrowserToast.ID?
    }

    weak var browser: BrowserState?
    fileprivate var passkeyRequests: [String: PasskeyRequest] = [:]
    /// The username typed on the first page of a two-step sign in, by tab and origin.
    fileprivate var lastUsernames: [String: (name: String, at: Date)] = [:]
    /// The save-password card showing for each origin.
    fileprivate var saveCards: [String: BrowserToast.ID] = [:]
    /// The frame each page content script runs in, by the token it sends.
    fileprivate var frames: [String: WKFrameInfo] = [:]
    fileprivate var autofillTicket = 0
    fileprivate var cachedOriginLogins: (origin: String, logins: [StoredLoginCredential])?
    fileprivate var autofillHide: Task<Void, Never>?
    fileprivate var videoHide: Task<Void, Never>?
    fileprivate var isPointerOverAutofill = false
    fileprivate var isPointerOverVideo = false
    /// The field lost focus while the pointer was on the list; hide it once the pointer leaves.
    fileprivate var hidesAutofillOnExit = false

    fileprivate func finish(_ key: String, _ payload: [String: Any]) {
        guard let request = passkeyRequests.removeValue(forKey: key) else { return }
        if let cardID = request.cardID { browser?.dismissToast(id: cardID) }
        request.reply(payload, nil)
    }

    fileprivate func conditionalRequest(for tabID: BrowserTab.ID) -> (key: String, request: PasskeyRequest)? {
        passkeyRequests.first { $0.value.tabID == tabID && $0.value.isConditional }.map { ($0.key, $0.value) }
    }

    /// Ends a tab's passkey requests, when its page goes away or it starts another.
    func cancelPasskeys(tabID: BrowserTab.ID) {
        for (key, request) in passkeyRequests where request.tabID == tabID {
            finish(key, PageContentErrors.notAllowed)
        }
    }

    func cancel(tabID: BrowserTab.ID) {
        cancelPasskeys(tabID: tabID)
        let prefix = tabID.uuidString + "|"
        lastUsernames = lastUsernames.filter { !$0.key.hasPrefix(prefix) }
        forgetFrames(tabID: tabID)
    }

    /// Forgets a tab's frames, as its page goes away.
    func forgetFrames(tabID: BrowserTab.ID) {
        guard let webView = browser?.tabs.first(where: { $0.id == tabID })?.webView else { return }
        frames = frames.filter { $0.value.webView != nil && $0.value.webView !== webView }
    }

    func cancelAll() {
        for key in Array(passkeyRequests.keys) { finish(key, PageContentErrors.notAllowed) }
        lastUsernames = [:]
        saveCards = [:]
        frames = [:]
        autofillHide?.cancel()
        videoHide?.cancel()
    }
}

/// The autofill list showing under a field. `rect` is the field, in the tab's page, in CSS pixels.
struct AutofillOverlay: Equatable {
    struct Row: Equatable {
        /// "login", "passkey", "generate" or "manage".
        var kind: String
        var id: String
        var title: String
        var message: String
    }

    let tabID: BrowserTab.ID
    /// The frame script that asked for it.
    let token: String
    let origin: String?
    var rect: CGRect
    var rows: [Row]
    /// The row the arrow keys are on, or -1.
    var selected = -1
}

/// The control showing over a video. `rect` is the video, in the tab's page, in CSS pixels.
struct VideoOverlay: Equatable {
    let tabID: BrowserTab.ID
    let token: String
    let videoID: String
    var rect: CGRect
    var speed: Double
    var canPictureInPicture: Bool
}

enum PageContentErrors {
    static func error(_ name: String, _ message: String) -> [String: Any] {
        ["error": ["name": name, "message": message]]
    }

    static var notAllowed: [String: Any] { error("NotAllowedError", "The operation either timed out or was not allowed.") }
}

/// Receives messages from the autofill, video and passkey scripts, and answers them.
final class PageContentMessageHandler: NSObject, WKScriptMessageHandlerWithReply {
    weak var browser: BrowserState?

    init(browser: BrowserState) {
        self.browser = browser
    }

    func userContentController(
        _ userContentController: WKUserContentController,
        didReceive message: WKScriptMessage,
        replyHandler: @escaping @MainActor @Sendable (Any?, String?) -> Void
    ) {
        guard let browser,
              let webView = message.webView,
              let tab = browser.tab(for: webView),
              let body = message.body as? [String: Any],
              let type = body["type"] as? String else {
            replyHandler(nil, nil)
            return
        }
        if message.name == PageContentScripts.passkeyHandlerName {
            browser.handlePasskeyMessage(type, body, frame: message.frameInfo, tab: tab, reply: replyHandler)
        } else {
            browser.handlePageContentMessage(type, body, frame: message.frameInfo, tab: tab, reply: replyHandler)
        }
    }
}

extension BrowserState {
    // MARK: - Settings

    func updatePageContentSettings(_ change: (inout PageContentSettings) -> Void) {
        var next = pageContentSettings
        change(&next)
        next.defaultVideoSpeed = PageContentSettings.clampedSpeed(next.defaultVideoSpeed)
        guard next != pageContentSettings else { return }
        Task { [persistence] in
            await AddonServiceBridge.saveSetting(key: PageContentSettings.settingKey, value: next.encoded, fallback: persistence)
        }
        for browser in BrowserWindowCoordinator.shared.browsers where browser.activeProfileID == activeProfileID {
            browser.adoptPageContentSettings(next)
        }
    }

    private func adoptPageContentSettings(_ settings: PageContentSettings) {
        let previous = pageContentSettings
        guard settings != previous else { return }
        pageContentSettings = settings
        if !settings.passkeysEnabled {
            for tab in tabs { pageContentRuntime.cancelPasskeys(tabID: tab.id) }
        }
        // Only rebuild WKUserScripts on open tabs when passkeys injection changes or non-speed settings change;
        // speed-only updates (e.g. clicking +/- with remembersVideoSpeed) are already applied live below.
        var previousWithoutSpeed = previous
        var nextWithoutSpeed = settings
        previousWithoutSpeed.defaultVideoSpeed = 1
        nextWithoutSpeed.defaultVideoSpeed = 1
        if previousWithoutSpeed != nextWithoutSpeed {
            applyPageScriptsToOpenTabs()
        }
        let update = PageContentScripts.liveUpdate(settings)
        for tab in tabs {
            tab.webView.evaluateJavaScript(update, in: nil, in: PageContentScripts.world) { _ in }
        }
    }

    /// Reloads the saved passkeys and never-save sites, which another window may have changed.
    func refreshPageContentData() {
        let generation = profileGeneration
        Task { @MainActor [weak self, persistence] in
            let passkeys = await AddonServiceBridge.loadPasskeys(fallback: persistence)
            let never = await AddonServiceBridge.loadNeverSaveOrigins(fallback: persistence)
            guard let self, self.profileGeneration == generation else { return }
            self.passkeys = passkeys
            self.neverSaveOrigins = never
        }
        refreshLoginCredentials()
    }

    func setNeverSave(origin: String, _ isNeverSaved: Bool) {
        if isNeverSaved {
            if !neverSaveOrigins.contains(origin) { neverSaveOrigins = (neverSaveOrigins + [origin]).sorted() }
        } else {
            neverSaveOrigins.removeAll { $0 == origin }
        }
        Task { [persistence] in await AddonServiceBridge.setNeverSave(origin: origin, isNeverSaved, fallback: persistence) }
    }

    func deletePasskey(id: String) {
        passkeys.removeAll { $0.id == id }
        Task { [persistence] in await AddonServiceBridge.deletePasskey(id: id, fallback: persistence) }
    }

    // MARK: - Autofill and video messages

    func handlePageContentMessage(
        _ type: String,
        _ body: [String: Any],
        frame: WKFrameInfo,
        tab: BrowserTab,
        reply: @escaping PageReply
    ) {
        let origin = Self.loginOrigin(of: frame)
        let token = (body["token"] as? String).flatMap { $0.isEmpty || $0.count > 64 ? nil : $0 }
        if let token { pageContentRuntime.frames[token] = frame }
        switch type {
        case "autofill":
            guard let token, let rect = Self.rect(body["rect"]) else { return reply(["count": 0], nil) }
            pageContentRuntime.autofillTicket &+= 1
            let ticket = pageContentRuntime.autofillTicket
            let kind = (body["kind"] as? String) ?? "username"
            let typed = ((body["typed"] as? String) ?? "").lowercased()
            let maxLength = (body["maxLength"] as? Int) ?? -1
            Task { @MainActor in
                let matches = await self.autofillRows(kind: kind, typed: typed, maxLength: maxLength, origin: origin,
                                                   frame: frame, tab: tab)
                guard ticket == self.pageContentRuntime.autofillTicket else { return reply(["count": 0], nil) }
                let list = LayoutStore.shared.document.pagePanels
                    .first(where: { PageContentLayout.anchor(of: $0) == .field })?
                    .children.first(where: \.isList)
                let rows = Array(matches.prefix(max(0, list?.listSettings.limit ?? 0)))
                self.pageContentRuntime.autofillHide?.cancel()
                if rows.isEmpty || tab.id != self.selectedTabID {
                    if self.autofillOverlay?.token == token { self.autofillOverlay = nil }
                    return reply(["count": 0], nil)
                }
                self.autofillOverlay = AutofillOverlay(tabID: tab.id, token: token, origin: origin, rect: rect, rows: rows)
                reply(["count": rows.count], nil)
            }
        case "autofillMove":
            reply(nil, nil)
            guard let rect = Self.rect(body["rect"]), autofillOverlay?.token == token, autofillOverlay?.rect != rect else { return }
            autofillOverlay?.rect = rect
        case "autofillSelect":
            reply(nil, nil)
            guard autofillOverlay?.token == token, let index = body["index"] as? Int else { return }
            autofillOverlay?.selected = index
        case "autofillChoose":
            reply(nil, nil)
            guard autofillOverlay?.token == token, let index = body["index"] as? Int else { return }
            chooseAutofill(index)
        case "autofillHide":
            reply(nil, nil)
            guard let token, autofillOverlay?.token == token else { return }
            pageContentRuntime.autofillTicket &+= 1
            if body["now"] as? Bool == true {
                hideAutofill()
            } else {
                // The field loses focus as the list is clicked; give the click a moment to land.
                scheduleAutofillHide(after: 0.25)
            }
        case "video":
            reply(nil, nil)
            guard pageContentSettings.showsVideoController, let token, let id = body["id"] as? String,
                  let rect = Self.rect(body["rect"]), tab.id == selectedTabID else { return }
            let overlay = VideoOverlay(
                tabID: tab.id, token: token, videoID: id, rect: rect,
                speed: (body["speed"] as? Double) ?? 1,
                canPictureInPicture: pageContentSettings.showsPictureInPicture && body["pip"] as? Bool == true
            )
            if videoOverlay != overlay { videoOverlay = overlay }
            scheduleVideoHide(after: (body["linger"] as? Double).map { min(max($0, 0.3), 5) } ?? 2.2)
        case "videoHide":
            reply(nil, nil)
            guard videoOverlay?.token == token else { return }
            scheduleVideoHide(after: 0.9)
        case "frameScrolled":
            reply(nil, nil)
            // A frame inside this one has moved with it; Aria can't follow, so it lets go.
            if let token {
                if let overlay = autofillOverlay, overlay.token != token { hideAutofill() }
                if let overlay = videoOverlay, overlay.token != token { videoOverlay = nil }
            }
        case "frameUnload":
            reply(nil, nil)
            if let token {
                pageContentRuntime.frames.removeValue(forKey: token)
                if autofillOverlay?.token == token { hideAutofill() }
                if videoOverlay?.token == token { videoOverlay = nil }
            }
        case "submitted":
            reply(nil, nil)
            guard let origin, let password = body["password"] as? String else { return }
            offerToSavePassword(
                origin: origin,
                username: (body["username"] as? String) ?? "",
                password: password,
                generated: body["generated"] as? Bool == true,
                tab: tab
            )
        case "username":
            reply(nil, nil)
            guard let origin, let name = body["username"] as? String, !name.isEmpty, name.count < 256 else { return }
            pageContentRuntime.lastUsernames["\(tab.id.uuidString)|\(origin)"] = (name, Date())
        case "videoSpeed":
            reply(nil, nil)
            guard pageContentSettings.remembersVideoSpeed, let speed = body["speed"] as? Double else { return }
            updatePageContentSettings { $0.defaultVideoSpeed = speed }
        default:
            reply(nil, nil)
        }
    }

    private static func rect(_ value: Any?) -> CGRect? {
        guard let values = value as? [Any], values.count == 4 else { return nil }
        let numbers = values.compactMap { ($0 as? NSNumber)?.doubleValue }
        guard numbers.count == 4, numbers.allSatisfy(\.isFinite), numbers[2] >= 0, numbers[3] >= 0 else { return nil }
        return CGRect(x: numbers[0], y: numbers[1], width: numbers[2], height: numbers[3])
    }

    // MARK: - Overlays

    /// Hides the autofill list and video control a tab is showing, as its page goes away.
    func hidePageContentOverlays(tabID: BrowserTab.ID) {
        if autofillOverlay?.tabID == tabID { hideAutofill() }
        if videoOverlay?.tabID == tabID { videoOverlay = nil }
    }

    /// Hides the autofill list and tells its page, so the arrow keys go back to the field.
    func hideAutofill() {
        pageContentRuntime.autofillHide?.cancel()
        pageContentRuntime.cachedOriginLogins = nil
        guard let overlay = autofillOverlay else { return }
        autofillOverlay = nil
        callPageContent("globalThis.__ariaAutofill && __ariaAutofill.hidden()", [:], token: overlay.token, tabID: overlay.tabID)
    }

    private func scheduleAutofillHide(after delay: TimeInterval) {
        pageContentRuntime.autofillHide?.cancel()
        pageContentRuntime.autofillHide = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard let self, !Task.isCancelled else { return }
            if self.pageContentRuntime.isPointerOverAutofill {
                self.pageContentRuntime.hidesAutofillOnExit = true
                return
            }
            self.hideAutofill()
        }
    }

    private func scheduleVideoHide(after delay: TimeInterval) {
        pageContentRuntime.videoHide?.cancel()
        pageContentRuntime.videoHide = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard let self, !Task.isCancelled, !self.pageContentRuntime.isPointerOverVideo else { return }
            self.videoOverlay = nil
        }
    }

    /// The pointer moved onto or off an overlay. Each stays while the pointer is over it.
    func pageContentOverlayHovered(_ panel: String, _ isHovered: Bool) {
        if panel == PageContentLayout.videoPanelID {
            pageContentRuntime.isPointerOverVideo = isHovered
            if isHovered { pageContentRuntime.videoHide?.cancel() } else if videoOverlay != nil { scheduleVideoHide(after: 0.9) }
        } else {
            pageContentRuntime.isPointerOverAutofill = isHovered
            if !isHovered, pageContentRuntime.hidesAutofillOnExit {
                pageContentRuntime.hidesAutofillOnExit = false
                scheduleAutofillHide(after: 0.25)
            }
        }
    }

    /// Fills, or signs in with, a row of the autofill list.
    func chooseAutofill(_ index: Int) {
        guard let overlay = autofillOverlay, overlay.rows.indices.contains(index),
              let tab = tabs.first(where: { $0.id == overlay.tabID }) else { return }
        let row = overlay.rows[index]
        pageContentRuntime.hidesAutofillOnExit = false
        hideAutofill()
        switch row.kind {
        case "manage":
            openInternalPage(.passwords)
        case "passkey":
            guard let pending = pageContentRuntime.conditionalRequest(for: tab.id),
                  let passkey = passkeys.first(where: { $0.id == row.id && $0.rpID == pending.request.rpID }),
                  pending.request.allow.isEmpty || pending.request.allow.contains(row.id) else { return }
            Task { @MainActor in await self.signIn(with: passkey, requestKey: pending.key) }
        case "generate":
            callPageContent("globalThis.__ariaAutofill && __ariaAutofill.fillNew(password)", ["password": row.message],
                            token: overlay.token, tabID: tab.id)
        default:
            guard let origin = overlay.origin, let id = UUID(uuidString: row.id) else { return }
            Task { @MainActor in
                guard let login = await self.autofillLogin(id: id, origin: origin) else { return }
                self.callPageContent("globalThis.__ariaAutofill && __ariaAutofill.fill(username, password)",
                                     ["username": login.username, "password": login.password],
                                     token: overlay.token, tabID: tab.id)
            }
        }
    }

    /// A button of the video control: slower, faster, toggle, pip, back or forward.
    func videoControl(_ action: String) {
        guard let overlay = videoOverlay,
              ["slower", "faster", "toggle", "pip", "back", "forward"].contains(action) else { return }
        callPageContent("return globalThis.__ariaVideo ? __ariaVideo.command(id, action) : null",
                        ["id": overlay.videoID, "action": action], token: overlay.token, tabID: overlay.tabID) { [weak self] result in
            guard let self, let state = result as? [String: Any], self.videoOverlay?.token == overlay.token,
                  self.videoOverlay?.videoID == overlay.videoID else { return }
            if let speed = state["speed"] as? Double { self.videoOverlay?.speed = speed }
        }
    }

    /// Runs `body` in the page content world of the frame that sent `token`.
    private func callPageContent(_ body: String, _ arguments: [String: Any], token: String, tabID: BrowserTab.ID,
                                 completion: (@MainActor (Any?) -> Void)? = nil) {
        guard let tab = tabs.first(where: { $0.id == tabID }), let frame = pageContentRuntime.frames[token] else { return }
        var args = arguments
        args["frameToken"] = token
        let script = "if (globalThis.__ariaFrame?.token !== frameToken) return;\n" + body
        tab.webView.callAsyncJavaScript(script, arguments: args, in: frame, in: PageContentScripts.world) { result in
            let value = try? result.get()
            MainActor.assumeIsolated { completion?(value) }
        }
    }

    /// A frame's real origin, as logins are saved under, for HTTP and HTTPS pages only.
    private static func loginOrigin(of frame: WKFrameInfo) -> String? {
        let origin = frame.securityOrigin
        guard !origin.host.isEmpty else { return nil }
        let raw = origin.port == 0
            ? "\(origin.protocol)://\(origin.host)"
            : "\(origin.protocol)://\(origin.host):\(origin.port)"
        return StoredLoginCredential.parseOrigin(from: raw)?.origin
    }

    /// Limit both suggestions and the final fill to the frame's scheme, host and port.
    static func logins(_ all: [StoredLoginCredential], matching origin: String) -> [StoredLoginCredential] {
        guard let page = StoredLoginCredential.parseOrigin(from: origin) else { return [] }
        return all.filter { $0.normalizedOrigin == page.origin }
            .sorted { ($0.lastUsedAt ?? $0.updatedAt) > ($1.lastUsedAt ?? $1.updatedAt) }
    }

    /// What the autofill list offers for a field: `kind` is "username", "password" (one that's empty,
    /// unless `typed` says otherwise) or "new", for sign-up and change-password forms.
    private func autofillRows(kind: String, typed: String, maxLength: Int, origin: String?, frame: WKFrameInfo,
                              tab: BrowserTab) async -> [AutofillOverlay.Row] {
        if kind == "new" {
            guard pageContentSettings.suggestsStrongPasswords else { return [] }
            return [AutofillOverlay.Row(kind: "generate", id: "generate", title: "Use Strong Password",
                                        message: Self.strongPassword(maxLength: maxLength))]
        }
        guard let origin, let page = StoredLoginCredential.parseOrigin(from: origin) else { return [] }
        var rows: [AutofillOverlay.Row] = []
        if pageContentSettings.passkeysEnabled, frame.isMainFrame,
           let request = pageContentRuntime.conditionalRequest(for: tab.id)?.request {
            rows += passkeys
                .filter { $0.rpID == request.rpID && (request.allow.isEmpty || request.allow.contains($0.id)) }
                .map { AutofillOverlay.Row(kind: "passkey", id: $0.id, title: $0.userName.isEmpty ? $0.displayName : $0.userName,
                                           message: "Passkey for \(page.host)") }
        }
        if pageContentSettings.fillsPasswords, kind != "filledPassword" {
            let matching: [StoredLoginCredential]
            if !typed.isEmpty, let cached = pageContentRuntime.cachedOriginLogins, cached.origin == origin {
                matching = cached.logins
            } else {
                let generation = profileGeneration
                matching = await AddonServiceBridge.loadLoginCredentials(forOrigin: origin, fallback: persistence)
                guard profileGeneration == generation else { return [] }
                pageContentRuntime.cachedOriginLogins = (origin, matching)
            }
            rows += matching
                .filter { typed.isEmpty || $0.username.lowercased().hasPrefix(typed) }
                .map { AutofillOverlay.Row(kind: "login", id: $0.id.uuidString,
                                           title: $0.username.isEmpty ? "No username" : $0.username, message: $0.displayHost) }
        }
        guard !rows.isEmpty else { return [] }
        return rows + [AutofillOverlay.Row(kind: "manage", id: "manage", title: "Passwords…", message: "")]
    }

    /// A password like "Kd4fRw-bX9mQp-2vNcLh", shortened without its dashes when a field takes fewer characters.
    static func strongPassword(maxLength: Int) -> String {
        let alphabet = Array("abcdefghijkmnopqrstuvwxyzABCDEFGHJKLMNPQRSTUVWXYZ23456789")
        while true {
            var generator = SystemRandomNumberGenerator()
            let chars = (0..<18).map { _ in alphabet[Int.random(in: 0..<alphabet.count, using: &generator)] }
            var password = [chars[0..<6], chars[6..<12], chars[12..<18]].map { String($0) }.joined(separator: "-")
            if maxLength >= 8 && maxLength < password.count {
                password = String(password.replacingOccurrences(of: "-", with: "").prefix(maxLength))
            }
            if password.contains(where: \.isLowercase), password.contains(where: \.isUppercase),
               password.contains(where: \.isNumber) {
                return password
            }
        }
    }

    private func autofillLogin(id: UUID, origin: String) async -> (username: String, password: String)? {
        let generation = profileGeneration
        let store = persistence
        let profileID = activeProfileID
        let matching = await AddonServiceBridge.loadLoginCredentials(forOrigin: origin, fallback: store)
        guard profileGeneration == generation, pageContentSettings.fillsPasswords,
              let login = matching.first(where: { $0.id == id }),
              let password = await AddonServiceBridge.loginPassword(id: id, profileID: profileID, fallback: store),
              profileGeneration == generation else { return nil }
        markLoginCredentialUsed(id: id)
        return (login.username, password)
    }

    private func offerToSavePassword(origin: String, username typed: String, password: String, generated: Bool, tab: BrowserTab) {
        guard pageContentSettings.offersToSavePasswords,
              !password.isEmpty, password.count <= 512,
              !neverSaveOrigins.contains(origin),
              let page = StoredLoginCredential.parseOrigin(from: origin) else { return }
        var username = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        if username.isEmpty, let last = pageContentRuntime.lastUsernames["\(tab.id.uuidString)|\(origin)"],
           Date().timeIntervalSince(last.at) < 600 {
            username = last.name
        }
        let host = page.port.map { "\(page.host):\($0)" } ?? page.host
        let window = tab.webView.window
        let generation = profileGeneration

        let profileID = activeProfileID
        Task { @MainActor [weak self, persistence] in
            let onSite = await AddonServiceBridge.loadLoginCredentials(forOrigin: origin, fallback: persistence)
            let saved = onSite.first { $0.username == username }
                ?? onSite.first { $0.username.lowercased() == username.lowercased() }
            // An update keeps the saved login's own spelling, so it changes that login instead of adding another.
            let savedUsername = saved?.username ?? username
            if let saved, await AddonServiceBridge.loginPassword(id: saved.id, profileID: profileID, fallback: persistence) == password { return }
            guard let self, self.profileGeneration == generation else { return }

            let isUpdate = saved != nil
            if let previous = self.pageContentRuntime.saveCards.removeValue(forKey: origin) {
                self.dismissToast(id: previous)
            }
            let title = isUpdate ? "Update the saved password for \(host)?" : "Save password for \(host)?"
            let message: String
            if generated {
                message = username.isEmpty ? "Keep the strong password Aria made." : "Keep the strong password Aria made for \(username)."
            } else {
                message = username.isEmpty ? "Aria fills it in the next time you sign in." : username
            }
            var actions = [
                BrowserNoticeAction(id: "later", label: "Not Now"),
                BrowserNoticeAction(id: "save", label: isUpdate ? "Update" : "Save", primary: true),
            ]
            if !isUpdate { actions.insert(BrowserNoticeAction(id: "never", label: "Never"), at: 0) }
            let save = { [weak self] in
                self?.saveLoginCredential(origin: origin, username: savedUsername, password: password)
            }
            let never = { [weak self] in self?.setNeverSave(origin: origin, true) }
            let cardID = self.ask(
                title: title, message: message, icon: "key.fill", source: "Passwords",
                actions: actions, tabID: nil,
                fallback: {
                    Self.runPageContentAlert(
                        title: title, message: message,
                        buttons: isUpdate ? ["Update", "Not Now"] : ["Save", "Not Now", "Never for This Site"],
                        window: window
                    ) { index in
                        if index == 0 { save() } else if index == 2 { never() }
                    }
                },
                answer: { [weak self] action, _ in
                    self?.pageContentRuntime.saveCards.removeValue(forKey: origin)
                    if action == "save" { save() } else if action == "never" { never() }
                }
            )
            if let cardID { self.pageContentRuntime.saveCards[origin] = cardID }
        }
    }

    // MARK: - Passkeys

    func handlePasskeyMessage(
        _ type: String,
        _ body: [String: Any],
        frame: WKFrameInfo,
        tab: BrowserTab,
        reply: @escaping PageReply
    ) {
        guard pageContentSettings.passkeysEnabled else { return reply(["native": true], nil) }
        let requestID = (body["requestId"] as? String) ?? UUID().uuidString
        let security = frame.securityOrigin
        let frameOrigin = WebAuthn.origin(scheme: security.protocol, host: security.host, port: security.port)
        // A frame from the page's own origin may use passkeys, as browsers allow by default. Frames from
        // other sites need a permission Aria can't check, so they're turned down.
        let isPageOrigin = frame.isMainFrame
            || (frameOrigin != nil && frameOrigin == tab.webView.url.flatMap(WebAuthn.origin(of:)))
        if type == "available" {
            guard isPageOrigin else { return reply(["available": false], nil) }
            Task.detached(priority: .userInitiated) {
                let canEvaluate = LAContext().canEvaluatePolicy(.deviceOwnerAuthentication, error: nil)
                await MainActor.run {
                    reply(["available": canEvaluate], nil)
                }
            }
            return
        }
        if type == "abort" {
            if let pending = pageContentRuntime.passkeyRequests.first(where: {
                $0.value.tabID == tab.id && $0.value.pageRequestID == requestID
            }) {
                pageContentRuntime.finish(pending.key, PageContentErrors.error("AbortError", "The operation was aborted."))
            }
            return reply(nil, nil)
        }
        guard type == "create" || type == "get" else { return reply(nil, nil) }
        let isConditional = type == "get" && body["conditional"] as? Bool == true
        Self.passkeyLog.info("Passkey \(type, privacy: .public) request from \(security.host, privacy: .private)")
        // Pages rarely say why a passkey request failed, so Aria does, unless it was a quiet autofill request.
        func fail(_ name: String, _ message: String) {
            if !isConditional { reportPasskeyFailure(message, host: security.host, tabID: tab.id) }
            reply(PageContentErrors.error(name, message), nil)
        }
        guard isPageOrigin else {
            return fail("NotAllowedError", "\(security.host) asked for a passkey from inside another site's page. Aria only uses passkeys on the site you're visiting.")
        }
        guard let origin = frameOrigin else {
            return fail("SecurityError", "Passkeys need a secure (HTTPS) page.")
        }
        guard let challenge = (body["challenge"] as? String).flatMap(WebAuthn.data(base64URL:)), !challenge.isEmpty else {
            return reply(PageContentErrors.error("TypeError", "The request has no challenge."), nil)
        }
        let requestedRPID = body["rpId"] as? String
        let host = security.host
        let allow = Set((body["allow"] as? [String]) ?? [])
        let createBody = type == "create" ? body : nil

        Task { @MainActor [weak self] in
            guard let self else {
                reply(PageContentErrors.notAllowed, nil)
                return
            }
            let rpID: String
            do {
                rpID = try await WebAuthn.relyingParty(requestedRPID, host: host)
            } catch let failure as WebAuthn.Failure {
                return fail(failure.name, failure.message)
            } catch {
                return fail("NotAllowedError", "This site's passkey request isn't valid.")
            }

            // A page asks for one passkey at a time; a new request ends the one before.
            self.pageContentRuntime.cancelPasskeys(tabID: tab.id)
            // An old prompt must never complete a replacement request, even if a page reuses an ID.
            let key = UUID().uuidString
            self.pageContentRuntime.passkeyRequests[key] = PageContentRuntime.PasskeyRequest(
                pageRequestID: requestID, tabID: tab.id, rpID: rpID, origin: origin, challenge: challenge,
                allow: allow, isConditional: isConditional, reply: reply
            )
            if let createBody {
                await self.createPasskey(createBody, requestKey: key)
            } else if !isConditional {
                await self.choosePasskey(requestKey: key, tab: tab)
            } else {
                self.passkeys = await AddonServiceBridge.loadPasskeys(fallback: self.persistence)
            }
        }
    }

    private func createPasskey(_ body: [String: Any], requestKey key: String) async {
        guard let request = pageContentRuntime.passkeyRequests[key] else { return }
        let algorithms = ((body["algorithms"] as? [Any]) ?? []).compactMap { ($0 as? NSNumber)?.intValue }
        func fail(_ name: String, _ message: String) {
            reportPasskeyFailure(message, host: request.rpID, tabID: request.tabID)
            pageContentRuntime.finish(key, PageContentErrors.error(name, message))
        }
        guard algorithms.isEmpty || algorithms.contains(WebAuthn.es256) else {
            return fail("NotSupportedError", "This site doesn't accept the kind of passkey Aria makes (ES256).")
        }
        guard let userHandle = (body["userId"] as? String).flatMap(WebAuthn.data(base64URL:)),
              (1...64).contains(userHandle.count) else {
            return fail("TypeError", "The site sent an account ID Aria can't use (it must be 1 to 64 bytes).")
        }
        let userName = String(((body["userName"] as? String) ?? "").prefix(256))
        let displayName = String(((body["userDisplayName"] as? String) ?? "").prefix(256))
        let exclude = Set((body["exclude"] as? [String]) ?? [])

        let stored = await AddonServiceBridge.loadPasskeys(fallback: persistence)
        if stored.contains(where: { $0.rpID == request.rpID && exclude.contains($0.id) }) {
            return fail("InvalidStateError", "A passkey for this account is already saved in Aria.")
        }
        guard LAContext().canEvaluatePolicy(.deviceOwnerAuthentication, error: nil) else {
            return fail("NotAllowedError", "Aria protects passkeys with your Mac's login password or Touch ID, and neither is available.")
        }

        let account = userName.isEmpty ? displayName : userName
        let reason = account.isEmpty ? "save a passkey for \(request.rpID)" : "save a passkey for \(account) on \(request.rpID)"
        guard pageContentRuntime.passkeyRequests[key] != nil,
              await Self.authenticateOwner(reason: reason),
              pageContentRuntime.passkeyRequests[key] != nil else {
            return pageContentRuntime.finish(key, PageContentErrors.notAllowed)
        }

        let privateKey = P256.Signing.PrivateKey()
        var credentialID = Data(count: 16)
        guard credentialID.withUnsafeMutableBytes({ SecRandomCopyBytes(kSecRandomDefault, 16, $0.baseAddress!) }) == errSecSuccess else {
            return pageContentRuntime.finish(key, PageContentErrors.error("UnknownError", "Could not generate a credential ID."))
        }
        let passkey = StoredPasskey(
            id: WebAuthn.base64URL(credentialID),
            rpID: request.rpID,
            userHandle: userHandle,
            userName: userName,
            displayName: displayName,
            signCount: 0,
            createdAt: Date(),
            lastUsedAt: nil
        )
        if let failure = await AddonServiceBridge.savePasskey(passkey, privateKey: privateKey.rawRepresentation, profileID: activeProfileID, fallback: persistence) {
            return fail("UnknownError", "Aria couldn't save the passkey: \(failure)")
        }
        passkeys = await AddonServiceBridge.loadPasskeys(fallback: persistence)
        pageContentRuntime.finish(key, ["credential": WebAuthn.registration(
            credentialID: credentialID,
            key: privateKey,
            rpID: request.rpID,
            origin: request.origin,
            challenge: request.challenge,
            verified: true,
            credProps: body["credProps"] as? Bool == true
        )])
    }

    /// Picks which saved passkey signs in, asking when there's more than one, then signs in with it.
    private func choosePasskey(requestKey key: String, tab: BrowserTab) async {
        guard let request = pageContentRuntime.passkeyRequests[key] else { return }
        let stored = await AddonServiceBridge.loadPasskeys(fallback: persistence)
        passkeys = stored
        let candidates = stored.filter { $0.rpID == request.rpID && (request.allow.isEmpty || request.allow.contains($0.id)) }
        guard !candidates.isEmpty else {
            pageContentRuntime.finish(key, PageContentErrors.notAllowed)
            ask(title: "No passkey for \(request.rpID)",
                message: "Aria can only use passkeys it saved itself. Passkeys in Apple Passwords or on your phone can't be used here. Sign in another way, then add a passkey from Aria.",
                icon: "person.badge.key", source: "Passkeys",
                actions: [BrowserNoticeAction(id: "ok", label: "OK", primary: true)], tabID: tab.id,
                fallback: {}, answer: { _, _ in })
            return
        }
        var chosen = candidates[0]
        if candidates.count > 1 {
            let shown = Array(candidates.prefix(4))
            let names = shown.map { $0.userName.isEmpty ? $0.displayName : $0.userName }
            let title = "Sign in to \(request.rpID) with a passkey"
            let window = tab.webView.window
            let picked: Int? = await withCheckedContinuation { continuation in
                var resumed = false
                let resume: (Int?) -> Void = { value in
                    guard !resumed else { return }
                    resumed = true
                    continuation.resume(returning: value)
                }
                let cardID = ask(
                    title: title, message: "Pick an account.", icon: "person.badge.key", source: "Passkeys",
                    actions: [BrowserNoticeAction(id: "cancel", label: "Cancel")]
                        + names.enumerated().map { BrowserNoticeAction(id: "\($0.offset)", label: $0.element, primary: $0.offset == 0) },
                    tabID: tab.id,
                    fallback: {
                        Self.runPageContentAlert(title: title, message: "Pick an account.", buttons: names + ["Cancel"], window: window) { index in
                            resume(index.flatMap { $0 < names.count ? $0 : nil })
                        }
                    },
                    answer: { action, _ in resume(action.flatMap(Int.init)) }
                )
                pageContentRuntime.passkeyRequests[key]?.cardID = cardID
            }
            pageContentRuntime.passkeyRequests[key]?.cardID = nil
            guard let picked, picked < shown.count else {
                return pageContentRuntime.finish(key, PageContentErrors.notAllowed)
            }
            chosen = shown[picked]
        }
        await signIn(with: chosen, requestKey: key)
    }

    private func signIn(with passkey: StoredPasskey, requestKey key: String) async {
        guard let request = pageContentRuntime.passkeyRequests[key] else { return }
        let account = passkey.userName.isEmpty ? passkey.displayName : passkey.userName
        guard await Self.authenticateOwner(reason: "sign in to \(request.rpID) as \(account)"),
              pageContentRuntime.passkeyRequests[key] != nil else {
            return pageContentRuntime.finish(key, PageContentErrors.notAllowed)
        }
        guard let raw = await AddonServiceBridge.passkeyPrivateKey(id: passkey.id, profileID: activeProfileID, fallback: persistence),
              pageContentRuntime.passkeyRequests[key] != nil,
              let privateKey = try? P256.Signing.PrivateKey(rawRepresentation: raw),
              let assertion = try? WebAuthn.assertion(
                credentialID: passkey.id,
                userHandle: passkey.userHandle,
                key: privateKey,
                rpID: request.rpID,
                origin: request.origin,
                challenge: request.challenge,
                verified: true
              ) else {
            return pageContentRuntime.finish(key, PageContentErrors.error("UnknownError", "This passkey couldn't be read."))
        }
        await AddonServiceBridge.markPasskeyUsed(id: passkey.id, signCount: 0, fallback: persistence)
        if let index = passkeys.firstIndex(where: { $0.id == passkey.id }) { passkeys[index].lastUsedAt = Date() }
        pageContentRuntime.finish(key, ["credential": assertion])
    }

    fileprivate static let passkeyLog = Logger(subsystem: "com.ryankuah.browser", category: "Passkeys")

    /// Says why a site's passkey request stopped, since the page itself usually shows nothing.
    private func reportPasskeyFailure(_ message: String, host: String, tabID: BrowserTab.ID) {
        Self.passkeyLog.error("Passkey request failed: \(message, privacy: .public)")
        let title = host.isEmpty ? "Passkey not saved" : "Passkey for \(host)"
        let window = tabs.first { $0.id == tabID }?.webView.window
        ask(title: title, message: message, icon: "person.badge.key", source: "Passkeys",
            actions: [BrowserNoticeAction(id: "ok", label: "OK", primary: true)], tabID: tabID,
            fallback: {
                Self.runPageContentAlert(title: title, message: message, buttons: ["OK"], window: window) { _ in }
            },
            answer: { _, _ in })
    }

    static func authenticateOwner(reason: String) async -> Bool {
        let context = LAContext()
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: nil) else { return false }
        return (try? await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)) == true
    }

    // MARK: - Importing

    /// Imports logins from a CSV exported by Chrome, Safari, Firefox, Edge or Bitwarden.
    /// Returns how many were added, or why the file couldn't be read.
    func importPasswords(from url: URL) async -> Result<Int, PasswordImportError> {
        let generation = profileGeneration
        let parsedResult = await Task.detached(priority: .userInitiated) { () -> Result<[(credential: StoredLoginCredential, password: String)], PasswordImportError> in
            guard let text = try? String(contentsOf: url, encoding: .utf8) else { return .failure(.unreadable) }
            let rows = PasswordCSV.rows(text)
            guard let header = rows.first?.map({ $0.trimmingCharacters(in: .whitespaces).lowercased() }) else {
                return .failure(.empty)
            }
            func column(_ names: [String]) -> Int? { names.lazy.compactMap { header.firstIndex(of: $0) }.first }
            guard let urlColumn = column(["url", "login_uri", "origin", "website", "web site"]),
                  let passwordColumn = column(["password", "login_password"]) else {
                return .failure(.unknownFormat)
            }
            let usernameColumn = column(["username", "login_username", "login", "email", "user name"])
            let now = Date()
            var entries: [(credential: StoredLoginCredential, password: String)] = []
            entries.reserveCapacity(max(0, rows.count - 1))
            for row in rows.dropFirst() {
                guard row.count > max(urlColumn, passwordColumn),
                      let parsed = StoredLoginCredential.parseOrigin(from: row[urlColumn]) else { continue }
                let password = row[passwordColumn]
                guard !password.isEmpty else { continue }
                let username = usernameColumn.flatMap { $0 < row.count ? row[$0] : nil }?
                    .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let credential = StoredLoginCredential(
                    id: UUID(), origin: parsed.origin, scheme: parsed.scheme, host: parsed.host, port: parsed.port,
                    username: username, usernameFieldName: nil, passwordFieldName: nil,
                    createdAt: now, updatedAt: now, lastUsedAt: nil
                )
                entries.append((credential, password))
            }
            return .success(entries)
        }.value

        guard profileGeneration == generation else { return .failure(.interrupted) }
        switch parsedResult {
        case .failure(let error):
            return .failure(error)
        case .success(let entries):
            let added = await AddonServiceBridge.saveLoginCredentialsBatch(entries, profileID: activeProfileID, fallback: persistence)
            guard profileGeneration == generation else { return .failure(.interrupted) }
            refreshLoginCredentials()
            return .success(added)
        }
    }

    // MARK: - Alerts

    fileprivate static func runPageContentAlert(
        title: String,
        message: String,
        buttons: [String],
        window: NSWindow?,
        completion: @escaping (Int?) -> Void
    ) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        buttons.forEach { alert.addButton(withTitle: $0) }
        let handle: (NSApplication.ModalResponse) -> Void = { response in
            let index = response.rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
            completion(index >= 0 && index < buttons.count ? index : nil)
        }
        if let window, window.attachedSheet == nil {
            alert.beginSheetModal(for: window, completionHandler: handle)
        } else {
            handle(alert.runModal())
        }
    }
}

enum PasswordImportError: Error {
    case unreadable, empty, unknownFormat, interrupted

    var message: String {
        switch self {
        case .unreadable: "The file couldn't be read as text."
        case .empty: "The file is empty."
        case .unknownFormat: "The file needs url and password columns, like the CSV Chrome, Safari or Firefox export."
        case .interrupted: "The import stopped because the profile changed."
        }
    }
}

enum PasswordCSV {
    /// Splits CSV text into rows of fields, with quoted fields that may hold commas, quotes and newlines.
    static func rows(_ text: String) -> [[String]] {
        var rows: [[String]] = []
        var row: [String] = []
        var field = ""
        var quoted = false
        var iterator = text.unicodeScalars.makeIterator()
        var pending: Unicode.Scalar? = iterator.next()
        if pending == "\u{FEFF}" { pending = iterator.next() }
        while let scalar = pending {
            pending = iterator.next()
            if quoted {
                if scalar == "\"" {
                    if pending == "\"" {
                        field.unicodeScalars.append("\"")
                        pending = iterator.next()
                    } else {
                        quoted = false
                    }
                } else {
                    field.unicodeScalars.append(scalar)
                }
                continue
            }
            switch scalar {
            case "\"":
                quoted = true
            case ",":
                row.append(field)
                field = ""
            case "\r":
                break
            case "\n":
                row.append(field)
                field = ""
                if row.contains(where: { !$0.isEmpty }) { rows.append(row) }
                row = []
            default:
                field.unicodeScalars.append(scalar)
            }
        }
        row.append(field)
        if row.contains(where: { !$0.isEmpty }) { rows.append(row) }
        return rows
    }
}
