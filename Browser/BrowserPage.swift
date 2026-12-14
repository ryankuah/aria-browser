import AppKit
import Foundation
import WebKit

@MainActor
final class BrowserPage: NSObject, ObservableObject, Identifiable, WKNavigationDelegate {
    let id: UUID
    let webView: BrowserWebView

    @Published private(set) var title = "New Tab"
    @Published private(set) var url: URL?
    @Published private(set) var isLoading = false
    @Published private(set) var canGoBack = false
    @Published private(set) var canGoForward = false
    @Published private(set) var originSecurityState: OriginSecurityState = .noPage
    @Published private(set) var favicon: NSImage?
    @Published private(set) var pageFailure: BrowserPageFailure?
    @Published private(set) var pageZoom: CGFloat = 1.0
    @Published private(set) var isPlayingAudio = false
    @Published private(set) var isMuted = false

    var onStateDidChange: ((BrowserPage) -> Void)?
    var onNavigationDidFinish: ((BrowserPage) -> Void)?
    /// The main frame moved to a new document.
    var onNavigationDidCommit: ((BrowserPage) -> Void)?
    var onURLDidChange: ((BrowserPage, URL) -> Void)?
    var onFaviconDidLoad: ((BrowserPage, NSImage) -> Void)?
    var onFullscreenStateDidChange: ((BrowserPage) -> Void)?
    var onDownloadDidBegin: ((BrowserPage, WKDownload, URLRequest?) -> Void)?
    var onLink: ((BrowserPage, URLRequest, NSEvent.ModifierFlags) -> Bool)?
    var onExternalApplicationNavigationRequest: ((BrowserPage, URL, URL?) -> Void)?
    /// A site asks for a username and password. Answer with the credential, or nil to cancel.
    var onLoginRequest: ((BrowserPage, URLAuthenticationChallenge, @escaping @MainActor (URLCredential?) -> Void) -> Bool)?

    private var fullscreenObservation: NSKeyValueObservation?
    private var urlObservation: NSKeyValueObservation?
    private var faviconLoadTask: Task<Void, Never>?
    private var faviconRequestID: UUID?
    private var lastReportedURLString: String?
    private var pendingNavigationURL: URL?
    private var audibleMediaFrameIDs: Set<String> = []
    private var mediaFramesByID: [String: WKFrameInfo] = [:]
    private var mutedSyncedFrameIDs: Set<String> = []
    private var mainMediaFrameID: String?
    private var mediaPlaybackPollTimer: Timer?
    private var nativeMediaIsPlaying = false
    private var hasMountedMediaMonitoring = false
    private var isActiveForMediaPolling = false

    static let zoomLevels: [CGFloat] = [0.50, 0.67, 0.75, 0.90, 1.0, 1.10, 1.25, 1.50, 1.75, 2.0]

    var isElementFullscreenActive: Bool {
        webView.isElementFullscreenActiveForChrome
    }

    var displayTitle: String {
        title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "New Tab" : title
    }

    var displaySubtitle: String {
        if let page = BrowserInternalPage.page(for: url) {
            return page.url.absoluteString
        }

        return url?.absoluteString ?? "No page loaded"
    }

    var addressText: String {
        url?.absoluteString ?? ""
    }

    var displayAddressText: String {
        guard let url else {
            return ""
        }

        return BrowserNavigation.displayAddressText(for: url)
    }

    var pageZoomPercentText: String {
        "\(Int((pageZoom * 100).rounded()))%"
    }

    init(
        id: UUID = UUID(),
        webView: BrowserWebView = BrowserWebView(frame: .zero, configuration: BrowserWebView.makeConfiguration()),
        title: String = "New Tab",
        url: URL? = nil,
        favicon: NSImage? = nil
    ) {
        self.id = id
        self.webView = webView
        super.init()

        self.title = title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? BrowserNavigation.defaultTitle(for: url) : title
        self.url = url
        self.favicon = favicon

        webView.navigationDelegate = self
        webView.pageZoom = pageZoom
        fullscreenObservation = webView.observe(\.fullscreenState, options: [.new]) { [weak self] webView, change in
            Task { @MainActor in
                webView.updateElementFullscreenPresentation(for: change.newValue ?? webView.fullscreenState)
                guard let self else { return }
                self.onFullscreenStateDidChange?(self)
            }
        }
        urlObservation = webView.observe(\.url, options: [.new]) { [weak self] webView, change in
            Task { @MainActor in
                guard let self else { return }
                await self.handleObservedURLChange(change.newValue ?? webView.url)
            }
        }

        refreshFromWebView(notify: false)
    }

