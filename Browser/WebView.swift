import SwiftUI
import WebKit

struct WebView: NSViewRepresentable {
    let webView: BrowserWebView?
    let cornerRadius: CGFloat
    let occlusionRects: [CGRect]
    let onMount: (() -> Void)?
    let focused: Bool

    init(
        webView: BrowserWebView?,
        cornerRadius: CGFloat = 0,
        occlusionRects: [CGRect] = [],
        focused: Bool = true,
        onMount: (() -> Void)? = nil
    ) {
        self.webView = webView
        self.cornerRadius = cornerRadius
        self.occlusionRects = occlusionRects
        self.focused = focused
        self.onMount = onMount
    }

    func makeNSView(context: Context) -> BrowserWebContainerView {
        let containerView = BrowserWebContainerView()
        containerView.cornerRadius = cornerRadius
        containerView.occlusionRects = occlusionRects
        containerView.onWebViewMounted = onMount
        containerView.isFocusedPane = focused
        containerView.setWebView(webView)
        return containerView
    }

    func updateNSView(_ nsView: BrowserWebContainerView, context: Context) {
        nsView.cornerRadius = cornerRadius
        nsView.occlusionRects = occlusionRects
        nsView.onWebViewMounted = onMount
        nsView.isFocusedPane = focused
        nsView.setWebView(webView)
    }
}

final class BrowserWebContainerView: NSView {
    private let webViewHost = NSView(frame: .zero)
    private var hostedWebView: BrowserWebView?
    private var isMountNotificationPending = false
    private var pendingWebView: BrowserWebView?
    private var hasPendingWebView = false
    private var fullscreenObservation: NSKeyValueObservation?

    var isFocusedPane = false {
        didSet {
            hostedWebView?.isFocusedPane = isFocusedPane
            if isFocusedPane && !oldValue && !isEditingTextOutsidePage {
                focusHostedContent()
            }
        }
    }
    var onWebViewMounted: (() -> Void)?
    var occlusionRects: [CGRect] = [] {
        didSet {
            guard occlusionRects != oldValue else {
                return
            }

            hostedWebView?.occlusionRects = occlusionRects
            window?.invalidateCursorRects(for: self)
            if let hostedWebView {
                window?.invalidateCursorRects(for: hostedWebView)
            }
        }
    }

    var cornerRadius: CGFloat = 0 {
        didSet {
            guard cornerRadius != oldValue else {
                return
            }

            updateCornerMask()
        }
    }

