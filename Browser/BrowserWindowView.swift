import AppKit
import SwiftUI

private struct PanelPointerRegion: NSViewRepresentable {
    let moved: (CGPoint?) -> Void

    func makeNSView(context: Context) -> Tracker { Tracker() }
    func updateNSView(_ view: Tracker, context: Context) { view.moved = moved }

    final class Tracker: NSView {
        var moved: ((CGPoint?) -> Void)?
        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            trackingAreas.forEach(removeTrackingArea)
            addTrackingArea(NSTrackingArea(rect: .zero,
                options: [.mouseEnteredAndExited, .mouseMoved, .activeInKeyWindow, .inVisibleRect],
                owner: self, userInfo: nil))
        }
        override func mouseEntered(with event: NSEvent) { mouseMoved(with: event) }
        override func mouseMoved(with event: NSEvent) { moved?(convert(event.locationInWindow, from: nil)) }
        override func mouseExited(with event: NSEvent) { moved?(nil) }
    }
}

private struct LoadingBezelPill: View {
    @State private var isPulsing = false

    var body: some View {
        Capsule(style: .continuous)
            .fill(Color.white.opacity(isPulsing ? 0.86 : 0.34))
            .frame(width: isPulsing ? 46 : 34, height: 3)
            .shadow(color: Color.white.opacity(isPulsing ? 0.32 : 0.12), radius: 2)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
            .animation(.easeInOut(duration: 0.72).repeatForever(autoreverses: true), value: isPulsing)
            .onAppear {
                isPulsing = true
            }
    }
}

private struct BrowserSettingsContext {
    let keybindStore: KeybindStore
    let profileStore: ProfileStore
    let defaultBrowser: DefaultBrowserController
    let layoutDraftStore: LayoutEditorDraftStore
    let windowSize: CGSize
    let contentBounds: CGRect
    let previewTab: BrowserTab?
    let previewSnapshot: NSImage?
    let runtimeState: RuntimeState
    let previewEnvironment: LayoutEnvironment
    let windowBackground: AnyView
}

private struct BrowserContentView: View {
    @ObservedObject var tab: BrowserTab
    @ObservedObject var browser: BrowserState
    @ObservedObject var layoutStore: LayoutStore

    let layoutEnvironment: LayoutEnvironment
    let settingsContext: BrowserSettingsContext
    let shouldMountWebView: Bool
    let webCornerRadius: CGFloat
    let occlusionRects: [CGRect]
    let onWebViewMounted: () -> Void

    @ViewBuilder
    var body: some View {
        if let page = BrowserInternalPage.page(for: tab.url) {
            ZStack(alignment: .topLeading) {
                Color(nsColor: .windowBackgroundColor)
                    .allowsHitTesting(false)

                BrowserInternalPageView(
                    page: page,
                    browser: browser,
                    layoutStore: layoutStore,
                    layoutEnvironment: layoutEnvironment,
                    settingsContext: settingsContext,
                    onClose: {
                        browser.closeTab(id: tab.id)
                    }
                )
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipShape(RoundedRectangle(cornerRadius: webCornerRadius, style: .continuous))
        } else if shouldMountWebView {
            WebView(
                webView: tab.webView,
                cornerRadius: webCornerRadius,
                occlusionRects: occlusionRects,
                onMount: onWebViewMounted
            )
            .id(tab.id)
        } else {
            Color.white
                .clipShape(RoundedRectangle(cornerRadius: webCornerRadius, style: .continuous))
                .allowsHitTesting(false)
        }
    }
}

private struct BrowserInternalPageView: View {
    let page: BrowserInternalPage
    @ObservedObject var browser: BrowserState
    @ObservedObject var layoutStore: LayoutStore
    let layoutEnvironment: LayoutEnvironment
    let settingsContext: BrowserSettingsContext
    let onClose: () -> Void