    isolated deinit {
        faviconLoadTask?.cancel()
        mediaPlaybackPollTimer?.invalidate()
    }

    func attachUIDelegate(_ delegate: WKUIDelegate) {
        webView.uiDelegate = delegate
    }

    func evaluatePageJavaScript(_ code: String, sourceURL: String? = nil) {
        let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        webView.evaluateJavaScript(trimmed, in: nil, in: .defaultClient) { _ in }
    }

    func takeSnapshot() async -> NSImage? {
        if BrowserInternalPage.page(for: url) != nil {
            return nil
        }
        return try? await webView.takeSnapshot(configuration: nil)
    }

    func prepareDeferredLoad(_ url: URL) {
        guard BrowserNavigation.isAllowedNavigationURL(url) else {
            return
        }

        clearFaviconIfNeeded(for: url)
        self.url = url
        title = BrowserNavigation.defaultTitle(for: url)
        isLoading = false
        canGoBack = false
        canGoForward = false
        originSecurityState = BrowserNavigation.originSecurityState(for: url)
        pageFailure = nil
        onStateDidChange?(self)
    }

    var currentURL: URL? {
        if BrowserNavigation.isInternalPageURL(url) {
            return url
        }
        return webView.url ?? url
    }

    func load(_ url: URL) {
        load(URLRequest(url: url))
    }

    func load(_ request: URLRequest) {
        guard let url = request.url, BrowserNavigation.isAllowedNavigationURL(url) else {
            return
        }

        clearFaviconIfNeeded(for: url)
        self.url = url
        pendingNavigationURL = url
        title = BrowserNavigation.defaultTitle(for: url)
        isLoading = !BrowserNavigation.isInternalPageURL(url)
        canGoBack = BrowserNavigation.isInternalPageURL(url) ? false : canGoBack
        canGoForward = BrowserNavigation.isInternalPageURL(url) ? false : canGoForward
        originSecurityState = BrowserNavigation.originSecurityState(for: url)
        pageFailure = nil
        if BrowserNavigation.isInternalPageURL(url) {
            pendingNavigationURL = nil
            onStateDidChange?(self)
            return
        }

        if let invalidPort = BrowserNavigation.invalidPort(in: url) {
            pendingNavigationURL = nil
            isLoading = false
            pageFailure = .navigationRejected(url: url, detail: "Invalid port \(invalidPort)")
            onStateDidChange?(self)
            return
        }

        guard webView.load(request) != nil else {
            pendingNavigationURL = nil
            isLoading = false
            pageFailure = .navigationRejected(url: url)
            onStateDidChange?(self)
            return
        }

        refreshFromWebView()
    }

    func goBack() {
        guard !BrowserNavigation.isInternalPageURL(url), webView.canGoBack else {
            return
        }

        pageFailure = nil
        webView.goBack()
        refreshFromWebView()
    }

    func goForward() {
        guard !BrowserNavigation.isInternalPageURL(url), webView.canGoForward else {
            return
        }

        pageFailure = nil
        webView.goForward()
        refreshFromWebView()
    }

    func reloadOrStop() {
        guard !BrowserNavigation.isInternalPageURL(url) else {
            return
        }

        if webView.isLoading {
            webView.stopLoading()
        } else if pageFailure != nil {
            retryPageFailure()
        } else {
            pageFailure = nil
            webView.reload()
        }

        refreshFromWebView()
    }

    func retryPageFailure() {
        guard !BrowserNavigation.isInternalPageURL(url) else {
            return
        }

        guard let retryURL = pageFailure?.url ?? currentURL else {
            return
        }

        load(retryURL)
    }

    func setPageZoom(_ zoom: CGFloat) {
        let resolvedZoom = Self.nearestZoomLevel(to: zoom)
        guard pageZoom != resolvedZoom else {
            return
        }

        pageZoom = resolvedZoom
        webView.pageZoom = resolvedZoom
        onStateDidChange?(self)
    }