    init() {
        super.init(frame: .zero)

        wantsLayer = true
        layer?.cornerCurve = .continuous
        layer?.backgroundColor = NSColor.clear.cgColor
        webViewHost.translatesAutoresizingMaskIntoConstraints = true
        webViewHost.autoresizingMask = [.width, .height]
        webViewHost.frame = bounds
        addSubview(webViewHost)
        updateCornerMask()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    func setWebView(_ targetWebView: BrowserWebView?) {
        guard hostedWebView !== targetWebView else {
            return
        }

        if hostedWebView?.isElementFullscreenTransitionActive == true {
            pendingWebView = targetWebView
            hasPendingWebView = true
            return
        }

        pendingWebView = nil
        hasPendingWebView = false
        fullscreenObservation = nil
        if hostedWebView?.superview === webViewHost { hostedWebView?.removeFromSuperview() }
        hostedWebView = targetWebView
        isMountNotificationPending = false

        guard let targetWebView else {
            return
        }

        targetWebView.isFocusedPane = isFocusedPane
        targetWebView.occlusionRects = occlusionRects
        targetWebView.removeFromSuperview()
        targetWebView.translatesAutoresizingMaskIntoConstraints = true
        targetWebView.autoresizingMask = [.width, .height]
        targetWebView.frame = webViewHost.bounds
        webViewHost.addSubview(targetWebView)
        fullscreenObservation = targetWebView.observe(\.fullscreenState, options: [.new]) { [weak self] webView, _ in
            DispatchQueue.main.async {
                guard !webView.isElementFullscreenTransitionActive else {
                    return
                }

                self?.applyPendingWebViewIfReady()
            }
        }

        DispatchQueue.main.async { [weak self] in
            self?.isMountNotificationPending = true
            self?.notifyMountedIfReady()
        }
    }

    private func applyPendingWebViewIfReady() {
        guard hasPendingWebView else {
            return
        }

        if hostedWebView?.isElementFullscreenTransitionActive == true {
            return
        }

        let nextWebView = pendingWebView
        pendingWebView = nil
        hasPendingWebView = false
        setWebView(nextWebView)
    }

    override func layout() {
        super.layout()
        webViewHost.frame = bounds
        // WebKit controls the frame while the view is in its fullscreen window.
        if let hostedWebView, hostedWebView.superview === webViewHost {
            hostedWebView.frame = webViewHost.bounds
        }
        notifyMountedIfReady()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        notifyMountedIfReady()
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        if isPointOccluded(point) {
            return nil
        }

        return super.hitTest(point)
    }

    override func mouseDown(with event: NSEvent) {
        focusHostedContent()
        super.mouseDown(with: event)
    }

    private func notifyMountedIfReady() {
        guard isMountNotificationPending,
              let hostedWebView,
              hostedWebView.superview === webViewHost,
              window != nil else {
            return
        }

        layoutSubtreeIfNeeded()

        guard hostedWebView.bounds.width > 1,
              hostedWebView.bounds.height > 1 else {
            return
        }

        hostedWebView.frame = webViewHost.bounds
        hostedWebView.layoutSubtreeIfNeeded()
        // A newly shown tab shouldn't take the keyboard from a field being typed in, like an
        // address bar focused by New Tab.
        if isFocusedPane && !isEditingTextOutsidePage {
            focusHostedContent()
        }

        isMountNotificationPending = false
        onWebViewMounted?()
    }

    private var isEditingTextOutsidePage: Bool {
        guard let editor = window?.firstResponder as? NSTextView, editor.isFieldEditor else { return false }
        var view: NSView? = editor
        while let current = view {
            if current is WKWebView { return false }
            view = current.superview
        }
        return true
    }

    private func focusHostedContent() {
        guard let hostedWebView,
              window?.firstResponder !== hostedWebView else {
            return
        }

        window?.makeFirstResponder(hostedWebView)
    }

    private func updateCornerMask() {
        let resolvedCornerRadius = max(cornerRadius, 0)
        layer?.cornerRadius = resolvedCornerRadius
        layer?.masksToBounds = resolvedCornerRadius > 0
    }

    private func isPointOccluded(_ point: NSPoint) -> Bool {
        occlusionRects.contains { $0.contains(point) }
    }
}

final class BrowserWebView: WKWebView {
    var isFocusedPane = false
    private static let defaultInitialFrame = CGRect(x: 0, y: 0, width: 1280, height: 800)
    // Safari deliberately freezes the macOS token at 10_15_7. Keep the Safari
    // version current, though: compatibility-sensitive apps such as Google Docs
    // select different renderers from this token.
    private static let webKitBuildToken = "AppleWebKit/605.1.15 (KHTML, like Gecko)"
    private static let safariVersion: String = {
        let applicationURLs = [
            URL(fileURLWithPath: "/Applications/Safari.app"),
            URL(fileURLWithPath: "/System/Applications/Safari.app")
        ]

        for applicationURL in applicationURLs {
            if let version = Bundle(url: applicationURL)?
                .object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
               !version.isEmpty {
                return version
            }
        }

        let operatingSystem = ProcessInfo.processInfo.operatingSystemVersion
        return "\(operatingSystem.majorVersion).\(operatingSystem.minorVersion)"
    }()
    static let safariUserAgentSuffix = "Version/\(safariVersion) Safari/605.1.15"
    static let desktopSafariUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) \(webKitBuildToken) \(safariUserAgentSuffix)"
    private var isPointerShieldUpdatePending = false
    private var lastAppliedPointerShieldRects: [CGRect]? = []

    func resetPointerShieldState() {
        lastAppliedPointerShieldRects = []
        if !occlusionRects.isEmpty {
            updatePointerShield()
        }
    }

    var isElementFullscreenTransitionActive: Bool {
        Self.isElementFullscreenTransitionActive(fullscreenState)
    }

    var isElementFullscreenActiveForChrome: Bool {
        Self.isElementFullscreenActiveForChrome(fullscreenState)
    }

    static func isElementFullscreenTransitionActive(_ fullscreenState: WKWebView.FullscreenState) -> Bool {
        fullscreenState == .enteringFullscreen
            || fullscreenState == .inFullscreen
            || fullscreenState == .exitingFullscreen
    }