    var body: some View {
        switch page {
        case .settings(let section):
            BrowserSettingsPage(
                section: section,
                browser: browser,
                layoutStore: layoutStore,
                layoutDraftStore: settingsContext.layoutDraftStore,
                keybindStore: settingsContext.keybindStore,
                profileStore: settingsContext.profileStore,
                defaultBrowser: settingsContext.defaultBrowser,
                windowSize: settingsContext.windowSize,
                contentBounds: settingsContext.contentBounds,
                previewTab: settingsContext.previewTab,
                previewSnapshot: settingsContext.previewSnapshot,
                runtimeState: settingsContext.runtimeState,
                previewEnvironment: settingsContext.previewEnvironment,
                windowBackground: settingsContext.windowBackground,
                onSectionChange: { newSection in
                    browser.openInternalPage(.settings(section: newSection))
                }
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .component(let route):
            ZStack {
                BrowserChromeBackground(
                    bezelStyle: browser.bezelStyle,
                    cornerRadius: 0,
                    effect: .liquidGlass(
                        style: .regular,
                        tintColor: NSColor.black.withAlphaComponent(0.16)
                    ),
                    accentColor: browser.accentNSColor
                )
                .ignoresSafeArea()

                if let definition = layoutStore.userComponents.first(where: { $0.opensAs == .page && $0.pageRoute == route }) {
                    ComponentView(
                        node: LayoutNode(id: "page-\(definition.type)", type: definition.type),
                        host: definition.type,
                        axis: .vertical,
                        fills: true,
                        environment: layoutEnvironment
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                } else {
                    VStack(spacing: 12) {
                        Image(systemName: "puzzlepiece.extension")
                            .font(.system(size: 32, weight: .medium))
                            .foregroundStyle(.secondary)
                        Text("browser://\(route)")
                            .font(.system(size: 16, weight: .semibold))
                        Text("No installed page add-on handles this address.")
                            .font(.system(size: 13))
                            .foregroundStyle(.secondary)
                        Button("Close Tab", action: onClose)
                            .buttonStyle(.bordered)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .onExitCommand(perform: onClose)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

struct BrowserWindowView: View {
    @StateObject private var browser = BrowserState()
    @StateObject private var windowReference = WindowReference()
    @ObservedObject var externalURLRouter: BrowserExternalURLRouter

    @ObservedObject private var layoutStore = LayoutStore.shared
    @ObservedObject private var keybindStore = KeybindStore.shared
    @ObservedObject private var profileStore = ProfileStore.shared
    @ObservedObject private var defaultBrowser = DefaultBrowserController.shared
    @StateObject private var runtime = ComponentRuntime()
    @StateObject private var layoutDraftStore = LayoutEditorDraftStore()
    /// Components open because the pointer is over their hover area or over them,
    /// including for a moment after it leaves.
    @State private var hovered: Set<String> = []
    @State private var pendingHoverClose: [String: DispatchWorkItem] = [:]
    /// Panels with `closeAfter` waiting to close themselves, by name.
    @State private var pendingAutoClose: [String: DispatchWorkItem] = [:]
    /// Panels with `closeAfter` the pointer is over, which don't close themselves yet.
    @State private var pointerOverPanels: Set<String> = []
    @State private var commandKeyMonitor: Any?
    @State private var webViewOcclusionRootRects: [CGRect] = []
    @State private var externalURLRegistrationID: UUID?
    private let topChromeHeight: CGFloat = 6
    private let nativeTitlebarChromeHeight: CGFloat = 28
    private let contentInset: CGFloat = 6
    private let shellCornerRadius: CGFloat = 20
    private var webCornerRadius: CGFloat {
        max(shellCornerRadius - contentInset, 0)
    }

    private var isOnboardingPresented: Bool {
        layoutStore.hasLoadedComponents
            && layoutStore.userComponents.isEmpty
            && layoutStore.componentErrors.isEmpty
            && !profileStore.activeProfile.skipEmptyOnboarding
    }

    private var isLayoutEditorActive: Bool {
        if case .settings(section: .layout) = BrowserInternalPage.page(for: browser.activeTab?.url) {
            return true
        }
        return false
    }

    /// Whether the layout places the traffic lights. Without them, macOS shows its own.
    private var hasCustomWindowControls: Bool {
        layoutStore.document.trafficLights != nil
    }

    private var showsNativeWindowControls: Bool {
        isOnboardingPresented || !hasCustomWindowControls
    }

    private var effectiveTopChromeHeight: CGFloat {
        showsNativeWindowControls ? nativeTitlebarChromeHeight : topChromeHeight
    }

    private var preferredColorScheme: ColorScheme? {
        browser.accentPrefersDarkForeground ? .light : .dark
    }

    private var runtimeState: RuntimeState {
        let uses = Set(layoutStore.userComponents.flatMap(\.uses))
        let includeHistoryData = isLayoutEditorActive || browser.address.isEditing
            || (layoutStore.userComponents + layoutStore.instanceDefinitions).contains {
                $0.uses.contains("history") && (isPageTabOpen($0) || isOpen($0.type) || $0.activator(.when) != nil)
            }
        return browser.addonState(
            isDefaultBrowser: defaultBrowser.isDefaultBrowser,
            uses: uses,
            includeHistoryData: includeHistoryData
        )
    }

    private var componentProps: [String: [String: JSONValue]] {
        LayoutStore.renderProps(in: renderDocument, components: layoutStore.userComponents)
    }

    /// The window's layout with what Aria draws over pages, so components placed in either render.
    private var renderDocument: LayoutDocument {
        var merged = layoutStore.document
        merged.root += layoutStore.renderedPageContent.root
        return merged
    }

    /// What the lists in the layout show, by source, as many as the longest list of each takes.
    private var listRows: [ListSource: [AnyJSON]] {
        var limits: [ListSource: Int] = [:]
        for list in layoutStore.document.allNodes + layoutStore.pageContent.allNodes where list.isList {
            limits[list.listSettings.source] = max(limits[list.listSettings.source] ?? 0, list.listSettings.limit)
        }
        let suggestions = runtime.items["Suggestions"] ?? []
        return limits.reduce(into: [:]) { rows, entry in
            rows[entry.key] = ListRows.rows(entry.key, browser: browser, limit: entry.value, suggestions: suggestions)
        }
    }

    private func renderInput(rows: [ListSource: [AnyJSON]]) -> RenderInput {
        let document = renderDocument
        var input = RenderInput(sources: LayoutStore.renderSources(layoutStore.sources, in: document,
                                                                   components: layoutStore.userComponents),
                                props: componentProps, state: runtimeState)
        LayoutStore.addRows(to: &input, sources: layoutStore.sources, in: document,
                            components: layoutStore.userComponents) { list in
            Array((rows[list.listSettings.source] ?? []).prefix(max(0, list.listSettings.limit)))
        }
        return input
    }

    private var renderInput: RenderInput { renderInput(rows: listRows) }

    var body: some View {
        GeometryReader { proxy in
            windowCanvas(size: proxy.size)
        }
        .ignoresSafeArea()
        .preferredColorScheme(preferredColorScheme)
        .background(
            WindowAccessor { window in
                WindowAccessor.configureBrowserWindow(
                    window,
                    bezelStyle: browser.bezelStyle,
                    accentColor: browser.accentNSColor,
                    hidesStandardWindowButtons: !showsNativeWindowControls
                )
                windowReference.update(window)
                browser.attachWindow(window)
                externalURLRegistrationID = externalURLRouter.register(
                    browser: browser,
                    window: window,
                    existingID: externalURLRegistrationID
                )
            }
        )
        // Menu commands go through components first, so one can take them over.
        .focusedSceneValue(\.browserCommandActions, BrowserCommandActions(
            hasFindQuery: !browser.findQuery.isEmpty,
            run: { runCommand($0, origin: .userAction) }
        ))
        .task(id: renderInput) { [input = renderInput] in await runtime.update(input) }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            layoutStore.reloadConfigIfErrored()
            layoutStore.reloadComponents()
            keybindStore.reload()
            defaultBrowser.refresh()
        }
        .onChange(of: profileStore.activeProfileID) { _, newID in
            if let profile = profileStore.profile(withID: newID) {
                clearHover()
                runtime.closeAll()
                browser.switchProfile(to: profile)
            }
        }
        .onChange(of: layoutStore.document) { previous, current in
            // Close panels whose trigger changed, components no longer placed, and panels that were removed.
            for owner in previous.panels {
                let next = current.node(owner.id)?.settings
                if owner.settings.triggers != next?.triggers || owner.settings.alwaysShowing != next?.alwaysShowing {
                    forceClose(owner.panelKey)
                }
            }
            for definition in layoutStore.userComponents where !layoutStore.isActive(definition) {
                forceClose(definition.type)
            }
            for name in runtime.toggled.union(hovered)
            where LayoutDocument.panelID(name) != nil && layoutStore.definition(for: name) == nil {
                forceClose(name)
            }
            browser.updateComponentPageScripts(layoutStore.activePageScripts)
            syncBrowserHooks()
        }
        .onChange(of: layoutStore.sources) { _, _ in
            syncBrowserHooks()
        }
        .onChange(of: layoutStore.activePageScripts) { _, scripts in
            browser.updateComponentPageScripts(scripts)
        }
        .onAppear {
            defaultBrowser.refresh()
            browser.updateComponentPageScripts(layoutStore.activePageScripts)
            syncBrowserHooks()
            installCommandKeyMonitorIfNeeded()
        }
        .onChange(of: browser.isElementFullscreenActive) { _, isActive in
            guard isActive else {
                return
            }

            clearHover()
            webViewOcclusionRootRects = []
        }
        .onDisappear {
            externalURLRouter.unregister(id: externalURLRegistrationID)
            externalURLRegistrationID = nil
            removeCommandKeyMonitor()
        }
    }

    private func windowCanvas(size: CGSize) -> some View {
        let isElementFullscreenActive = browser.isElementFullscreenActive
        let topInset = isElementFullscreenActive ? topChromeHeight : effectiveTopChromeHeight
        let bounds = CGRect(
            x: contentInset,
            y: topInset,
            width: max(0, size.width - 2 * contentInset),
            height: max(0, size.height - topInset - contentInset)
        )
        let document = layoutStore.document
        let hidden = closedViews(in: document)
        let frames = WindowFrames(document, in: bounds, hidden: hidden) { natural($0) }
        let isShowingInternalPage = BrowserInternalPage.page(for: browser.activeTab?.url) != nil
        let webRect: CGRect
        if isElementFullscreenActive {
            webRect = bounds
        } else if let placed = document.webView.flatMap({ frames.frames[$0.id] }) {
            webRect = placed
        } else if isShowingInternalPage {
            // Never render internal pages (Settings / Layout Editor / Add-on pages) at 0x0
            // even if a custom or empty layout removed the WebView node.
            webRect = bounds
        } else {
            webRect = .zero
        }
        let webOrigin = webRect.origin
        let webSize = webRect.size
        let webRadius = document.props(of: LayoutDocument.webViewType)["cornerRadius"]?.number.map { CGFloat($0) }
            ?? webCornerRadius
        let liveEnvironment = layoutEnvironment(isPreview: false)
        let settingsContext = BrowserSettingsContext(
            keybindStore: keybindStore,
            profileStore: profileStore,
            defaultBrowser: defaultBrowser,
            layoutDraftStore: layoutDraftStore,
            windowSize: size,
            contentBounds: bounds,
            previewTab: browser.tabs.first { BrowserInternalPage.page(for: $0.url) == nil },
            previewSnapshot: browser.lastWebSnapshot,
            runtimeState: runtimeState,
            previewEnvironment: layoutEnvironment(isPreview: true),
            windowBackground: AnyView(
                BrowserChromeBackground(
                    bezelStyle: browser.bezelStyle,
                    cornerRadius: shellCornerRadius,
                    effect: .material,
                    accentColor: browser.accentNSColor
                )
            )
        )
        return ZStack(alignment: .topLeading) {
            BrowserChromeBackground(
                bezelStyle: browser.bezelStyle,
                cornerRadius: shellCornerRadius,
                effect: .liquidGlass(style: .clear),
                accentColor: browser.accentNSColor
            )
            .frame(width: size.width, height: size.height, alignment: .top)
            .allowsHitTesting(false)

            Group {
                if let activeTab = browser.activeTab {
                    BrowserContentView(
                        tab: activeTab,
                        browser: browser,
                        layoutStore: layoutStore,
                        layoutEnvironment: liveEnvironment,
                        settingsContext: settingsContext,
                        shouldMountWebView: browser.shouldMountWebView(for: activeTab),
                        webCornerRadius: webRadius,
                        occlusionRects: isElementFullscreenActive ? [] : webViewOcclusionRects(
                            rootRects: webViewOcclusionRootRects,
                            webOrigin: webOrigin,
                            webSize: webSize
                        ),
                        onWebViewMounted: {
                            browser.webViewDidMount(for: activeTab.id)
                        }
                    )
                    .id(activeTab.id)
                } else {
                    Color.white
                }
            }
            .frame(width: webSize.width, height: webSize.height, alignment: .topLeading)
            .offset(x: webOrigin.x, y: webOrigin.y)
            // Live panels may overlap the WebView. The editor owns input throughout its page.
            .zIndex(isLayoutEditorActive ? 2 : 0)

            if !isElementFullscreenActive {
                let webViewOverlays = overlayComponents.filter { $0.overlayScope == "webview" }
                if !isShowingInternalPage && !webViewOverlays.isEmpty && webSize.width > 0 && webSize.height > 0 {
                    webViewOverlayLayer(webViewOverlays, size: webSize)
                        .frame(width: webSize.width, height: webSize.height)
                        .clipShape(RoundedRectangle(cornerRadius: webRadius, style: .continuous))
                        .offset(x: webOrigin.x, y: webOrigin.y)
                        .zIndex(0.5)
                }

                // The window frame: it moves the window, and shows when the page is loading.
                WindowDragHandle()
                    .frame(width: size.width, height: topInset)
                    .contentShape(Rectangle())

                if browser.activeTab?.isLoading == true {
                    LoadingBezelPill()
                        .frame(width: size.width, height: topChromeHeight)
                        .allowsHitTesting(false)
                        .transition(.opacity)
                }

                LayoutWindowView(
                    document: document,
                    frames: frames,
                    size: size,
                    environment: liveEnvironment,
                    hidden: hidden,
                    occludesWebView: true
                )
                .zIndex(1)

                if !isShowingInternalPage && webSize.width > 0 && webSize.height > 0
                    && (browser.autofillOverlay != nil || browser.videoOverlay != nil) {
                    PageContentOverlayLayer(
                        document: layoutStore.renderedPageContent,
                        autofill: browser.autofillOverlay,
                        video: browser.videoOverlay,
                        tabID: browser.activeTab?.id,
                        webRect: webRect,
                        zoom: browser.activeTab?.pageZoom ?? 1,
                        size: size,
                        environment: liveEnvironment,
                        natural: { natural($0) },
                        onHover: { browser.pageContentOverlayHovered($0, $1) }
                    )
                    .zIndex(2)
                }

                let windowOverlays = overlayComponents.filter { $0.overlayScope != "webview" }
                if !windowOverlays.isEmpty {
                    let topEdgeInset = max(14, webRect.minY + 10)
                    overlayLayer(windowOverlays, size: size, topEdgeInset: topEdgeInset)
                        .zIndex(3)
                }

                PanelPointerRegion { point in
                    trackPointer(point, frames: frames, bounds: bounds, size: size)
                }
                .frame(width: size.width, height: size.height)
                .zIndex(1)
            }

            if isOnboardingPresented {
                ZStack(alignment: .top) {
                    BrowserOnboardingView(
                        profile: profileStore.activeProfile,
                        isSwitchingExisting: false,
                        onApply: { style in
                            try layoutStore.applyStylePreset(style, allowOverwriteAfterBackup: true)
                            profileStore.setSkipEmptyOnboarding(false, for: profileStore.activeProfileID)
                            layoutDraftStore.clear(for: profileStore.activeProfileID)
                        },
                        onStartBlank: {
                            profileStore.setSkipEmptyOnboarding(true, for: profileStore.activeProfileID)
                        },
                        onDismiss: nil
                    )

                    WindowDragHandle()
                        .frame(width: size.width, height: nativeTitlebarChromeHeight)
                        .contentShape(Rectangle())
                }
                .frame(width: size.width, height: size.height)
                .clipShape(RoundedRectangle(cornerRadius: shellCornerRadius, style: .continuous))
                .webViewOcclusionRegion()
                .zIndex(25)
                .transition(.opacity)
            }
        }
        .frame(width: size.width, height: size.height)
        .coordinateSpace(name: BrowserWindowCoordinateSpace.root)
        .onPreferenceChange(WebViewOcclusionPreferenceKey.self) { rects in
            webViewOcclusionRootRects = rects
        }
        .ignoresSafeArea()
        .animation(.easeInOut(duration: 0.16), value: runtime.toggled)
        .animation(.easeInOut(duration: 0.16), value: browser.bezelStyle)
        .animation(.easeInOut(duration: 0.16), value: browser.accentColorHex)
        .animation(.spring(response: 0.24, dampingFraction: 0.86), value: browser.toasts)
        .animation(.easeInOut(duration: 0.18), value: isOnboardingPresented)
        .onChange(of: openComponents) { before, after in componentsChanged(from: before, to: after) }
    }

    /// Open overlay components scoped strictly to the WebView area (e.g. PageFailure)
    /// so they never cover browser chrome, sidebar, or native Settings.
    private func webViewOverlayLayer(_ overlays: [ComponentDefinition], size: CGSize) -> some View {
        let top = overlays.contains { $0.overlayAlign == "top" }
        return ZStack(alignment: top ? .top : .center) {
            Color(nsColor: .windowBackgroundColor).opacity(0.94)
                .allowsHitTesting(false)
                .webViewOcclusionRegion()
            VStack(spacing: 12) {
                ForEach(overlays) { definition in
                    sizedComponent(definition)
                        .allowsHitTesting(!definition.clickThrough)
                        .modifier(OcclusionModifier(enabled: !definition.clickThrough))
                        .shadow(color: .black.opacity(0.18), radius: 14, y: 7)
                        .transition(ComponentMotion.transition(definition, edge: definition.slideFrom ?? .top))
                }
            }
            .padding(.top, top ? max(48, size.height * 0.2) : 0)
        }
        .frame(width: size.width, height: size.height, alignment: top ? .top : .center)
        .transition(.opacity)
    }

    /// Open overlay components over the window, each positioned according to its `align` setting.
    private func overlayLayer(_ overlays: [ComponentDefinition], size: CGSize, topEdgeInset: CGFloat) -> some View {
        let scrimOverlays = overlays.filter { !$0.clickThrough && $0.scrim != "none" }
        let scrim = scrimOverlays.last?.scrim ?? "none"
        let buckets: [(key: String, alignment: Alignment, edges: EdgeInsets)] = [
            ("center", .center, EdgeInsets()),
            ("top", .top, EdgeInsets(top: max(72, size.height * 0.3), leading: 16, bottom: 16, trailing: 16)),
            ("top-left", .topLeading, EdgeInsets(top: topEdgeInset, leading: 14, bottom: 14, trailing: 14)),
            ("top-right", .topTrailing, EdgeInsets(top: topEdgeInset, leading: 14, bottom: 14, trailing: 14)),
            ("bottom", .bottom, EdgeInsets(top: 14, leading: 14, bottom: 14, trailing: 14)),
            ("bottom-left", .bottomLeading, EdgeInsets(top: 14, leading: 14, bottom: 14, trailing: 14)),
            ("bottom-right", .bottomTrailing, EdgeInsets(top: 14, leading: 14, bottom: 14, trailing: 14)),
        ]
        return ZStack {
            if scrim != "none" {
                (scrim == "accent" ? Color(nsColor: browser.accentNSColor).opacity(0.24) : Color.black.opacity(0.18))
                    .contentShape(Rectangle())
                    .webViewOcclusionRegion()
                    .onTapGesture { scrimOverlays.forEach { runtime.close($0.type) } }
            }
            ForEach(buckets, id: \.key) { bucket in
                let items = overlays.filter { overlayBucketKey($0.overlayAlign) == bucket.key }
                if !items.isEmpty {
                    VStack(alignment: horizontalAlignment(for: bucket.key), spacing: 10) {
                        ForEach(items) { definition in
                            sizedComponent(definition)
                                .allowsHitTesting(!definition.clickThrough)
                                .modifier(OcclusionModifier(enabled: !definition.clickThrough))
                                .shadow(color: .black.opacity(0.22), radius: 14, y: 7)
                                .transition(ComponentMotion.transition(definition, edge: definition.slideFrom ?? .top))
                        }
                    }
                    .padding(bucket.edges)
                    .frame(width: size.width, height: size.height, alignment: bucket.alignment)
                }
            }
        }
        .frame(width: size.width, height: size.height)
        .transition(.opacity)
    }

    private func overlayBucketKey(_ rawAlign: String) -> String {
        switch rawAlign {
        case "top", "top-left", "top-right", "bottom", "bottom-left", "bottom-right":
            return rawAlign
        default:
            return "center"
        }
    }

    private func horizontalAlignment(for bucketKey: String) -> HorizontalAlignment {
        if bucketKey.hasSuffix("left") { return .leading }
        if bucketKey.hasSuffix("right") { return .trailing }
        return .center
    }

    private func installCommandKeyMonitorIfNeeded() {
        guard commandKeyMonitor == nil else {
            return
        }

        // Keys come from active component files (`keys` and `shortcut()` activators),
        // falling back to Aria's customizable built-in keybinds.
        commandKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard windowReference.window?.isKeyWindow == true,
                  !isOnboardingPresented,
                  !keybindStore.isRecording(in: windowReference.window) else {
                return event
            }

            let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
            if isLayoutEditorActive {
                // Route layout editing and native text shortcuts before browser keybinds.
                if modifiers == [.command], let key = event.charactersIgnoringModifiers?.lowercased(), ["c", "v", "z", "s"].contains(key) {
                    return event
                }
                if modifiers.isEmpty && event.keyCode == 53 && runtime.toggled.isEmpty {
                    return event
                }
            }

            // Esc closes components opened by a button, shortcut or command, and stops address editing.
            if modifiers.isEmpty && event.keyCode == 53 && (!runtime.toggled.isEmpty || browser.address.isEditing) {
                if browser.address.isEditing { finishAddress(focusPage: true) }
                runtime.closeAll()
                return nil
            }

            guard !modifiers.isDisjoint(with: [.command, .control, .option]) else { return event }
            let matches = keybindStore.componentBindings(in: layoutStore.activeDefinitions).filter { $0.shortcut.matches(event) }
            if let binding = matches.first {
                // A panel's keybind that components inside it also bind opens the panel, then runs their
                // bindings: ⌘+ opens the zoom panel and zooms.
                // With nothing inside it binding them, the browser's own keybind for the keys runs: ⌘F opens the
                // find panel and focuses its field. With neither, the keybind toggles the panel itself (e.g. ⇧⌘S).
                if let panel = matches.first(where: { LayoutDocument.panelID($0.component) != nil }) {
                    let inside = matches.filter { isPlaced($0.component, inside: panel.component) }
                    let builtIn = inside.isEmpty ? keybindStore.matching(event) : nil
                    if inside.isEmpty && builtIn == nil {
                        perform(panel.action, in: panel.component, host: panel.component, origin: .userKey, event: nil)
                    } else {
                        perform(PieceAction(kind: .open, target: panel.component), in: panel.component, host: panel.component,
                                origin: .userKey, event: nil)
                        for row in inside {
                            perform(row.action, in: row.component, host: panel.component, origin: .userKey, event: nil)
                        }
                        if let builtIn {
                            runCommand(builtIn.command, builtIn.arg, from: "", host: "", origin: .userKey)
                        }
                    }
                } else {
                    perform(binding.action, in: binding.component, host: binding.component, origin: .userKey, event: nil)
                }
                return nil
            }

            if let binding = keybindStore.matching(event), canRunCommand(binding.command, arg: binding.arg) {
                runCommand(binding.command, binding.arg, from: "", host: "", origin: .userKey)
                return nil
            }
            return event
        }
    }

    private func removeCommandKeyMonitor() {
        guard let commandKeyMonitor else {
            return
        }

        NSEvent.removeMonitor(commandKeyMonitor)
        self.commandKeyMonitor = nil
    }

    private func openInternalPage(_ page: BrowserInternalPage) {
        if case .settings = page {
            browser.captureLastWebSnapshotIfPossible()
        }
        runtime.closeAll()
        browser.openInternalPage(page)
    }

    // MARK: Components

    private func natural(_ node: LayoutNode) -> CGSize {
        layoutStore.natural(node)
    }

    private func isPageTabOpen(_ definition: ComponentDefinition) -> Bool {
        guard definition.opensAs == .page else { return false }
        return browser.tabs.contains { tab in
            if case .component(let route) = BrowserInternalPage.page(for: tab.url) {
                return route == definition.pageRoute
            }
            return false
        }
    }

    private func isPageTabActive(_ definition: ComponentDefinition) -> Bool {
        guard definition.opensAs == .page,
              case .component(let route) = BrowserInternalPage.page(for: browser.activeTab?.url) else {
            return false
        }
        return route == definition.pageRoute
    }

    /// The panel placed in the window that holds a component (e.g. the sidebar holding Tabs),
    /// so opening it with a key also opens the panel around it.
    private func enclosingHost(for name: String) -> String? {
        for root in layoutStore.document.root where root.role == .view && root.name != name {
            if root.flattened.dropFirst().contains(where: { $0.role == .view && $0.name == name }) {
                return root.name
            }
        }
        return nil
    }

    /// Whether a component is open: always, by its button or shortcut, by a when() rule,
    /// while the pointer is over its hover area or over it, while something it opened is,
    /// or (for page components) while any tab displays its `browser://<route>` page.
    /// With `panelsAround` false, it ignores whether the panels around it are open, for drawing:
    /// a closed panel hides what's inside it, which then slides away with it.
    private func isOpen(_ name: String, panelsAround: Bool = true) -> Bool {
        guard let definition = layoutStore.definition(for: name) else { return false }
        switch definition.opensAs {
        case .nowhere:
            return false
        case .page:
            return runtime.trees[name] != nil && isPageTabOpen(definition)
        case .placed, .overlay:
            let placed = definition.opensAs == .placed
            // Panels and the traffic lights have nothing to render first.
            guard runtime.trees[name] != nil || (placed && definition.isBuiltIn),
                  !placed || layoutStore.isActive(definition) else { return false }
            let opened = definition.alwaysOpen || runtime.toggled.contains(name) || runtime.conditions[name] == true
                || hovered.contains(name) || runtime.parents.values.contains(name)
                || runtime.holds.values.contains(name)
            return opened && (!placed || !panelsAround || isShowingWherePlaced(name))
        }
    }

    /// Whether `component` is placed somewhere inside the panel named `panel`.
    private func isPlaced(_ component: String, inside panel: String) -> Bool {
        guard let id = LayoutDocument.panelID(panel), let node = layoutStore.document.node(id) else { return false }
        return node.flattened.dropFirst().contains { $0.role == .view && $0.name == component }
    }

    /// Starts, or starts over, the count after which a panel with `closeAfter` closes itself.
    /// While the pointer is over the panel, it waits another round.
    private func restartAutoClose(_ name: String) {
        pendingAutoClose.removeValue(forKey: name)?.cancel()
        guard let id = LayoutDocument.panelID(name), let settings = layoutStore.document.node(id)?.settings,
              !settings.alwaysShowing, let delay = settings.closeAfter else { return }
        let work = DispatchWorkItem {
            pendingAutoClose[name] = nil
            if pointerOverPanels.contains(name) { restartAutoClose(name) } else { forceClose(name) }
        }
        pendingAutoClose[name] = work
        DispatchQueue.main.asyncAfter(deadline: .now() + min(3600, max(0.1, delay)), execute: work)
    }

    /// Whether a placed component or panel sits somewhere with every panel around it open. What's
    /// inside a closed panel is closed too, so its onOpen runs when the panel opens.
    private func isShowingWherePlaced(_ name: String) -> Bool {
        let document = layoutStore.document
        return document.allNodes.contains { node in
            node.role == .view && node.name == name && document.ancestors(of: node.id).allSatisfy { isOpen($0.name) }
        }
    }

    /// The panels that open on demand around an always-open component. Opening or closing the component
    /// opens or closes them instead, so a panel's contents can open it, like the downloads list.
    private func panelsOpening(_ name: String) -> [LayoutNode] {
        guard LayoutDocument.panelID(name) == nil, let definition = layoutStore.definition(for: name),
              definition.opensAs == .placed, definition.alwaysOpen else { return [] }
        let document = layoutStore.document
        var panels: [LayoutNode] = []
        for node in document.allNodes where node.role == .view && (node.name == name || node.type == name) {
            if let panel = document.ancestors(of: node.id).last(where: { !$0.settings.alwaysShowing }),
               !panels.contains(where: { $0.id == panel.id }) {
                panels.append(panel)
            }
        }
        return panels
    }

    /// Every component that is open right now.
    private var openComponents: Set<String> {
        Set(layoutStore.activeDefinitions.map(\.type).filter { isOpen($0) })
    }

    /// Runs components' onOpen and onClose, and puts closed components back to their starting state.
    private func componentsChanged(from before: Set<String>, to after: Set<String>) {
        for name in after.subtracting(before) {
            restartAutoClose(name)
            let definition = layoutStore.definition(for: name)
            if definition?.uses.contains("history") == true {
                browser.refreshHistoryEntries()
            }
            if definition?.uses.contains("db") == true {
                browser.refreshDatabaseState()
            }
            if definition?.uses.contains("passwords") == true {
                browser.refreshLoginCredentials()
            }
            if let hook = definition?.onOpen {
                perform(hook, in: name, host: name, origin: .lifecycle, event: nil)
            }
        }
        for name in before.subtracting(after) {
            pendingAutoClose.removeValue(forKey: name)?.cancel()
            runtime.resetLocal(name)
            if let hook = layoutStore.definition(for: name)?.onClose {
                perform(hook, in: name, host: name, origin: .lifecycle, event: nil)
            }
            // What was opened inside a panel closes with it.
            for node in layoutStore.document.allNodes where node.name == name {
                for child in node.flattened.dropFirst() where runtime.toggled.contains(child.name) {
                    runtime.close(child.name)
                }
            }
        }
    }

    /// Placed components and panels that are closed, or no longer appear where they were placed,
    /// in the window or inside a panel.
    private func closedViews(in document: LayoutDocument) -> Set<String> {
        Set(document.allNodes.filter { node in
            if node.triggerOwnerID != nil { return !document.triggerIsEnabled(node) }
            if node.isPanel { return !isOpen(node.name, panelsAround: false) }
            guard node.role == .view, node.type != LayoutDocument.webViewType else { return false }
            return layoutStore.definition(for: node.name)?.opensAs != .placed || !isOpen(node.name, panelsAround: false)
        }.map(\.id))
    }

    /// Open overlay components, shown over the middle of the window.
    private var overlayComponents: [ComponentDefinition] {
        layoutStore.userComponents.filter { $0.opensAs == .overlay && isOpen($0.type) }
    }

    private func sizedComponent(_ definition: ComponentDefinition) -> some View {
        ComponentView(node: LayoutNode(id: "overlay-\(definition.type)", type: definition.type), host: definition.type,
                      axis: .vertical, fills: definition.height != nil, environment: layoutEnvironment(isPreview: false))
            .frame(width: definition.width, height: definition.height)
            .fixedSize(horizontal: definition.width == nil, vertical: definition.height == nil)
    }

    /// Finds the active component that handles `command`, prioritizing placed views frontmost-first.
    private func activeHandler(for command: String, excluding component: String) -> ComponentDefinition? {
        let active = layoutStore.activeComponents.filter { $0.type != component && $0.handles[command] != nil }
        guard !active.isEmpty else { return nil }
        let byType = Dictionary(uniqueKeysWithValues: active.map { ($0.type, $0) })
        for node in layoutStore.document.root.reversed() {
            for sub in node.flattened.reversed() where sub.role == .view {
                if let match = byType[sub.name] ?? byType[sub.type] { return match }
            }
        }
        return active.first
    }

    /// Whether a built-in keybind command can run right now, so add-on-only shortcuts pass through
    /// to web pages when no active component handles them.
    private func canRunCommand(_ command: String, arg: AnyJSON?) -> Bool {
        if AriaSDK.Policy.addonOnlyCommands.contains(command) {
            return layoutStore.canAnswer(command)
        }
        if command == "findNext" || command == "findPrevious" {
            return !browser.findQuery.isEmpty
        }
        return true
    }

    /// Whether a button's action corresponds to a currently-open component.
    private func isActionActive(_ action: PieceAction) -> Bool {
        if action.kind == .toggle && !action.target.isEmpty {
            if let definition = layoutStore.definition(for: action.target), definition.opensAs == .page {
                return isPageTabActive(definition)
            }
            return isOpen(action.target)
        }
        if action.kind == .command {
            if let handler = activeHandler(for: action.target, excluding: "") {
                if handler.opensAs == .page {
                    return isPageTabActive(handler)
                }
                return isOpen(handler.type)
            }
            if action.target == "downloads" {
                return layoutStore.nodes(showing: "downloads").contains { isOpen($0.name) }
                    || (!layoutStore.lists(of: .downloads).isEmpty && isOpen(ListSource.downloads.name))
            }
        }
        return false
    }

    /// Runs an action from `component`. `host` is the enclosing window-level component (kept open while
    /// a child opened from its slot stays open). `origin` gates sensitive host actions.
    private func perform(_ action: PieceAction, in component: String, host: String, origin: ActionOrigin,
                         event: AnyJSON?, handled: Set<String> = []) {
        let target = action.target.isEmpty ? component : action.target
        // A component that's always open inside a panel opens and closes with that panel: the one the
        // action came from, else an open one, else the first.
        let panels = action.kind == .open || action.kind == .toggle || action.kind == .close ? panelsOpening(target) : []
        let panel = panels.first { $0.name == host } ?? panels.first { isOpen($0.name) } ?? panels.first
        let name = panel?.name ?? target
        let ownerHost = host.isEmpty ? component : host
        // A component opened from inside another keeps its enclosing host open until it closes.
        // When opened via keybind/menu (no enclosing host passed), resolve the placed root that slots it.
        let explicitParent = ownerHost.isEmpty || name == ownerHost ? nil : ownerHost
        let parent = LayoutDocument.panelID(name) == nil ? explicitParent ?? enclosingHost(for: name) : enclosingHost(for: name)
        switch action.kind {
        case .open, .toggle:
            guard let definition = layoutStore.definition(for: name) else {
                runtime.report(component, "There’s no component called \(name).")
                return
            }
            switch definition.opensAs {
            case .nowhere:
                return
            case .page:
                let page = BrowserInternalPage.component(route: definition.pageRoute)
                if action.kind == .toggle && isPageTabActive(definition) {
                    browser.closeInternalPage(page)
                } else {
                    openInternalPage(page)
                }
            case .placed:
                guard layoutStore.isActive(definition) else { return }
                let wasOpen = isOpen(name)
                if action.kind == .open { runtime.open(name, in: parent) }
                else { runtime.toggle(name, in: parent) }
                // Opening a panel that's already open starts its closeAfter count over.
                if wasOpen && isOpen(name) { restartAutoClose(name) }
            case .overlay:
                if action.kind == .open { runtime.open(name, in: parent) }
                else { runtime.toggle(name, in: parent) }
            }
        case .close:
            if let definition = layoutStore.definition(for: name), definition.opensAs == .page {
                browser.closeInternalPage(.component(route: definition.pageRoute))
            } else {
                if panels.isEmpty || panels.contains(where: { $0.name == host }) { runtime.close(name) }
                else { for panel in panels { runtime.close(panel.name) } }
            }
        case .command:
            runCommand(action.target, action.arg ?? event, from: component, host: ownerHost, origin: origin, handled: handled)
        case .openTab:
            _ = browser.openNewTab(from: action.target.isEmpty ? event?.string ?? "" : action.target)
        case .navigate:
            _ = browser.navigateAddress(action.target.isEmpty ? event?.string ?? "" : action.target)
        case .set:
            guard !component.isEmpty else { return }
            runtime.setLocal(component, action.target, action.arg ?? event)
        case .fn:
            Task {
                for next in await runtime.call(component, action, event: event) where next.kind != .fn {
                    perform(next, in: component, host: host, origin: origin, event: nil, handled: handled)
                }
            }
        }
    }

    /// Runs a command. Security policy runs first; then an active component that `handles` it runs
    /// (unless host-protected or the component itself is calling through to Aria's SDK).
    private func runCommand(_ command: String, _ arg: AnyJSON? = nil, from component: String = "",
                            host: String = "", origin: ActionOrigin = .userAction, handled: Set<String> = []) {
        guard AriaSDK.Policy.isAllowed(command, origin: origin) else {
            return
        }
        if AriaSDK.Policy.allowsAddonOverride(command, from: component),
           !handled.contains(command),
           layoutStore.definition(for: component)?.handles[command] == nil,
           let handler = activeHandler(for: command, excluding: component),
           let action = handler.handles[command] {
            perform(action, in: handler.type, host: host, origin: origin, event: arg, handled: handled.union([command]))
            return
        }
        switch command {
        case "autofillChoose" where component.isEmpty:
            if let index = arg?.number.map({ Int($0) }) { browser.chooseAutofill(index) }
        case "videoControl" where component.isEmpty:
            if let action = arg?.string { browser.videoControl(action) }
        case "settings":
            let sectionName = arg?.string?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let section = BrowserSettingsSection.resolve(sectionName)
            openInternalPage(.settings(section: section))
        case "customize":
            openInternalPage(.settings(section: .layout))
        case "openKeybinds":
            openInternalPage(.settings(section: .keybinds))
        case "openProfiles":
            openInternalPage(.settings(section: .profiles))
        case "resetLayout":
            try? layoutStore.resetToDefaultLayout()
            layoutDraftStore.clear(for: profileStore.activeProfileID)
        case "editAddress" where !layoutStore.nodes(showing: "address").isEmpty:
            beginAddress(.navigate, text: arg?.string ?? browser.activeTab?.addressText ?? "")
        case "newTab" where (arg?.string ?? "").trimmingCharacters(in: .whitespaces).isEmpty
            && !layoutStore.nodes(showing: "address").isEmpty:
            // A field that's always showing edits in place on a blank tab; one in a panel opens it, and
            // what's typed opens in a new tab. The layout editor covers the window's panels, so from it
            // the new tab opens first and its address is edited there.
            if isLayoutEditorActive || layoutStore.nodes(showing: "address").contains(where: { panelsOpening($0.name).isEmpty }) {
                browser.newTab()
                beginAddress(.navigate, text: "")
            } else {
                beginAddress(.newTab, text: "")
            }
        case "typeAddress":
            browser.typeAddress(arg?.string ?? "")
            // A field's linked component, like its suggestions, opens once something is typed.
            // Never close a panel that also holds the field itself (like an Arc-style centered prompt).
            let typed = !browser.address.text.trimmingCharacters(in: .whitespaces).isEmpty
            for field in layoutStore.nodes(showing: "address") {
                guard let linked = field.props?["linked"]?.string, !linked.isEmpty else { continue }
                if !typed {
                    let ancestors = Set(layoutStore.document.ancestors(of: field.id).map(\.id))
                    let linkedPanels = panelsOpening(linked)
                    if linkedPanels.contains(where: { ancestors.contains($0.id) }) { continue }
                }
                perform(PieceAction(kind: typed ? .open : .close, target: linked), in: field.name, host: field.name,
                        origin: .userAction, event: nil)
            }
        case "submitAddress":
            browser.submitAddress(arg?.string)
            finishAddress(focusPage: true)
        case "endAddress":
            finishAddress(focusPage: true)
        case "blurAddress":
            blurAddress()
        case "find" where arg == nil && !layoutStore.nodes(showing: "find").isEmpty:
            for field in layoutStore.nodes(showing: "find") where !panelsOpening(field.name).isEmpty {
                perform(PieceAction(kind: .open, target: field.name), in: field.name, host: field.name, origin: origin, event: nil)
            }
            browser.focusFind()
        case "downloads" where !layoutStore.nodes(showing: "downloads").isEmpty || !layoutStore.lists(of: .downloads).isEmpty:
            let names = layoutStore.nodes(showing: "downloads").map(\.name)
                + (layoutStore.lists(of: .downloads).isEmpty ? [] : [ListSource.downloads.name])
            for name in names {
                perform(PieceAction(kind: .toggle, target: name), in: name, host: name, origin: origin, event: nil)
            }
        default:
            let callerUses = layoutStore.definition(for: component)?.uses ?? []
            if !browser.runAddonCommand(
                command,
                arg,
                from: component,
                callerUses: callerUses,
                defaultBrowser: defaultBrowser
            ) {
                runtime.report(component.isEmpty ? "engine" : component, "Unknown command \"\(command)\".")
            }
        }
    }

    // MARK: Address

    /// Starts typing an address, opening the panels around the address fields.
    private func beginAddress(_ mode: AddressEditing.Mode, text: String) {
        browser.beginAddress(mode, text: text)
        browser.refreshHistoryEntries()
        for field in layoutStore.nodes(showing: "address") where !panelsOpening(field.name).isEmpty {
            perform(PieceAction(kind: .open, target: field.name), in: field.name, host: field.name, origin: .userAction, event: nil)
        }
    }

    /// Stops typing an address: closes what the address fields opened, and the panels around them.
    private func finishAddress(focusPage: Bool) {
        browser.endAddress()
        for field in layoutStore.nodes(showing: "address") {
            if let linked = field.props?["linked"]?.string, !linked.isEmpty {
                perform(PieceAction(kind: .close, target: linked), in: field.name, host: field.name, origin: .userAction, event: nil)
            }
            if !panelsOpening(field.name).isEmpty {
                perform(PieceAction(kind: .close, target: field.name), in: field.name, host: field.name, origin: .userAction, event: nil)
            }
        }
        if focusPage { browser.focusActivePage() }
    }

    /// An address field lost the keyboard. Editing stops once a click in progress, like one on a
    /// suggestion, has finished, unless editing started again meanwhile.
    private func blurAddress() {
        let focus = browser.address.focus
        let finish = {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                guard browser.address.isEditing, browser.address.focus == focus else { return }
                finishAddress(focusPage: false)
            }
        }
        guard NSEvent.pressedMouseButtons & 1 != 0 else { finish(); return }
        final class Box { var monitor: Any? }
        let box = Box()
        box.monitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseUp) { event in
            if let monitor = box.monitor { NSEvent.removeMonitor(monitor) }
            box.monitor = nil
            finish()
            return event
        }
    }

    private func syncBrowserHooks() {
        // Permission requests become cards when something shows notices: a notification list, or a component.
        browser.hasNoticesAddon = !layoutStore.lists(of: .notices).isEmpty
            || layoutStore.activeComponents.contains { $0.uses.contains("notices") }
        browser.onNoticeAction = { action, sourceComponent in
            perform(action, in: sourceComponent, host: sourceComponent, origin: .userAction, event: nil)
        }
        browser.onPageEvent = { componentName, eventName, payload in
            guard let definition = layoutStore.definition(for: componentName),
                  layoutStore.isActive(definition),
                  let action = definition.onPageEvent[eventName] ?? definition.onPageEvent["*"] else {
                return
            }
            perform(action, in: componentName, host: componentName, origin: .pageEvent, event: payload)
        }
        if browser.databasePath.isEmpty,
           layoutStore.activeComponents.contains(where: { $0.uses.contains("db") }) {
            browser.refreshDatabaseState()
        }
    }

    private func layoutEnvironment(isPreview: Bool) -> LayoutEnvironment {
        let rows = listRows
        let input = renderInput(rows: rows)
        return LayoutEnvironment(
            definition: { layoutStore.definition(for: $0) },
            props: input.props,
            trees: runtime.trees,
            errors: runtime.errors,
            isPreview: isPreview,
            builtIn: { type in AnyView(builtInView(type)) },
            background: { style, radius, corners in
                AnyView(containerBackground(style, radius: radius, corners: corners, isPreview: isPreview))
            },
            perform: { action, component, host, origin, event in
                perform(action, in: component, host: host, origin: origin, event: event)
            },
            isActive: { action in isActionActive(action) },
            hold: { button, host in runtime.hold(button, host: host) },
            isOpen: { isOpen($0) },
            local: Dictionary(uniqueKeysWithValues: input.sources.keys.map { ($0, runtime.localState($0)) }),
            setLocal: { name, key, value in runtime.setLocal(name, key, value) },
            favicon: { browser.addonFavicon($0) },
            accent: Color(nsColor: browser.accentNSColor),
            listItems: rows
        )
    }

    /// What only Aria can draw.
    @ViewBuilder
    private func builtInView(_ type: String) -> some View {
        if type == LayoutDocument.trafficLightsType {
            TrafficLightControls(window: windowReference.window)
        }
    }

    @ViewBuilder
    private func containerBackground(_ style: String, radius: CGFloat, corners: String, isPreview: Bool) -> some View {
        if style == "solid" {
            ComponentShape(radius: radius, corners: corners).fill(Color(nsColor: browser.accentNSColor))
        } else {
            // The editor's scaled preview avoids AppKit-backed glass.
            BrowserChromeBackground(
                bezelStyle: browser.bezelStyle,
                cornerRadius: radius,
                maskedCorners: Self.cornerMask(corners),
                effect: isPreview ? .material : .liquidGlass(style: .regular,
                                                             tintColor: NSColor.black.withAlphaComponent(0.06)),
                accentColor: browser.accentNSColor
            )
        }
    }

    private static func cornerMask(_ corners: String) -> CACornerMask {
        switch corners {
        case "left": [.layerMinXMinYCorner, .layerMinXMaxYCorner]
        case "right": [.layerMaxXMinYCorner, .layerMaxXMaxYCorner]
        case "top": [.layerMinXMaxYCorner, .layerMaxXMaxYCorner]
        case "bottom": [.layerMinXMinYCorner, .layerMaxXMinYCorner]
        default: [.layerMinXMinYCorner, .layerMaxXMinYCorner, .layerMinXMaxYCorner, .layerMaxXMaxYCorner]
        }
    }

    /// Opens components whose hover area or open view the pointer is over. They close a
    /// moment after it leaves, so crossing a gap doesn't close them. Hover areas on the edge
    /// of the content reach the window's edge, so flinging the pointer there opens them.
    private func trackPointer(_ point: CGPoint?, frames: WindowFrames, bounds: CGRect, size: CGSize) {
        var inside = Set<String>()
        var over = Set<String>()
        if let point {
            for node in layoutStore.document.allNodes {
                guard var rect = frames.frames[node.id] else { continue }
                switch node.role {
                case .hover:
                    guard layoutStore.document.triggerIsEnabled(node) else { continue }
                    if rect.minX <= bounds.minX + 0.5 { rect = CGRect(x: 0, y: rect.minY, width: rect.maxX, height: rect.height) }
                    if rect.maxX >= bounds.maxX - 0.5 { rect.size.width = size.width - rect.minX }
                    if rect.minY <= bounds.minY + 0.5 { rect = CGRect(x: rect.minX, y: 0, width: rect.width, height: rect.maxY) }
                    if rect.maxY >= bounds.maxY - 0.5 { rect.size.height = size.height - rect.minY }
                    if rect.contains(point) { inside.insert(node.type) }
                // A closed component still has a frame, but the pointer can't be inside it.
                case .view:
                    let name = node.name
                    if node.isPanel, node.settings.closeAfter != nil, rect.contains(point) { over.insert(name) }
                    if rect.contains(point), layoutStore.definition(for: name)?.activator(.hover) != nil, isOpen(name) {
                        inside.insert(name)
                    }
                default:
                    break
                }
            }
        }
        if over != pointerOverPanels { pointerOverPanels = over }
        for name in inside {
            pendingHoverClose.removeValue(forKey: name)?.cancel()
            if !hovered.contains(name) { hovered.insert(name) }
        }
        for name in hovered.subtracting(inside) where pendingHoverClose[name] == nil {
            let delay = layoutStore.definition(for: name)?.activator(.hover)?.closeDelay ?? 0.1
            let work = DispatchWorkItem {
                pendingHoverClose[name] = nil
                hovered.remove(name)
            }
            pendingHoverClose[name] = work
            DispatchQueue.main.asyncAfter(deadline: .now() + min(3600, max(0, delay)), execute: work)
        }
    }

    private func forceClose(_ name: String) {
        runtime.close(name)
        pendingAutoClose.removeValue(forKey: name)?.cancel()
        pendingHoverClose.removeValue(forKey: name)?.cancel()
        hovered.remove(name)
    }

    private func clearHover() {
        pendingHoverClose.values.forEach { $0.cancel() }
        pendingHoverClose = [:]
        hovered = []
    }

    private func webViewOcclusionRects(rootRects: [CGRect], webOrigin: CGPoint, webSize: CGSize) -> [CGRect] {
        let webRect = CGRect(origin: webOrigin, size: webSize)

        return rootRects.compactMap { rootRect in
            let intersection = rootRect.intersection(webRect)
            guard !intersection.isNull,
                  intersection.width > 0,
                  intersection.height > 0 else {
                return nil
            }

            return CGRect(
                x: intersection.minX - webOrigin.x,
                y: intersection.minY - webOrigin.y,
                width: intersection.width,
                height: intersection.height
            )
        }
    }
}