    func zoomIn() {
        let currentIndex = Self.zoomLevelIndex(for: pageZoom)
        setPageZoom(Self.zoomLevels[min(currentIndex + 1, Self.zoomLevels.count - 1)])
    }

    func zoomOut() {
        let currentIndex = Self.zoomLevelIndex(for: pageZoom)
        setPageZoom(Self.zoomLevels[max(currentIndex - 1, 0)])
    }

    func resetZoom() {
        setPageZoom(1.0)
    }

    func findInPage(_ query: String, backwards: Bool, completion: @escaping (Bool) -> Void) {
        guard !BrowserNavigation.isInternalPageURL(url) else {
            completion(false)
            return
        }

        let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedQuery.isEmpty else {
            clearFindSelection()
            completion(true)
            return
        }

        let configuration = WKFindConfiguration()
        configuration.backwards = backwards
        configuration.caseSensitive = false
        configuration.wraps = true

        Task { @MainActor [weak self] in
            guard let self else {
                completion(false)
                return
            }

            let result = try? await self.webView.find(trimmedQuery, configuration: configuration)
            completion(result?.matchFound == true)
        }
    }

    func clearFindSelection() {
        webView.evaluateJavaScript("window.getSelection && window.getSelection().removeAllRanges()", completionHandler: nil)
    }

    func toggleMuted() {
        setMuted(!isMuted)
    }

    func receiveMediaState(_ body: Any, frameInfo: WKFrameInfo) {
        guard let payload = body as? [String: Any],
              let type = payload["type"] as? String,
              type == "state" || type == "unload",
              let frameID = payload["frameID"] as? String,
              !frameID.isEmpty else {
            return
        }

        if type == "unload" {
            mediaFramesByID.removeValue(forKey: frameID)
            mutedSyncedFrameIDs.remove(frameID)
            audibleMediaFrameIDs.remove(frameID)
            refreshAudioPlayingState()
            return
        }

        guard let frameIsPlayingAudio = payload["isPlayingAudio"] as? Bool else {
            return
        }

        if frameInfo.isMainFrame, mainMediaFrameID != frameID {
            mainMediaFrameID = frameID
            mediaFramesByID.removeAll()
            mutedSyncedFrameIDs.removeAll()
            audibleMediaFrameIDs.removeAll()
        }

        mediaFramesByID[frameID] = frameInfo
        if isMuted {
            if mutedSyncedFrameIDs.insert(frameID).inserted {
                applyMutedState(to: frameInfo)
            }
        } else {
            mutedSyncedFrameIDs.remove(frameID)
        }

        if frameIsPlayingAudio, !isMuted {
            audibleMediaFrameIDs.insert(frameID)
        } else {
            audibleMediaFrameIDs.remove(frameID)
        }
        refreshAudioPlayingState()
    }

    func prepareForClose() {
        faviconLoadTask?.cancel()
        faviconLoadTask = nil
        faviconRequestID = nil
        webView.stopLoading()
        mediaFramesByID.removeAll()
        mutedSyncedFrameIDs.removeAll()
        mainMediaFrameID = nil
        audibleMediaFrameIDs.removeAll()
        nativeMediaIsPlaying = false
        hasMountedMediaMonitoring = false
        isActiveForMediaPolling = false
        refreshAudioPlayingState()
        stopMediaPlaybackMonitoring()
        webView.setAllMediaPlaybackSuspended(true, completionHandler: nil)
    }