    static func isElementFullscreenActiveForChrome(_ fullscreenState: WKWebView.FullscreenState) -> Bool {
        fullscreenState == .enteringFullscreen || fullscreenState == .inFullscreen
    }

    var occlusionRects: [CGRect] = [] {
        didSet {
            guard occlusionRects != oldValue else {
                return
            }

            window?.invalidateCursorRects(for: self)
            updatePointerShield()
        }
    }

    func updateElementFullscreenPresentation(for fullscreenState: WKWebView.FullscreenState) {
        if Self.isElementFullscreenActiveForChrome(fullscreenState) {
            occlusionRects = []
        }
    }

    override init(frame: CGRect, configuration: WKWebViewConfiguration) {
        super.init(frame: frame == .zero ? Self.defaultInitialFrame : frame, configuration: configuration)
        allowsBackForwardNavigationGestures = true
        customUserAgent = Self.desktopSafariUserAgent
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        if isPointOccluded(point) {
            return nil
        }

        return super.hitTest(point)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard shouldHandleAsWebContentKey(event) else {
            return super.performKeyEquivalent(with: event)
        }

        // WebKit calls back through AppKit when web content does not handle a key.
        // Consume plain keys here to prevent AppKit's system beep without
        // re-dispatching the event into WKWebView and recursively re-entering
        // this path.
        return true
    }

    override func mouseMoved(with event: NSEvent) {
        if isEventInOccludedRegion(event) {
            updatePointerShield()
            return
        }

        super.mouseMoved(with: event)
    }

    override func mouseEntered(with event: NSEvent) {
        if isEventInOccludedRegion(event) {
            return
        }

        super.mouseEntered(with: event)
    }

    override func cursorUpdate(with event: NSEvent) {
        if isEventInOccludedRegion(event) {
            updatePointerShield()
            return
        }

        super.cursorUpdate(with: event)
    }

    static func makeConfiguration(pageScripts: [ComponentPageScript] = []) -> WKWebViewConfiguration {
        let configuration = WKWebViewConfiguration()
        configure(configuration, pageScripts: pageScripts)
        return configuration
    }

    static func configure(
        _ configuration: WKWebViewConfiguration,
        consoleMessageHandler: WKScriptMessageHandler? = nil,
        pageEventMessageHandler: WKScriptMessageHandler? = nil,
        mediaMessageHandler: WKScriptMessageHandler? = nil,
        pageContentMessageHandler: (WKScriptMessageHandlerWithReply & AnyObject)? = nil,
        pageScripts: [ComponentPageScript] = [],
        builtInScripts: [WKUserScript] = []
    ) {
        configuration.applicationNameForUserAgent = Self.safariUserAgentSuffix
        configuration.preferences.isElementFullscreenEnabled = true

        let preferences = WKWebpagePreferences()
        preferences.allowsContentJavaScript = true
        configuration.defaultWebpagePreferences = preferences

        let userContentController = configuration.userContentController
        if let consoleMessageHandler {
            userContentController.add(consoleMessageHandler, name: "browserConsole")
        }
        if let pageEventMessageHandler {
            configureWorlds(userContentController, scripts: pageScripts, handler: pageEventMessageHandler)
        }
        if let mediaMessageHandler {
            userContentController.add(mediaMessageHandler, name: "browserMedia")
        }
        if let pageContentMessageHandler {
            configureDetectorWorlds(userContentController, handler: pageContentMessageHandler)
            userContentController.addScriptMessageHandler(
                pageContentMessageHandler, contentWorld: .page, name: PageContentScripts.passkeyHandlerName
            )
        }
        installConfiguredScripts(
            on: userContentController,
            includeConsoleBridge: consoleMessageHandler != nil,
            includeMediaBridge: mediaMessageHandler != nil,
            pageScripts: pageScripts,
            builtInScripts: builtInScripts
        )
    }

    static func componentWorld(_ name: String) -> WKContentWorld { .world(name: "aria.component." + name) }

    static func configureDetectorWorlds(_ controller: WKUserContentController,
                                        handler: WKScriptMessageHandlerWithReply,
                                        previous: Set<String> = []) {
        let active = Set(PageContentScripts.Detector.activeWorlds.map(\.rawValue))
        for id in previous.union(active) {
            let detector = PageContentScripts.Detector(rawValue: id)
            controller.removeScriptMessageHandler(forName: PageContentScripts.handlerName, contentWorld: detector.world)
            if active.contains(id) {
                controller.addScriptMessageHandler(handler, contentWorld: detector.world, name: PageContentScripts.handlerName)
            }
        }
    }

    static func configureWorlds(_ controller: WKUserContentController, scripts: [ComponentPageScript],
                                handler: WKScriptMessageHandler, previous: Set<String> = []) {
        let active = Set(scripts.filter(\.isRunnable).map(\.component))
        for name in previous.union(active) {
            let world = componentWorld(name)
            controller.removeScriptMessageHandler(forName: "ariaPageEvent", contentWorld: world)
            if active.contains(name) { controller.add(handler, contentWorld: world, name: "ariaPageEvent") }
        }
    }

    static func replaceConfiguredScripts(
        on userContentController: WKUserContentController,
        includeConsoleBridge: Bool,
        includeMediaBridge: Bool,
        pageScripts: [ComponentPageScript],
        builtInScripts: [WKUserScript]
    ) {
        userContentController.removeAllUserScripts()
        installConfiguredScripts(
            on: userContentController,
            includeConsoleBridge: includeConsoleBridge,
            includeMediaBridge: includeMediaBridge,
            pageScripts: pageScripts,
            builtInScripts: builtInScripts
        )
    }

    private func isEventInOccludedRegion(_ event: NSEvent) -> Bool {
        isPointOccluded(convert(event.locationInWindow, from: nil))
    }

    private func isPointOccluded(_ point: NSPoint) -> Bool {
        bounds.contains(point) && occlusionRects.contains { $0.contains(point) }
    }

    private func shouldHandleAsWebContentKey(_ event: NSEvent) -> Bool {
        guard event.type == .keyDown,
              window?.firstResponder === self,
              let characters = event.charactersIgnoringModifiers,
              !characters.isEmpty else {
            return false
        }

        let modifiers = event.modifierFlags.intersection([.command, .option, .control])
        guard modifiers.isEmpty else {
            return false
        }

        return !Self.containsAppKitFunctionKey(characters)
    }

    private static func containsAppKitFunctionKey(_ characters: String) -> Bool {
        characters.unicodeScalars.contains { scalar in
            scalar.value >= 0xF700 && scalar.value <= 0xF8FF
        }
    }

    private func updatePointerShield() {
        guard !isPointerShieldUpdatePending else {
            return
        }

        isPointerShieldUpdatePending = true

        DispatchQueue.main.async { [weak self] in
            guard let self else {
                return
            }

            self.isPointerShieldUpdatePending = false
            let rects = self.normalizedOcclusionRects()
            guard rects != self.lastAppliedPointerShieldRects else {
                return
            }
            self.lastAppliedPointerShieldRects = rects
            self.evaluateJavaScript(Self.pointerShieldScript(rects: rects), completionHandler: nil)
        }
    }

    private func normalizedOcclusionRects() -> [CGRect] {
        occlusionRects.compactMap { rect in
            let intersection = rect.intersection(bounds)
            guard !intersection.isNull,
                  intersection.width > 0,
                  intersection.height > 0 else {
                return nil
            }

            return intersection
        }
    }