    private func handleObservedURLChange(_ observedURL: URL?) async {
        guard let observedURL,
              BrowserNavigation.isAllowedNavigationURL(observedURL) else {
            return
        }

        let urlString = observedURL.absoluteString
        guard lastReportedURLString != urlString else {
            return
        }

        clearFaviconIfNeeded(for: observedURL)
        lastReportedURLString = urlString
        refreshFromWebView()
        onURLDidChange?(self, observedURL)
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        audibleMediaFrameIDs.removeAll()
        refreshAudioPlayingState()
        clearFaviconIfNeeded(for: pendingNavigationURL ?? webView.url)
        originSecurityState = BrowserNavigation.originSecurityState(for: pendingNavigationURL ?? webView.url ?? url)
        pageFailure = nil
        refreshFromWebView()
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        (webView as? BrowserWebView)?.resetPointerShieldState()
        pageFailure = nil
        refreshFromWebView()
        pendingNavigationURL = nil
        onNavigationDidCommit?(self)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        if pageFailure != nil {
            refreshFromWebView()
            pendingNavigationURL = nil
            return
        }

        refreshFromWebView()
        pendingNavigationURL = nil
        refreshFavicon()
        onNavigationDidFinish?(self)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        handleNavigationFailure(error)
        refreshFromWebView()
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        handleNavigationFailure(error)
        refreshFromWebView()
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        pageFailure = .webContentProcessTerminated(url: webView.url ?? url)
        refreshFromWebView()
    }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void
    ) {
        guard let url = navigationAction.request.url else {
            decisionHandler(.cancel)
            return
        }

        // Route the original click before a user-agent retry loses its modifiers.
        if navigationAction.navigationType == .linkActivated,
           navigationAction.sourceFrame.isMainFrame, navigationAction.targetFrame?.isMainFrame != false,
           !navigationAction.shouldPerformDownload,
           BrowserNavigation.isAllowedExternalURL(url),
           onLink?(self, navigationAction.request, navigationAction.modifierFlags) == true {
            decisionHandler(.cancel)
            return
        }

        if navigationAction.targetFrame?.isMainFrame == true,
           let invalidPort = BrowserNavigation.invalidPort(in: url) {
            pendingNavigationURL = nil
            self.url = url
            isLoading = false
            pageFailure = .navigationRejected(url: url, detail: "Invalid port \(invalidPort)")
            refreshFromWebView()
            decisionHandler(.cancel)
            return
        }

        if navigationAction.shouldPerformDownload {
            decisionHandler(BrowserNavigation.isAllowedDownloadURL(url) ? .download : .cancel)
            return
        }

        if shouldReloadWithDesktopUserAgent(navigationAction) {
            pendingNavigationURL = url
            webView.load(Self.desktopUserAgentRequest(from: navigationAction.request))
            decisionHandler(.cancel)
            return
        }

        if BrowserNavigation.isExternalApplicationURL(url),
           NSWorkspace.shared.urlForApplication(toOpen: url) != nil {
            onExternalApplicationNavigationRequest?(self, url, navigationAction.sourceFrame.request.url)
            decisionHandler(.cancel)
            return
        }

        guard BrowserNavigation.isAllowedWebContentURL(url) else {
            if navigationAction.targetFrame?.isMainFrame == true {
                pendingNavigationURL = nil
                isLoading = false
                pageFailure = .navigationRejected(url: url, detail: "Unsupported URL scheme: \(url.scheme ?? "unknown")")
                refreshFromWebView()
            }
            decisionHandler(.cancel)
            return
        }

        if navigationAction.targetFrame?.isMainFrame == true {
            pendingNavigationURL = url
        }

        decisionHandler(.allow)
    }

    private func shouldReloadWithDesktopUserAgent(_ navigationAction: WKNavigationAction) -> Bool {
        guard navigationAction.targetFrame?.isMainFrame == true,
              let url = navigationAction.request.url,
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
            return false
        }

        let method = navigationAction.request.httpMethod?.uppercased() ?? "GET"
        guard method == "GET" || method == "HEAD" else {
            return false
        }

        let userAgent = navigationAction.request.value(forHTTPHeaderField: "User-Agent") ?? ""
        return !userAgent.contains(BrowserWebView.safariUserAgentSuffix)
    }

    private static func desktopUserAgentRequest(from request: URLRequest) -> URLRequest {
        var request = request
        request.setValue(BrowserWebView.desktopSafariUserAgent, forHTTPHeaderField: "User-Agent")
        return request
    }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationResponse: WKNavigationResponse,
        decisionHandler: @escaping @MainActor @Sendable (WKNavigationResponsePolicy) -> Void
    ) {
        // A server can request a download even for content WebKit can display.
        // Otherwise, preserve renderable HTTP error and verification pages.
        if navigationResponse.canShowMIMEType,
           !BrowserNavigation.isAttachmentResponse(navigationResponse.response) {
            decisionHandler(.allow)
            return
        }

        guard let url = navigationResponse.response.url,
              BrowserNavigation.isAllowedDownloadURL(url) else {
            decisionHandler(.cancel)
            return
        }

        decisionHandler(.download)
    }

    func webView(
        _ webView: WKWebView,
        navigationAction: WKNavigationAction,
        didBecome download: WKDownload
    ) {
        onDownloadDidBegin?(self, download, navigationAction.request)
    }

    func webView(
        _ webView: WKWebView,
        navigationResponse: WKNavigationResponse,
        didBecome download: WKDownload
    ) {
        onDownloadDidBegin?(self, download, download.originalRequest)
    }

    // macOS WebKit's native Save Image / Download Linked File / media commands
    // bypass the public navigation-to-download callbacks. Keep this private SPI
    // bridge isolated: it preserves WebKit's frame, cookies, referrer and blob
    // context instead of reconstructing a request from a DOM URL. Aria is
    // distributed directly; verify this callback on every supported macOS release.
    @objc(_webView:contextMenuDidCreateDownload:)
    func webView(_ webView: WKWebView, contextMenuDidCreateDownload download: WKDownload) {
        onDownloadDidBegin?(self, download, download.originalRequest)
    }

    func webView(
        _ webView: WKWebView,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping @MainActor @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        let method = challenge.protectionSpace.authenticationMethod
        if [NSURLAuthenticationMethodHTTPBasic, NSURLAuthenticationMethodHTTPDigest, NSURLAuthenticationMethodDefault,
            NSURLAuthenticationMethodNTLM].contains(method) {
            let asked = onLoginRequest?(self, challenge) { credential in
                if let credential {
                    completionHandler(.useCredential, credential)
                } else {
                    completionHandler(.cancelAuthenticationChallenge, nil)
                }
            } ?? false
            if !asked { completionHandler(.performDefaultHandling, nil) }
            return
        }
        guard method == NSURLAuthenticationMethodServerTrust else {
            completionHandler(.performDefaultHandling, nil)
            return
        }

        guard let serverTrust = challenge.protectionSpace.serverTrust else {
            originSecurityState = .certificateError
            pageFailure = .certificateFailure(url: webView.url ?? url)
            completionHandler(.cancelAuthenticationChallenge, nil)
            return
        }

        let fallbackURL = webView.url ?? url
        let credential = URLCredential(trust: serverTrust)
        nonisolated(unsafe) let trust = serverTrust
        // Off the main thread, since checking a certificate can wait on the network. (The async
        // SecTrust API must be called from the queue it's given, or it traps.)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let isTrusted = SecTrustEvaluateWithError(trust, nil)
            Task { @MainActor in
                guard let self else {
                    completionHandler(isTrusted ? .useCredential : .cancelAuthenticationChallenge, isTrusted ? credential : nil)
                    return
                }
                guard isTrusted else {
                    self.originSecurityState = .certificateError
                    self.pageFailure = .certificateFailure(url: self.webView.url ?? fallbackURL)
                    completionHandler(.cancelAuthenticationChallenge, nil)
                    return
                }
                self.originSecurityState = BrowserNavigation.originSecurityState(for: self.webView.url ?? fallbackURL)
                completionHandler(.useCredential, credential)
            }
        }
    }

    private func setMuted(_ muted: Bool) {
        guard isMuted != muted else {
            return
        }

        isMuted = muted
        mutedSyncedFrameIDs.removeAll()
        if muted {
            audibleMediaFrameIDs.removeAll()
            refreshAudioPlayingState()
        }

        for (frameID, frameInfo) in mediaFramesByID {
            if muted {
                mutedSyncedFrameIDs.insert(frameID)
            }
            applyMutedState(to: frameInfo)
        }
    }

    private func applyMutedState(to frameInfo: WKFrameInfo) {
        webView.callAsyncJavaScript(
            "window.__browserMediaController?.setMuted(muted);",
            arguments: ["muted": isMuted],
            in: frameInfo,
            in: .page,
            completionHandler: nil
        )
    }

    private func refreshAudioPlayingState() {
        let next = nativeMediaIsPlaying || !audibleMediaFrameIDs.isEmpty
        if isPlayingAudio != next {
            isPlayingAudio = next
            onStateDidChange?(self)
        }
        updateMediaPlaybackPollingSchedule()
    }

    func startMediaPlaybackMonitoring() {
        hasMountedMediaMonitoring = true
        updateMediaPlaybackPollingSchedule()
    }

    func setActiveForMediaPolling(_ isActive: Bool) {
        guard isActiveForMediaPolling != isActive else { return }
        isActiveForMediaPolling = isActive
        updateMediaPlaybackPollingSchedule()
    }

    private func updateMediaPlaybackPollingSchedule() {
        let shouldPoll = hasMountedMediaMonitoring && (isActiveForMediaPolling || isPlayingAudio || nativeMediaIsPlaying)
        if shouldPoll {
            guard mediaPlaybackPollTimer == nil else { return }
            pollNativeMediaPlaybackState()
            let timer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.pollNativeMediaPlaybackState()
                }
            }
            timer.tolerance = 0.5
            mediaPlaybackPollTimer = timer
        } else {
            stopMediaPlaybackMonitoring()
        }
    }

    private func stopMediaPlaybackMonitoring() {
        mediaPlaybackPollTimer?.invalidate()
        mediaPlaybackPollTimer = nil
    }

    private func pollNativeMediaPlaybackState() {
        webView.requestMediaPlaybackState { [weak self] state in
            guard let self else {
                return
            }

            let nextNativePlaying = state == .playing
            if self.nativeMediaIsPlaying != nextNativePlaying {
                self.nativeMediaIsPlaying = nextNativePlaying
                self.refreshAudioPlayingState()
            }
        }
    }

    private func refreshFromWebView(notify: Bool = true) {
        var didChange = false
        if pageFailure == nil {
            let nextURL = pendingNavigationURL ?? webView.url ?? url
            if url != nextURL {
                url = nextURL
                didChange = true
            }
        }

        let nextTitle: String
        if let webTitle = webView.title?.trimmingCharacters(in: .whitespacesAndNewlines), !webTitle.isEmpty {
            nextTitle = webTitle
        } else if title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || title == "New Tab" {
            nextTitle = BrowserNavigation.defaultTitle(for: url)
        } else {
            nextTitle = title
        }
        if title != nextTitle {
            title = nextTitle
            didChange = true
        }

        if isLoading != webView.isLoading {
            isLoading = webView.isLoading
            didChange = true
        }
        if canGoBack != webView.canGoBack {
            canGoBack = webView.canGoBack
            didChange = true
        }
        if canGoForward != webView.canGoForward {
            canGoForward = webView.canGoForward
            didChange = true
        }
        if originSecurityState != .certificateError {
            let nextSecurity = BrowserNavigation.originSecurityState(for: webView.url ?? url)
            if originSecurityState != nextSecurity {
                originSecurityState = nextSecurity
                didChange = true
            }
        }

        if notify && didChange {
            onStateDidChange?(self)
        }
    }

    private func clearFavicon() {
        faviconLoadTask?.cancel()
        faviconLoadTask = nil
        faviconRequestID = nil
        favicon = nil
    }

    private func clearFaviconIfNeeded(for nextURL: URL?) {
        let currentOrigin = url.flatMap(BrowserNavigation.originKey(for:))
        let nextOrigin = nextURL.flatMap(BrowserNavigation.originKey(for:))
        guard let currentOrigin,
              let nextOrigin,
              currentOrigin == nextOrigin else {
            clearFavicon()
            return
        }
    }

    private func refreshFavicon() {
        guard let pageURL = currentURL,
              BrowserNavigation.isAllowedNavigationURL(pageURL) else {
            clearFavicon()
            return
        }

        faviconLoadTask?.cancel()

        let requestID = UUID()
        faviconRequestID = requestID
        faviconLoadTask = Task { [weak self] in
            await self?.loadFavicon(for: pageURL, requestID: requestID)
        }
    }

    private func loadFavicon(for pageURL: URL, requestID: UUID) async {
        guard let image = await Self.fetchFavicon(for: pageURL, webView: webView),
              faviconRequestID == requestID else {
            return
        }

        favicon = image
        onFaviconDidLoad?(self, image)
    }

    private static let faviconURLSession: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.timeoutIntervalForRequest = 8
        config.timeoutIntervalForResource = 12
        return URLSession(configuration: config)
    }()

    static func fetchFavicon(for pageURL: URL, webView: WKWebView?) async -> NSImage? {
        let candidates = await faviconCandidateURLs(for: pageURL, webView: webView)

        for candidate in candidates {
            guard !Task.isCancelled else {
                return nil
            }

            do {
                var request = URLRequest(url: candidate)
                request.cachePolicy = .returnCacheDataElseLoad
                request.timeoutInterval = 8
                request.httpShouldHandleCookies = false

                let (data, response) = try await faviconURLSession.data(for: request)
                guard !Task.isCancelled else {
                    return nil
                }

                if let httpResponse = response as? HTTPURLResponse,
                   !(200..<300).contains(httpResponse.statusCode) {
                    continue
                }

                guard let image = NSImage(data: data), image.isValid else {
                    continue
                }

                return image
            } catch {
                continue
            }
        }

        return nil
    }

    private static func faviconCandidateURLs(for pageURL: URL, webView: WKWebView?) async -> [URL] {
        var urls: [URL] = []
        let script = """
        (() => Array.from(document.querySelectorAll('link[rel]'))
            .filter((link) => link.rel && link.rel.toLowerCase().includes('icon'))
            .map((link) => link.href)
            .filter(Boolean))()
        """

        if let webView,
           let rawIconURLs = try? await webView.evaluateJavaScript(script) as? [String] {
            urls.append(contentsOf: rawIconURLs.compactMap(URL.init(string:)))
        }

        if let fallbackURL = Self.defaultFaviconURL(for: pageURL) {
            urls.append(fallbackURL)
        }

        var seen = Set<String>()
        return urls.filter { url in
            guard BrowserNavigation.isAllowedNavigationURL(url) else {
                return false
            }

            return seen.insert(url.absoluteString).inserted
        }
    }

    private static func defaultFaviconURL(for pageURL: URL) -> URL? {
        guard var components = URLComponents(url: pageURL, resolvingAgainstBaseURL: false),
              components.host != nil else {
            return nil
        }

        components.path = "/favicon.ico"
        components.query = nil
        components.fragment = nil
        return components.url
    }

    private static func zoomLevelIndex(for zoom: CGFloat) -> Int {
        let nearest = nearestZoomLevel(to: zoom)
        return zoomLevels.firstIndex(of: nearest) ?? zoomLevels.firstIndex(of: 1.0) ?? 0
    }

    private static func nearestZoomLevel(to zoom: CGFloat) -> CGFloat {
        zoomLevels.min { lhs, rhs in
            abs(lhs - zoom) < abs(rhs - zoom)
        } ?? 1.0
    }

    private func handleNavigationFailure(_ error: Error) {
        guard !Self.shouldIgnoreNavigationFailure(error) else {
            return
        }

        let failedURL = pendingNavigationURL ?? webView.url ?? url
        pendingNavigationURL = nil
        url = failedURL
        let isCertificateError = updateOriginSecurityState(after: error)
        pageFailure = .navigationFailure(
            url: failedURL,
            error: error,
            isCertificateError: isCertificateError
        )
    }

    private static func shouldIgnoreNavigationFailure(_ error: Error) -> Bool {
        let nsError = error as NSError

        if nsError.domain == NSURLErrorDomain, nsError.code == NSURLErrorCancelled {
            return true
        }

        if nsError.domain == "WebKitErrorDomain", nsError.code == 102 {
            return true
        }

        return false
    }

    @discardableResult
    private func updateOriginSecurityState(after error: Error) -> Bool {
        let nsError = error as NSError
        let certificateErrorCodes: Set<Int> = [
            NSURLErrorServerCertificateHasBadDate,
            NSURLErrorServerCertificateUntrusted,
            NSURLErrorServerCertificateHasUnknownRoot,
            NSURLErrorServerCertificateNotYetValid,
            NSURLErrorClientCertificateRejected,
            NSURLErrorClientCertificateRequired,
            NSURLErrorSecureConnectionFailed
        ]

        if nsError.domain == NSURLErrorDomain, certificateErrorCodes.contains(nsError.code) {
            originSecurityState = .certificateError
            return true
        }

        return false
    }
}