    private static func pointerShieldScript(rects: [CGRect]) -> String {
        let rectsJSON = rectsJSONLiteral(for: rects)

        return #"""
        (() => {
          const rootId = "__browserPointerShields";
          const rects = \#(rectsJSON);
          let root = document.getElementById(rootId);

          if (rects.length === 0) {
            if (root) root.remove();
            return;
          }

          if (!root) {
            root = document.createElement("div");
            root.id = rootId;
            root.setAttribute("aria-hidden", "true");
            Object.assign(root.style, {
              position: "fixed",
              left: "0",
              top: "0",
              width: "0",
              height: "0",
              zIndex: "2147483647",
              pointerEvents: "none"
            });
            (document.documentElement || document.body).appendChild(root);
          }

          while (root.children.length > rects.length) {
            root.lastChild.remove();
          }

          const block = event => {
            event.preventDefault();
            event.stopPropagation();
          };
          const stop = event => event.stopPropagation();
          const eventNames = ["click", "dblclick", "mousedown", "mouseup", "mousemove", "mouseover", "mouseout", "pointerdown", "pointerup", "pointermove", "pointerover", "pointerout"];

          rects.forEach((rect, index) => {
            let shield = root.children[index];
            if (!shield) {
              shield = document.createElement("div");
              shield.addEventListener("contextmenu", block, true);
              for (const name of eventNames) {
                shield.addEventListener(name, stop, true);
              }
              root.appendChild(shield);
            }

            Object.assign(shield.style, {
              position: "fixed",
              left: `${rect.left}px`,
              top: `${rect.top}px`,
              width: `${rect.width}px`,
              height: `${rect.height}px`,
              zIndex: "2147483647",
              background: "transparent",
              cursor: "auto",
              pointerEvents: "auto"
            });
          });
        })();
        """#
    }

    /// Serializes the shield rects as a JSON array literal that can be embedded
    /// directly into the injected script. Using `JSONSerialization` keeps the
    /// payload well-formed regardless of the values instead of hand-splicing
    /// numbers into a string template.
    private static func rectsJSONLiteral(for rects: [CGRect]) -> String {
        let payload = rects.map { rect in
            [
                "left": Double(rect.minX),
                "top": Double(rect.minY),
                "width": Double(rect.width),
                "height": Double(rect.height)
            ]
        }

        guard let data = try? JSONSerialization.data(withJSONObject: payload),
              let json = String(data: data, encoding: .utf8) else {
            return "[]"
        }

        return json
    }

    private static func installConfiguredScripts(
        on userContentController: WKUserContentController,
        includeConsoleBridge: Bool,
        includeMediaBridge: Bool,
        pageScripts: [ComponentPageScript],
        builtInScripts: [WKUserScript]
    ) {
        builtInScripts.forEach(userContentController.addUserScript)

        if includeConsoleBridge {
            userContentController.addUserScript(WKUserScript(
                source: consoleBridgeScript,
                injectionTime: .atDocumentStart,
                forMainFrameOnly: false
            ))
        }

        if includeMediaBridge {
            userContentController.addUserScript(WKUserScript(
                source: mediaStateBridgeScript,
                injectionTime: .atDocumentStart,
                forMainFrameOnly: false
            ))
        }

        for script in pageScripts where script.isRunnable {
            userContentController.addUserScript(WKUserScript(
                source: wrappedPageScriptSource(for: script),
                injectionTime: webKitInjectionTime(for: script.runAt),
                forMainFrameOnly: !script.allFrames,
                in: componentWorld(script.component)
            ))
        }
    }

    private static func webKitInjectionTime(for runAt: ComponentPageScriptRunAt) -> WKUserScriptInjectionTime {
        switch runAt {
        case .documentStart:
            return .atDocumentStart
        case .documentEnd:
            return .atDocumentEnd
        }
    }

    private static func wrappedPageScriptSource(for script: ComponentPageScript) -> String {
        return #"""
        (() => {
          const scriptID = __ARIA_PAGE_SCRIPT_ID__;
          const componentName = __ARIA_PAGE_SCRIPT_COMPONENT__;
          const patterns = __ARIA_PAGE_SCRIPT_PATTERNS__;
          const escapeRegExp = value => value.replace(/[.*+?^${}()|[\]\\]/g, "\\$&");
          const wildcardToRegExp = value => new RegExp(`^${String(value).split("*").map(escapeRegExp).join(".*")}$`);
          const matchesHost = (pattern, host) => {
            const normalizedPattern = String(pattern || "*").toLowerCase();
            const normalizedHost = String(host || "").toLowerCase();
            if (normalizedPattern === "*" || normalizedPattern === "") return true;
            if (normalizedPattern.startsWith("*.")) {
              const base = normalizedPattern.slice(2);
              return normalizedHost === base || normalizedHost.endsWith(`.${base}`);
            }
            return wildcardToRegExp(normalizedPattern).test(normalizedHost);
          };
          const matchesPattern = pattern => {
            const normalizedPattern = String(pattern || "").trim();
            if (!normalizedPattern || normalizedPattern === "*" || normalizedPattern === "<all_urls>") return true;

            const url = new URL(location.href);
            const match = normalizedPattern.match(/^(\*|https?|file):\/\/([^/]*)(\/.*)?$/i);
            if (!match) {
              if (!normalizedPattern.includes("/") && !normalizedPattern.includes(":")) {
                return matchesHost(normalizedPattern, url.hostname);
              }
              return wildcardToRegExp(normalizedPattern).test(location.href);
            }

            const expectedScheme = match[1].toLowerCase();
            const actualScheme = url.protocol.replace(/:$/, "").toLowerCase();
            if (expectedScheme !== "*" && expectedScheme !== actualScheme) return false;

            const hostPattern = match[2] || "*";
            if (actualScheme !== "file" && !matchesHost(hostPattern, url.hostname)) return false;

            const pathPattern = match[3] || "/*";
            return wildcardToRegExp(pathPattern).test(`${url.pathname}${url.search}${url.hash}`);
          };

          if (!patterns.some(matchesPattern)) return;

          const aria = Object.freeze({
            emit(name, data) {
              if (typeof name !== "string" || !name) return;
              try {
                const payload = JSON.stringify({
                  component: componentName,
                  name,
                  data: data === undefined ? null : data,
                  origin: String(location.origin || ""),
                  href: String(location.href || "")
                });
                window.webkit?.messageHandlers?.ariaPageEvent?.postMessage(payload);
              } catch (_) {}
            }
          });

          try {
        __ARIA_PAGE_SCRIPT_SOURCE__
          } catch (error) {
            console.error(`[Aria PageScript: ${scriptID}]`, error);
          }
        })();
        """#
        .replacingOccurrences(of: "__ARIA_PAGE_SCRIPT_ID__", with: javascriptStringLiteral(script.id))
        .replacingOccurrences(of: "__ARIA_PAGE_SCRIPT_COMPONENT__", with: javascriptStringLiteral(script.component))
        .replacingOccurrences(of: "__ARIA_PAGE_SCRIPT_PATTERNS__", with: javascriptArrayLiteral(script.matches))
        .replacingOccurrences(of: "__ARIA_PAGE_SCRIPT_SOURCE__", with: indentedScriptSource(script.code))
    }

    private static func javascriptStringLiteral(_ value: String) -> String {
        guard let data = try? JSONEncoder().encode(value),
              let literal = String(data: data, encoding: .utf8) else {
            return "\"\""
        }

        return literal
    }

    private static func javascriptArrayLiteral(_ values: [String]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: values),
              let literal = String(data: data, encoding: .utf8) else {
            return "[]"
        }

        return literal
    }

    private static func indentedScriptSource(_ source: String) -> String {
        source
            .components(separatedBy: .newlines)
            .map { "            \($0)" }
            .joined(separator: "\n")
    }

    private static let mediaStateBridgeScript = #"""
    (() => {
      if (window.__browserMediaController) return;

      const frameID = (globalThis.crypto && typeof globalThis.crypto.randomUUID === "function")
        ? globalThis.crypto.randomUUID()
        : `${Date.now()}-${Math.random().toString(36).slice(2)}`;
      const priorMutedByElement = new WeakMap();
      const audioContexts = new Set();
      const suspendedByMute = new Set();
      const contextMethods = new WeakMap();
      let isMuted = false;
      let reportTimer = null;
      let hasRegistered = false;
      let lastReportedPlaying = null;

      const mediaElements = () => Array.from(document.querySelectorAll("audio, video"));

      const postState = (override, force = false, unloading = false) => {
        const isPlayingAudio = override ?? (!isMuted && (
          mediaElements().some(element => !element.paused && !element.ended && !element.muted && element.volume > 0) ||
          Array.from(audioContexts).some(context => context.state === "running")
        ));

        if (!unloading && hasRegistered && !force && isPlayingAudio === lastReportedPlaying) {
          return;
        }
        hasRegistered = true;
        lastReportedPlaying = isPlayingAudio;

        try {
          window.webkit.messageHandlers.browserMedia.postMessage({
            type: unloading ? "unload" : "state",
            frameID,
            isPlayingAudio
          });
        } catch (_) {}
      };

      const scheduleReport = () => {
        if (reportTimer !== null) return;
        reportTimer = setTimeout(() => {
          reportTimer = null;
          postState();
        }, 40);
      };

      const applyMutedToElement = element => {
        if (!(element instanceof HTMLMediaElement)) return;

        if (isMuted) {
          if (!priorMutedByElement.has(element)) priorMutedByElement.set(element, element.muted);
          if (!element.muted) element.muted = true;
        } else if (priorMutedByElement.has(element)) {
          element.muted = priorMutedByElement.get(element);
          priorMutedByElement.delete(element);
        }
      };

      const untrackAudioContext = context => {
        audioContexts.delete(context);
        suspendedByMute.delete(context);
      };

      const trackAudioContext = (context, resume, suspend) => {
        if (!context || context.state === "closed" || audioContexts.has(context)) return context;
        audioContexts.add(context);
        contextMethods.set(context, { resume, suspend });
        const onStateChange = () => {
          if (context.state === "closed") {
            untrackAudioContext(context);
            context.removeEventListener("statechange", onStateChange);
            scheduleReport();
            return;
          }
          if (isMuted && context.state === "running") {
            suspendedByMute.add(context);
            suspend.call(context).catch(() => {});
          }
          scheduleReport();
        };
        context.addEventListener("statechange", onStateChange);

        if (isMuted && context.state === "running") {
          suspendedByMute.add(context);
          suspend.call(context).catch(() => {});
        }
        scheduleReport();
        return context;
      };

      const wrapAudioContext = constructorName => {
        const Original = window[constructorName];
        if (typeof Original !== "function" || !Original.prototype) return;

        const originalResume = Original.prototype.resume;
        const originalSuspend = Original.prototype.suspend;
        const originalClose = Original.prototype.close;
        if (typeof originalResume !== "function" || typeof originalSuspend !== "function") return;

        Original.prototype.resume = function(...args) {
          trackAudioContext(this, originalResume, originalSuspend);
          if (isMuted) {
            suspendedByMute.add(this);
            return Promise.resolve();
          }
          return originalResume.apply(this, args);
        };

        if (typeof originalClose === "function") {
          Original.prototype.close = function(...args) {
            untrackAudioContext(this);
            scheduleReport();
            return originalClose.apply(this, args);
          };
        }

        const Wrapped = new Proxy(Original, {
          construct(target, args, newTarget) {
            const context = Reflect.construct(target, args, newTarget);
            return trackAudioContext(context, originalResume, originalSuspend);
          }
        });

        try {
          window[constructorName] = Wrapped;
        } catch (_) {}
      };

      const setMuted = muted => {
        const nextMuted = Boolean(muted);
        if (isMuted === nextMuted) {
          if (isMuted) {
            mediaElements().forEach(applyMutedToElement);
          }
          return;
        }

        isMuted = nextMuted;
        mediaElements().forEach(applyMutedToElement);

        if (isMuted) {
          audioContexts.forEach(context => {
            if (context.state === "closed") {
              untrackAudioContext(context);
              return;
            }
            if (context.state !== "running") return;
            const methods = contextMethods.get(context);
            if (!methods) return;
            suspendedByMute.add(context);
            methods.suspend.call(context).catch(() => {});
          });
        } else {
          Array.from(suspendedByMute).forEach(context => {
            suspendedByMute.delete(context);
            if (context.state === "closed") {
              untrackAudioContext(context);
              return;
            }
            const methods = contextMethods.get(context);
            if (methods && context.state === "suspended") {
              methods.resume.call(context).catch(() => {});
            }
          });
        }

        scheduleReport();
      };

      Object.defineProperty(window, "__browserMediaController", {
        value: Object.freeze({ setMuted }),
        configurable: false,
        writable: false
      });

      wrapAudioContext("AudioContext");
      wrapAudioContext("webkitAudioContext");

      ["play", "playing", "pause", "ended", "volumechange", "emptied"].forEach(eventName => {
        document.addEventListener(eventName, event => {
          applyMutedToElement(event.target);
          scheduleReport();
        }, true);
      });

      const containsMedia = node => {
        if (!node || node.nodeType !== 1 || node.id === "__browserPointerShields") return false;
        if (node instanceof HTMLMediaElement) return true;
        return typeof node.getElementsByTagName === "function" && (
          node.getElementsByTagName("audio").length > 0 ||
          node.getElementsByTagName("video").length > 0
        );
      };

      const observer = new MutationObserver(records => {
        let addedMedia = false;
        let removedMedia = false;
        for (const record of records) {
          for (const node of record.addedNodes) {
            if (containsMedia(node)) {
              addedMedia = true;
              if (isMuted) {
                if (node instanceof HTMLMediaElement) applyMutedToElement(node);
                else node.querySelectorAll("audio, video").forEach(applyMutedToElement);
              }
            }
          }
          if (!removedMedia && lastReportedPlaying) {
            for (const node of record.removedNodes) {
              if (containsMedia(node)) {
                removedMedia = true;
                break;
              }
            }
          }
        }
        if (addedMedia || removedMedia) {
          scheduleReport();
        }
      });
      observer.observe(document, { childList: true, subtree: true });

      window.addEventListener("pagehide", () => postState(false, true, true), { once: true });
      postState(undefined, true);
    })();
    """#

    private static let consoleBridgeScript = #"""
    (() => {
      if (window.__browserConsoleBridgeInstalled) return;
      window.__browserConsoleBridgeInstalled = true;

      const MAX_VALUE_LENGTH = 2048;
      const MAX_MESSAGE_LENGTH = 4096;
      const truncate = text => text.length > MAX_VALUE_LENGTH ? `${text.slice(0, MAX_VALUE_LENGTH)}…` : text;
      const formatElement = el => {
        const tag = (el.tagName || "element").toLowerCase();
        const id = el.id ? `#${el.id}` : "";
        const cls = typeof el.className === "string" && el.className.trim()
          ? `.${el.className.trim().split(/\s+/).slice(0, 3).join(".")}`
          : "";
        return `<${tag}${id}${cls}>`;
      };

      const post = (level, values, source = "page") => {
        try {
          const message = values.map(value => {
            try {
              if (typeof value === "string") return truncate(value);
              if (value instanceof Error) return truncate(`${value.name}: ${value.message}\n${value.stack || ""}`);
              if (value instanceof Element) return formatElement(value);
              if (typeof value === "undefined") return "undefined";
              const serialized = JSON.stringify(value);
              return serialized === undefined ? String(value) : truncate(serialized);
            } catch (_) {
              return truncate(String(value));
            }
          }).join(" ");
          window.webkit.messageHandlers.browserConsole.postMessage({
            level,
            source,
            url: String(location.href),
            message: message.length > MAX_MESSAGE_LENGTH ? `${message.slice(0, MAX_MESSAGE_LENGTH)}…` : message
          });
        } catch (_) {}
      };

      for (const level of ["debug", "log", "info", "warn", "error"]) {
        const original = console[level];
        console[level] = function(...values) {
          post(level, values);
          return original.apply(this, values);
        };
      }

      if (window === window.top) {
        const diagnostics = (phase) => {
          const connection = navigator.connection || navigator.webkitConnection || navigator.mozConnection;
          let localStorageAvailable = false;
          try {
            localStorageAvailable = !!window.localStorage;
          } catch (_) {}

          post("debug", [{
            phase,
            userAgent: navigator.userAgent,
            cookieEnabled: navigator.cookieEnabled,
            webdriver: navigator.webdriver,
            saveData: connection ? connection.saveData : null,
            effectiveType: connection ? connection.effectiveType : null,
            hardwareConcurrency: navigator.hardwareConcurrency,
            language: navigator.language,
            languages: navigator.languages,
            localStorageAvailable,
            url: location.href
          }], "diagnostic");
        };

        diagnostics("document-start");
        window.addEventListener("DOMContentLoaded", () => diagnostics("dom-content-loaded"), { once: true });
        window.addEventListener("load", () => diagnostics("window-load"), { once: true });
      }
    })();
    """#

}

final class BrowserConsoleScriptMessageHandler: NSObject, WKScriptMessageHandler {
    weak var browser: BrowserState?

    init(browser: BrowserState) {
        self.browser = browser
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        Task { @MainActor [weak browser] in
            browser?.receiveConsoleMessage(message.body)
        }
    }
}

final class BrowserPageEventScriptMessageHandler: NSObject, WKScriptMessageHandler {
    weak var browser: BrowserState?

    init(browser: BrowserState) {
        self.browser = browser
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        let body = message.body
        let webView = message.webView as? BrowserWebView
        let frameInfo = message.frameInfo
        let world = message.world.name
        Task { @MainActor [weak browser] in
            browser?.receivePageEventMessage(
                body,
                webView: webView,
                frameInfo: frameInfo, world: world
            )
        }
    }
}

final class BrowserMediaScriptMessageHandler: NSObject, WKScriptMessageHandler {
    weak var browser: BrowserState?

    init(browser: BrowserState) {
        self.browser = browser
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        Task { @MainActor [weak browser] in
            browser?.receiveMediaStateMessage(
                message.body,
                webView: message.webView as? BrowserWebView,
                frameInfo: message.frameInfo
            )
        }
    }
}
