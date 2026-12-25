import WebKit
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

/// A page and its drag handle both receive AppKit mouse events. Keep the
/// original window coordinates while the live view moves under the pointer.
private struct PaneDragHandle: NSViewRepresentable {
    let focus: () -> Void
    let change: (CGSize) -> Void
    let finish: (CGSize) -> Void

    func makeNSView(context: Context) -> Handle { Handle() }
    func updateNSView(_ view: Handle, context: Context) { view.actions = self }

    final class Handle: NSView {
        var actions: PaneDragHandle?
        private var start: CGPoint?

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }
        override func mouseDown(with event: NSEvent) {
            start = event.locationInWindow
            actions?.focus()
        }
        private func translation(_ event: NSEvent, _ start: CGPoint) -> CGSize {
            CGSize(width: event.locationInWindow.x - start.x, height: start.y - event.locationInWindow.y)
        }
        override func mouseDragged(with event: NSEvent) {
            if let start { actions?.change(translation(event, start)) }
        }
        override func mouseUp(with event: NSEvent) {
            guard let start else { return }
            self.start = nil
            actions?.finish(translation(event, start))
        }
    }
}

private struct LoadingBezelPill: View {
    @State private var isPulsing = false

    var body: some View {
        Capsule(style: .continuous)
            .fill(Color.white)
            .opacity(isPulsing ? 0.86 : 0.34)
            .frame(width: 46, height: 3)
            .scaleEffect(x: isPulsing ? 1.0 : 0.74, y: 1.0, anchor: .center)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
            .animation(.easeInOut(duration: 0.72).repeatForever(autoreverses: true), value: isPulsing)
            .onAppear {
                isPulsing = true
            }
    }
}

@MainActor
private final class PanelTimerStorage: ObservableObject {
    nonisolated(unsafe) var pendingHoverClose: [String: DispatchWorkItem] = [:]
    nonisolated(unsafe) var pendingAutoClose: [String: DispatchWorkItem] = [:]

    func cancelAll() {
        pendingHoverClose.values.forEach { $0.cancel() }
        pendingHoverClose.removeAll()
        pendingAutoClose.values.forEach { $0.cancel() }
        pendingAutoClose.removeAll()
    }

    deinit {
        pendingHoverClose.values.forEach { $0.cancel() }
        pendingAutoClose.values.forEach { $0.cancel() }
    }
}

private struct WindowAppearanceTrigger: Hashable {
    let bezelStyle: BrowserBezelStyle
    let hidesStandardWindowButtons: Bool
}

private struct BrowserSettingsContext {
    let keybindStore: KeybindStore
    let profileStore: ProfileStore
    let defaultBrowser: DefaultBrowserController
    let layoutHistory: LayoutEditorHistory
    let windowSize: CGSize
    let contentBounds: CGRect
    let runtimeState: RuntimeState
    let previewEnvironment: LayoutEnvironment
    let windowBackground: AnyView
}

private struct BrowserContentView: View {
    @ObservedObject var tab: BrowserPage
    @ObservedObject var browser: BrowserState
    @ObservedObject var layoutStore: LayoutStore

    let layoutEnvironment: LayoutEnvironment
    let settingsContext: BrowserSettingsContext?
    let shouldMountWebView: Bool
    let focused: Bool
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
                        browser.closePage(id: tab.id)
                    }
                )
                .id(tab.id)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipShape(RoundedRectangle(cornerRadius: webCornerRadius, style: .continuous))
        } else if shouldMountWebView {
            WebView(
                webView: tab.webView,
                cornerRadius: webCornerRadius,
                occlusionRects: occlusionRects,
                focused: focused,
                onMount: onWebViewMounted
            )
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
    let settingsContext: BrowserSettingsContext?
    let onClose: () -> Void

    var body: some View {
        switch page {
        case .settings(let section):
            if let settingsContext {
                BrowserSettingsPage(
                    section: section,
                    browser: browser,
                    layoutStore: layoutStore,
                    layoutHistory: settingsContext.layoutHistory,
                    keybindStore: settingsContext.keybindStore,
                    profileStore: settingsContext.profileStore,
                    defaultBrowser: settingsContext.defaultBrowser,
                    windowSize: settingsContext.windowSize,
                    contentBounds: settingsContext.contentBounds,
                    runtimeState: settingsContext.runtimeState,
                    previewEnvironment: settingsContext.previewEnvironment,
                    windowBackground: settingsContext.windowBackground,
                    onSectionChange: { newSection in
                        browser.openInternalPage(.settings(section: newSection))
                    }
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        case .passwords:
            PasswordsPage(browser: browser, profile: ProfileStore.shared.activeProfile) {
                browser.openInternalPage(.settings(section: .layout))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .component(let route):
            ZStack {
                BrowserChromeBackground(
                    bezelStyle: browser.bezelStyle,
                    cornerRadius: 0,
                    effect: .liquidGlass(
                        style: .regular,
                        tintColor: NSColor.black.withAlphaComponent(0.16)
                    )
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
    @ObservedObject private var addonCatalog = AddonCatalogStore.shared
    @ObservedObject private var services = AddonRuntime.shared
    @State private var serviceOrders = ServiceOrders()
    /// The system's light or dark mode, which the window and pages follow.
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject private var keybindStore = KeybindStore.shared
    @ObservedObject private var profileStore = ProfileStore.shared
    @ObservedObject private var defaultBrowser = DefaultBrowserController.shared
    @StateObject private var runtime = ComponentRuntime()
    @StateObject private var panelTimers = PanelTimerStorage()
    @State private var paneDrag: (id: UUID, offset: CGSize)?
    @ObservedObject private var layoutHistory = LayoutEditorHistory.shared
    /// Components open because the pointer is over their hover area or over them,
    /// including for a moment after it leaves.
    @State private var hovered: Set<String> = []
    /// Panels with `closeAfter` the pointer is over, which don't close themselves yet.
    @State private var pointerOverPanels: Set<String> = []
    @State private var commandKeyMonitor: Any?
    @State private var pageFocusMonitor: Any?
    @State private var webViewOcclusionRootRects: [CGRect] = []
    @State private var externalURLRegistrationID: UUID?
    private let topChromeHeight: CGFloat = 6
    private let nativeTitlebarChromeHeight: CGFloat = 28
    private let contentInset: CGFloat = 6
    private let shellCornerRadius: CGFloat = 20
    private var webCornerRadius: CGFloat {
        max(shellCornerRadius - contentInset, 0)
    }

    /// A new profile shows setup until features are chosen there or it's skipped.
    private var isOnboardingPresented: Bool {
        !services.safeMode && layoutStore.hasLoadedComponents && layoutStore.needsFeatureSetup
    }

    private var isLayoutEditorActive: Bool {
        if case .settings(section: .layout) = BrowserInternalPage.page(for: browser.focusedPage?.url) {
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

    /// Invalidate only the collections being reordered, never the whole window
    /// on each navigation. Never reuse projected records across a profile switch.
    private struct ServiceOrders: Equatable {
        var revision: UInt64 = 0
        var profile = ""
        var inputs: [String: AnyJSON] = [:]
        var results: [String: AnyJSON] = [:]

        func applied(to original: RuntimeState, current: Self) -> RuntimeState {
            guard revision == current.revision, profile == current.profile else { return original }
            var state = original
            for (section, value) in results where inputs[section] == current.inputs[section] {
                state.sections[section] = value
            }
            return state
        }
    }

    private func orders(for state: RuntimeState) -> ServiceOrders {
        var result = ServiceOrders(revision: services.revision, profile: browser.activeProfileID)
        guard services.isReady, services.profileID == browser.activeProfileID else { return result }
        for (name, spec) in ServiceContract.browser where spec.orderedField != nil {
            if let section = spec.section, let owner = services.activeProviders[name], owner != ServiceContract.native {
                result.inputs[section] = state.sections[section]
            }
        }
        return result
    }

    private func projectServices(_ request: ServiceOrders) async {
        var result = request
        for (section, input) in request.inputs {
            do { result.results[section] = try await services.project("browser." + section, state: input) }
            catch is CancellationError { return }
            catch { runtime.report("browser." + section, error.localizedDescription) }
        }
        if !Task.isCancelled && serviceOrders != result { serviceOrders = result }
    }

    /// Some sections change without navigation or a lifecycle event, such as
    /// field edits, download progress and console messages. Observe only the
    /// sections requested by consumers, and send a signal without their values.
    private var serviceSubscriptions: Set<String> {
        var watched = Set<String>()
        for component in layoutStore.activeComponents where component.on["serviceChanged"] != nil {
            for name in component.services.keys {
                if let section = ServiceContract.browser[name]?.section, component.uses.contains(section) {
                    watched.insert(section)
                }
            }
        }
        for record in services.records where record.status.isHealthy && record.manifest.hasBrowserPermission
            && record.manifest.permissions.contains(.events) {
            for name in Set(record.manifest.requires.keys).union(record.manifest.optionalRequires.keys) {
                if let section = ServiceContract.browser[name]?.section, ServiceContract.vmReadable.contains(section) {
                    watched.insert(section)
                }
            }
        }
        return watched
    }

    private func runtimeState(watching sections: Set<String>) -> RuntimeState {
        let uses = Set(layoutStore.userComponents.flatMap(\.uses)).union(sections)
        let includeHistoryData = isLayoutEditorActive || browser.address.isEditing
            || (layoutStore.userComponents + layoutStore.instanceDefinitions).contains {
                $0.uses.contains("history") && (isComponentPageOpen($0) || isOpen($0.type) || $0.activator(.when) != nil)
            }
            || LayoutStore.providedLists(in: layoutStore.document, components: layoutStore.userComponents).contains {
                isOpen($0.list.name) && Contributions.sources(for: $0.provider, in: layoutStore.userComponents)
                    .contains { $0.uses.contains("history") }
            }
        var state = browser.addonState(
            isDefaultBrowser: defaultBrowser.isDefaultBrowser,
            isDark: colorScheme == .dark,
            uses: uses,
            includeHistoryData: includeHistoryData
        )
        if case .object(var pages)? = state.sections["pages"] {
            pages["workspaces"] = .array(layoutStore.activeComponents.filter { $0.isWorkspace }.map {
                ["name": AnyJSON($0.type), "title": AnyJSON($0.title), "icon": AnyJSON($0.icon),
                 "commands": .array($0.handles.keys.sorted().map(AnyJSON.init))]
            })
            state.sections["pages"] = .object(pages)
        }
        return state
    }

    private var componentProps: [String: [String: JSONValue]] {
        LayoutStore.renderProps(in: layoutStore.document, components: layoutStore.userComponents)
    }

    /// What the lists Aria fills show, by source, as many as the longest list of each takes.
    private var listRows: [ListSource: [AnyJSON]] {
        var limits: [ListSource: Int] = [:]
        for list in layoutStore.document.allNodes
        where list.isList && list.listSettings.source != .component {
            limits[list.listSettings.source] = max(limits[list.listSettings.source] ?? 0, list.listSettings.limit)
        }
        return limits.reduce(into: [:]) { rows, entry in
            rows[entry.key] = ListRows.rows(entry.key, browser: browser, limit: entry.value)
        }
    }

    /// What each provided list shows, by list id: its provider's rows for it, as many as it shows, with the
    /// one ↑ and ↓ highlighted marked `selected` (matched by row id so async re-ranks never race).
    private var providedRows: [String: [AnyJSON]] {
        var result: [String: [AnyJSON]] = [:]
        for (list, host) in LayoutStore.providedLists(in: layoutStore.document, components: layoutStore.userComponents) {
            let rows = Contributions.rows(list: list, host: host, components: layoutStore.userComponents, items: runtime.items)
            let selectedID = browser.listSelection[list.id]
            result[list.id] = rows.map { row in
                guard case .object(var object) = row else { return row }
                let rowID = object["id"]?.string
                object["selected"] = AnyJSON(selectedID != nil && rowID == selectedID)
                return .object(object)
            }
        }
        return result
    }

    private func shouldRenderInLiveWindow(_ name: String) -> Bool {
        if let definition = layoutStore.definition(for: name) {
            switch definition.opensAs {
            case .page:
                return isComponentPageOpen(definition)
            case .overlay:
                return definition.alwaysOpen
                    || runtime.toggled.contains(name)
                    || hovered.contains(name)
                    || runtime.parents.values.contains(name)
                    || runtime.holds.values.contains(name)
                    || definition.activator(.when) != nil
            case .nowhere, .placed:
                return true
            }
        }
        return true
    }

    private func makeRenderInput(state: RuntimeState, rows: [ListSource: [AnyJSON]], provided: [String: [AnyJSON]]) -> RenderInput {
        let document = layoutStore.document
        var sources = LayoutStore.renderSources(layoutStore.sources, in: document,
                                                components: layoutStore.userComponents)
        // Skip closed overlays, closed page components, and closed list providers to prevent background render fan-out.
        for name in Array(sources.keys) where !shouldRenderInLiveWindow(name) {
            sources.removeValue(forKey: name)
        }
        let providedListEntries = LayoutStore.providedLists(in: document, components: layoutStore.userComponents)
        for (list, provider) in providedListEntries {
            let sourcesForList = Contributions.sources(for: provider, in: layoutStore.userComponents)
            let readsAddress = provider.provider.map { spec in
                spec.inputs.contains { spec.input($0.name, in: list.listSettings) == "address" }
            } ?? false
            // Keep lightweight chrome lists warm inside collapsible panels so opening a panel
            // never shows an empty list, while skipping input-bound or on-demand providers when closed.
            let hasInputs = !(provider.provider?.inputs.isEmpty ?? true)
            let onDemand = hasInputs || sourcesForList.contains {
                !$0.uses.isDisjoint(with: ["history", "db", "passwords"])
                    || !$0.local.isEmpty || $0.onOpen != nil || $0.onClose != nil
            }
            if onDemand && !document.ancestors(of: list.id).filter(\.isPanel).allSatisfy({ isOpen($0.name) })
                && !(readsAddress && browser.address.isEditing) {
                for source in sourcesForList {
                    sources.removeValue(forKey: LayoutDocument.instanceName(source.type, list.id))
                }
            }
        }
        var input = RenderInput(sources: sources, props: componentProps, state: state, actionSources: layoutStore.sources)
        let address = browser.address
        let addressList = address.owner == nil ? nil : address.list ?? ""
        if let owner = address.owner {
            for field in layoutStore.nodes(withRole: "address") where field.name != owner {
                input.inactiveAddressClients.insert(field.name)
            }
            for (list, host) in providedListEntries where list.id != addressList {
                for source in Contributions.sources(for: host, in: layoutStore.userComponents) {
                    input.inactiveAddressClients.insert(LayoutDocument.instanceName(source.type, list.id))
                }
            }
        }
        input.inputs = LayoutStore.providerInputs(in: document, components: layoutStore.userComponents, addressList: addressList) { browser.inputValue($0) }
        LayoutStore.addRows(to: &input, sources: layoutStore.sources, in: document,
                            components: layoutStore.userComponents) { list in
            if list.listSettings.source == .component { return provided[list.id] ?? [] }
            return Array((rows[list.listSettings.source] ?? []).prefix(max(0, list.listSettings.limit)))
        }
        return input
    }

    private struct ServiceChanges: Equatable {
        let bookmarks: [BrowserBookmark]
        let downloads: [UUID: BrowserDownloadStatus]
        let history: UInt64
        let session: [AnyJSON]
        let credentials: UInt64
        let profile: UInt64
        let visible: [UUID]
        let metadata: [String: [String: AnyJSON]]
    }

    private var browserEvents: some View {
        let changes = ServiceChanges(bookmarks: browser.bookmarks,
            downloads: Dictionary(browser.downloads.map { ($0.id, $0.status) }, uniquingKeysWith: { _, new in new }),
            history: browser.historyRevision, session: browser.recentlyClosed, credentials: browser.passwordsRevision,
            profile: browser.profileGeneration, visible: browser.pages.visible, metadata: browser.pages.metadata)
        return Color.clear.allowsHitTesting(false)
        .onChange(of: changes) { old, new in
            if old.bookmarks != new.bookmarks { dispatchEvent("bookmarksChanged", [:]) }
            if old.downloads != new.downloads { dispatchEvent("downloadsChanged", [:]) }
            if old.history != new.history { dispatchEvent("historyChanged", [:]) }
            if old.session != new.session { dispatchEvent("sessionChanged", [:]) }
            if old.credentials != new.credentials { dispatchEvent("credentialsChanged", [:]) }
            if old.profile != new.profile { dispatchEvent("profileChanged", [:]) }
            if old.visible != new.visible { dispatchEvent("visibilityChanged", [:]) }
            if old.metadata != new.metadata { dispatchEvent("metadataChanged", [:]) }
        }
        .onChange(of: browser.pages.open.map(\.id)) { before, after in
            let old = Set(before), new = Set(after)
            for id in after where !old.contains(id) { dispatchEvent("pageCreated", ["id": AnyJSON(id.uuidString)]) }
            for id in before where !new.contains(id) { dispatchEvent("pageClosed", ["id": AnyJSON(id.uuidString)]) }
            if old == new { dispatchEvent("pagesReordered", [:]) }
        }
        .onChange(of: browser.pages.workspace) { _, name in
            paneDrag = nil
            if browser.hasLoadedStartupData { browser.persistSession() }
            dispatchEvent("workspaceChanged", ["name": AnyJSON(name)])
        }
        .onChange(of: browser.focusedPageID) { _, id in
            dispatchEvent(ComponentEvent.pageFocused, ["pageId": AnyJSON(id?.uuidString)])
        }
        .onChange(of: browser.activePageCommits) { _, _ in
            dispatchEvent(ComponentEvent.pageChanged, [
                "pageId": AnyJSON(browser.focusedPage?.id.uuidString),
                "url": AnyJSON(browser.focusedPage?.url?.absoluteString),
            ])
        }
    }

    var body: some View {
        // Built once per update: avoids recomputing runtimeState, listRows, and providedRows multiple times per body pass.
        let subscribed = serviceSubscriptions
        let original = runtimeState(watching: subscribed)
        let watched = original.sections.filter { subscribed.contains($0.key) }
        let request = orders(for: original)
        let state = serviceOrders.applied(to: original, current: request)
        let rows = listRows
        let provided = providedRows
        let input = makeRenderInput(state: state, rows: rows, provided: provided)
        return GeometryReader { proxy in
            windowCanvas(size: proxy.size, state: state, rows: rows, provided: provided, input: input)
        }
        .ignoresSafeArea()
        .background(
            WindowAccessor(
                trigger: WindowAppearanceTrigger(
                    bezelStyle: browser.bezelStyle,
                    hidesStandardWindowButtons: !showsNativeWindowControls
                )
            ) { window in
                WindowAccessor.configureBrowserWindow(
                    window,
                    bezelStyle: browser.bezelStyle,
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
            id: ObjectIdentifier(browser),
            hasFindQuery: !browser.findQuery.isEmpty,
            run: { runCommand($0, origin: .userAction) }
        ))
        .onChange(of: profileStore.activeProfileID) { _, newID in
            if let profile = profileStore.profile(withID: newID) {
                clearHover()
                runtime.reset()
                browser.switchProfile(to: profile)
            }
        }
        .onChange(of: layoutStore.document) { previous, current in
            runtime.cancelListKeys()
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
            if let name = browser.pages.workspace, layoutStore.definition(for: name)?.isWorkspace != true { browser.pages.workspace = nil }
            syncBrowserHooks()
        }
        .onChange(of: layoutStore.activePageScripts) { _, scripts in
            browser.updateComponentPageScripts(scripts)
        }
        .background(browserEvents)
        .onChange(of: watched) { before, after in
            guard browser.activeProfileID == services.profileID else { return }
            for (section, value) in after where before[section] != value {
                services.serviceEvent("browser." + section, event: "changed", windowID: browser.eventWindowID)
            }
        }
        .task(id: request) { await projectServices(request) }
        .onAppear {
            defaultBrowser.refresh()
            browser.updateComponentPageScripts(layoutStore.activePageScripts)
            syncBrowserHooks()
            installCommandKeyMonitorIfNeeded()
            if pageFocusMonitor == nil {
                pageFocusMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { event in
                    guard !isLayoutEditorActive, !isOnboardingPresented, let window = event.window, window === windowReference.window, let content = window.contentView,
                          let hit = content.hitTest(content.convert(event.locationInWindow, from: nil)) else { return event }
                    var view: NSView? = hit
                    while let current = view {
                        if let web = current as? BrowserWebView, let tab = browser.tab(for: web),
                           browser.pages.visible.contains(tab.id), browser.focusedPageID != tab.id {
                            browser.focusPage(id: tab.id)
                            break
                        }
                        view = current.superview
                    }
                    return event
                }
            }
        }
        .onChange(of: browser.isElementFullscreenActive) { _, isActive in
            guard isActive else {
                return
            }

            clearHover()
            webViewOcclusionRootRects = []
        }
        .onDisappear {
            if let pageFocusMonitor { NSEvent.removeMonitor(pageFocusMonitor) }
            runtime.cancelListKeys()
            pageFocusMonitor = nil
            browser.onNoticeAction = nil
            browser.onPageEvent = nil
            panelTimers.cancelAll()
            externalURLRouter.unregister(id: externalURLRegistrationID)
            externalURLRegistrationID = nil
            removeCommandKeyMonitor()
        }
    }

    private func pageLayer(_ plan: WorkspacePlan?, in area: CGRect, environment: LayoutEnvironment,
                           settings: BrowserSettingsContext?, radius: CGFloat) -> some View {
        let panes = plan?.panes ?? []
        let multiple = panes.count > 1
        return ZStack(alignment: .topLeading) {
            if panes.isEmpty { Color.white }
            ForEach(panes) { pane in
                if let tab = browser.pages.open.first(where: { $0.id == pane.id }) {
                    let rect = pane.frame(in: area)
                    let focused = tab.id == browser.focusedPageID
                    let drag = paneDrag?.id == pane.id ? paneDrag?.offset ?? .zero : .zero
                    BrowserContentView(
                        tab: tab, browser: browser, layoutStore: layoutStore, layoutEnvironment: environment,
                        settingsContext: settings, shouldMountWebView: browser.shouldMountWebView(for: tab),
                        focused: focused, webCornerRadius: radius,
                        occlusionRects: focused && browser.isElementFullscreenActive ? [] : webViewOcclusionRects(
                            rootRects: webViewOcclusionRootRects, webOrigin: rect.origin, webSize: rect.size),
                        onWebViewMounted: { browser.webViewDidMount(for: tab.id) }
                    )
                    .frame(width: rect.width, height: rect.height)
                    .overlay {
                        if multiple && focused {
                            RoundedRectangle(cornerRadius: radius).strokeBorder(Color.accentColor, lineWidth: 2)
                                .allowsHitTesting(false)
                        }
                    }
                    .overlay(alignment: .top) {
                        if pane.movable == true, let name = browser.pages.workspace,
                           let action = layoutStore.definition(for: name)?.on["paneMoved"] {
                            Text(tab.displayTitle)
                                .font(.caption).lineLimit(1).padding(.horizontal, 12).padding(.vertical, 4)
                                .background(.regularMaterial, in: Capsule())
                                .overlay {
                                    PaneDragHandle(focus: {
                                        browser.focusPage(id: tab.id)
                                    }, change: { delta in
                                        paneDrag = (pane.id, delta)
                                    }, finish: { delta in
                                        paneDrag = nil
                                        guard area.width > 0, area.height > 0, hypot(delta.width, delta.height) >= 3,
                                              name == browser.pages.workspace else { return }
                                        let x = min(max(0, pane.x + delta.width / area.width), 1 - pane.width)
                                        let y = min(max(0, pane.y + delta.height / area.height), 1 - pane.height)
                                        perform(action, in: name, host: name, origin: .userAction,
                                                event: ["id": AnyJSON(tab.id.uuidString), "x": .number(x), "y": .number(y)])
                                    })
                                }
                                .webViewOcclusionRegion()
                                .padding(.top, 4)
                        }
                    }
                    .zIndex(pane.movable == true && focused ? 1 : 0)
                    .offset(x: rect.minX - area.minX + drag.width, y: rect.minY - area.minY + drag.height)
                }
            }
        }
        .frame(width: area.width, height: area.height, alignment: .topLeading)
    }

    private func placingSurfaces(in env: LayoutEnvironment, surfaces: WindowSurfaces, frames: WindowFrames,
                                 settings: BrowserSettingsContext?, radius: CGFloat) -> LayoutEnvironment {
        var result = env
        result.surface = { node in
            if let id = surfaces.previews[node.id] {
                return AnyView(embeddedWebView(pageIDString: id.uuidString, cornerRadius: radius))
            }
            guard let area = frames.frames[node.id], let plan = surfaces.hosts[node.id] else { return AnyView(Color.clear) }
            return AnyView(pageLayer(plan, in: area, environment: env, settings: settings,
                                     radius: node.props?["cornerRadius"]?.number ?? radius))
        }
        return result
    }

    private struct RenderTrigger: Equatable {
        let generation: Int
        let input: RenderInput
    }

    private func windowCanvas(size: CGSize, state: RuntimeState, rows: [ListSource: [AnyJSON]],
                              provided: [String: [AnyJSON]], input: RenderInput) -> some View {
        let isElementFullscreenActive = browser.isElementFullscreenActive
        let topInset = effectiveTopChromeHeight
        let bounds = CGRect(
            x: contentInset,
            y: topInset,
            width: max(0, size.width - 2 * contentInset),
            height: max(0, size.height - topInset - contentInset)
        )
        let document = layoutStore.document
        let hidden = closedViews(in: document)
        let sizedInput: RenderInput = {
            var result = input
            result.addArrangements(in: document, hidden: hidden, components: layoutStore.userComponents, bounds: bounds) { natural($0) }
            return result
        }()
        let frames = WindowFrames(document, in: bounds, hidden: hidden, arrangements: runtime.arrangements) { natural($0) }
        let internalPage = BrowserInternalPage.page(for: browser.focusedPage?.url)
        let isShowingInternalPage = internalPage != nil
        let isShowingSettings: Bool = {
            if case .settings = internalPage { return true }
            return false
        }()
        let workspace = browser.pages.workspace.flatMap { name in
            layoutStore.definition(for: name)?.isWorkspace == true ? runtime.workspaces[name] : nil
        }
        let surfaces = WindowSurfaces(document: document, frames: frames, hidden: hidden, bounds: bounds,
            pages: browser.pages, workspace: workspace, layoutEditorActive: isLayoutEditorActive,
            internalPage: isShowingInternalPage)
        let focusFrame = surfaces.focusedFrame
        let webRect = focusFrame
        let rules = surfaces.links.merging(layoutStore.modifierRules) { plan, _ in plan }
        let overlayNodes = surfaces.focusedHost.flatMap { document.node($0)?.children }
        let overlays = LayoutDocument(root: overlayNodes?.isEmpty == false ? overlayNodes! : document.pagePanels, props: document.props)
        let webOrigin = focusFrame.origin
        let webSize = focusFrame.size
        let webRadius = document.props(of: LayoutDocument.webViewType)["cornerRadius"]?.number.map { CGFloat($0) }
            ?? webCornerRadius
        let liveEnvironment = layoutEnvironment(isPreview: false, rows: rows, provided: provided, input: input)
        let settingsContext: BrowserSettingsContext? = isShowingSettings
            ? BrowserSettingsContext(
                keybindStore: keybindStore,
                profileStore: profileStore,
                defaultBrowser: defaultBrowser,
                layoutHistory: layoutHistory,
                windowSize: size,
                contentBounds: bounds,
                runtimeState: state,
                previewEnvironment: layoutEnvironment(isPreview: true, rows: rows, provided: provided, input: input),
                windowBackground: AnyView(
                    BrowserChromeBackground(
                        bezelStyle: browser.bezelStyle,
                        cornerRadius: shellCornerRadius,
                        effect: .material
                    )
                )
            )
            : nil
        return ZStack(alignment: .topLeading) {
            BrowserChromeBackground(
                bezelStyle: browser.bezelStyle,
                cornerRadius: shellCornerRadius,
                effect: .liquidGlass(style: .clear)
            )
            .frame(width: size.width, height: size.height, alignment: .top)
            .allowsHitTesting(false)

            if let plan = surfaces.standalone {
                pageLayer(plan, in: bounds, environment: liveEnvironment, settings: settingsContext,
                          radius: webRadius)
                    .offset(x: bounds.minX, y: bounds.minY)
                    .zIndex(2)
            }
            Color.clear.allowsHitTesting(false)
                .task(id: RenderTrigger(generation: runtime.generation, input: sizedInput)) { await runtime.update(sizedInput) }
                .onChange(of: surfaces.visible, initial: true) { _, ids in
                    if browser.pages.visible != ids { browser.pages.visible = ids }
                }
                .onChange(of: surfaces.focusedHost, initial: true) { _, id in browser.pages.focusedHost = id }
                .onChange(of: surfaces.adjacent, initial: true) { _, id in browser.pages.adjacent = id }
                .onChange(of: rules, initial: true) { _, value in browser.pages.links = value }
                .onChange(of: browser.profileGeneration) { _, _ in browser.pages.links = rules }

            // WebKit moves the live view to its own fullscreen window. Keep its original
            // host mounted so WebKit can put it back in the same pane on exit.
            LayoutWindowView(
                document: document,
                frames: frames,
                size: size,
                environment: placingSurfaces(in: liveEnvironment, surfaces: surfaces, frames: frames,
                                               settings: settingsContext, radius: webRadius),
                hidden: hidden,
                occludesWebView: true
            )
            .zIndex(1)

            if !isElementFullscreenActive {
                let webViewOverlays = overlayComponents.filter { $0.overlayScope == "webview" }
                if !isShowingInternalPage && !webViewOverlays.isEmpty && webSize.width > 0 && webSize.height > 0 {
                    webViewOverlayLayer(webViewOverlays, size: webSize, environment: liveEnvironment)
                        .frame(width: webSize.width, height: webSize.height)
                        .clipShape(RoundedRectangle(cornerRadius: webRadius, style: .continuous))
                        .offset(x: webOrigin.x, y: webOrigin.y)
                        .zIndex(1.3)
                }

                // The window frame: it moves the window, and shows when the page is loading.
                WindowDragHandle()
                    .frame(width: size.width, height: topInset)
                    .contentShape(Rectangle())

                if browser.focusedPage?.isLoading == true {
                    LoadingBezelPill()
                        .frame(width: size.width, height: topChromeHeight)
                        .allowsHitTesting(false)
                        .transition(.opacity)
                }

                let hasPinnedPageOverlay = overlays.root.contains { PageContentLayout.anchor(of: $0) == .page }
                if !isShowingInternalPage && webSize.width > 0 && webSize.height > 0
                    && (browser.autofillOverlay != nil || browser.videoOverlay != nil || !browser.pageTargets.isEmpty || hasPinnedPageOverlay) {
                    PageContentOverlayLayer(
                        document: overlays,
                        autofill: browser.autofillOverlay,
                        video: browser.videoOverlay,
                        targets: browser.pageTargets,
                        pageID: browser.focusedPage?.id,
                        webRect: focusFrame,
                        zoom: browser.focusedPage?.pageZoom ?? 1,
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
                    overlayLayer(windowOverlays, size: size, topEdgeInset: topEdgeInset, environment: liveEnvironment)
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
                        catalog: addonCatalog.catalog,
                        styles: layoutStore.styles,
                        onApply: { choice in
                            let profileID = profileStore.activeProfileID
                            try await layoutStore.applyFeatureSetup(features: choice.features, styleID: choice.styleID, providers: choice.providers)
                            profileStore.setSkipEmptyOnboarding(false, for: profileID)
                            layoutHistory.clear(for: profileID)
                            if choice.openEditor { openInternalPage(.settings(section: .layout)) }
                        },
                        onStartBlank: {
                            layoutStore.skipFeatureSetup()
                            profileStore.setSkipEmptyOnboarding(true, for: profileStore.activeProfileID)
                        },
                        onDismiss: nil
                    )
                    .id(profileStore.activeProfileID)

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
            if !Self.rectsApproximatelyEqual(webViewOcclusionRootRects, rects) {
                webViewOcclusionRootRects = rects
            }
        }
        .ignoresSafeArea()
        .animation(.easeInOut(duration: 0.16), value: runtime.toggled)
        .animation(.easeInOut(duration: 0.16), value: browser.bezelStyle)
        .animation(.easeInOut(duration: 0.18), value: isOnboardingPresented)
        .onChange(of: openComponents) { before, after in componentsChanged(from: before, to: after) }
        .onReceive(NotificationCenter.default.publisher(for: AddonRuntime.invalidated)) { notification in
            guard let contract = notification.object as? String, browser.activeProfileID == profileStore.activeProfileID else { return }
            let info = notification.userInfo?["change"] as? AnyJSON ?? ["contract": AnyJSON(contract)]
            if let id = info["windowId"]?.string, id != browser.eventWindowID { return }
            dispatchEvent("serviceChanged", info)
        }
    }

    /// Open overlay components scoped strictly to the WebView area (e.g. PageFailure)
    /// so they never cover browser chrome, sidebar, or native Settings.
    private func webViewOverlayLayer(_ overlays: [ComponentDefinition], size: CGSize, environment: LayoutEnvironment) -> some View {
        let top = overlays.contains { $0.overlayAlign == "top" }
        return ZStack(alignment: top ? .top : .center) {
            Color(nsColor: .windowBackgroundColor).opacity(0.94)
                .allowsHitTesting(false)
                .webViewOcclusionRegion()
            VStack(spacing: 12) {
                ForEach(overlays) { definition in
                    sizedComponent(definition, environment: environment)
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
    private func overlayLayer(_ overlays: [ComponentDefinition], size: CGSize, topEdgeInset: CGFloat,
                              environment: LayoutEnvironment) -> some View {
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
                (scrim == "accent" ? Color.accentColor.opacity(0.24) : Color.black.opacity(0.18))
                    .contentShape(Rectangle())
                    .webViewOcclusionRegion()
                    .onTapGesture { scrimOverlays.forEach { runtime.close($0.type) } }
            }
            ForEach(buckets, id: \.key) { bucket in
                let items = overlays.filter { overlayBucketKey($0.overlayAlign) == bucket.key }
                if !items.isEmpty {
                    VStack(alignment: horizontalAlignment(for: bucket.key), spacing: 10) {
                        ForEach(items) { definition in
                            sizedComponent(definition, environment: environment)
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
                // Route layout editing (copy/paste/undo/redo) and native text shortcuts before browser keybinds.
                if let key = event.charactersIgnoringModifiers?.lowercased() {
                    if modifiers == [.command], ["c", "v", "x", "a", "z"].contains(key) {
                        return event
                    }
                    if modifiers == [.command, .shift], key == "z" {
                        return event
                    }
                }
                if modifiers.isEmpty && event.keyCode == 53 && runtime.toggled.isEmpty {
                    return event
                }
            }

            // Esc closes components opened by a button, shortcut or command, and stops address editing.
            // Let a focused text field handle its own Esc (e.g. Find or History search) when not editing the address bar.
            if modifiers.isEmpty && event.keyCode == 53 && (!runtime.toggled.isEmpty || browser.address.isEditing) {
                if browser.address.isEditing {
                    finishAddress(focusPage: true)
                    runtime.closeAll()
                    return nil
                }
                if !(windowReference.window?.firstResponder is NSTextView) {
                    runtime.closeAll()
                    return nil
                }
            }

            guard !modifiers.isDisjoint(with: [.command, .control, .option]) else { return event }
            let matches = keybindStore.componentBindings(in: layoutStore.activeDefinitions).filter { $0.shortcut.matches(event) }
            if let binding = matches.first {
                // A panel's keybind that components inside it also bind opens the panel, then runs their
                // bindings. With nothing inside it binding them, the browser's own keybind for the keys runs too:
                // ⌘= opens the zoom panel and zooms, ⌘F opens the find panel and focuses its field.
                // With neither, the keybind toggles the panel itself (e.g. ⇧⌘S).
                // `KeybindStore.sharing` decides the same way for the Keybinds page; keep the two in step.
                if let panel = matches.first(where: { LayoutDocument.panelID($0.component) != nil }) {
                    let nested = matches.filter { layoutStore.document.places($0.component, inside: panel.component) }
                    let inside = nested.isEmpty ? Array(matches.filter { $0.action.kind == .command }.prefix(1)) : nested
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

            if let binding = keybindStore.matching(event) ?? layoutStore.recoveryBindings.first(where: { $0.shortcut?.matches(event) == true }),
               canRunCommand(binding.command, arg: binding.arg) {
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
        runtime.closeAll()
        browser.openInternalPage(page)
    }

    // MARK: Components

    private func natural(_ node: LayoutNode) -> CGSize {
        layoutStore.natural(node)
    }

    private func isComponentPageOpen(_ definition: ComponentDefinition) -> Bool {
        guard definition.opensAs == .page else { return false }
        return browser.pages.open.contains { tab in
            if case .component(let route) = BrowserInternalPage.page(for: tab.url) {
                return route == definition.pageRoute
            }
            return false
        }
    }

    private func isComponentPageFocused(_ definition: ComponentDefinition) -> Bool {
        guard definition.opensAs == .page,
              case .component(let route) = BrowserInternalPage.page(for: browser.focusedPage?.url) else {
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
            if definition.application != nil {
                return isComponentPageOpen(definition) || (!panelsAround || isShowingWherePlaced(name))
            }
            return runtime.trees[name] != nil && isComponentPageOpen(definition)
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
    /// Starts, or starts over, the count after which a panel with `closeAfter` closes itself.
    /// While the pointer is over the panel, it waits another round.
    private func restartAutoClose(_ name: String) {
        panelTimers.pendingAutoClose.removeValue(forKey: name)?.cancel()
        guard let id = LayoutDocument.panelID(name), let settings = layoutStore.document.node(id)?.settings,
              !settings.alwaysShowing, let delay = settings.closeAfter else { return }
        let timers = panelTimers
        let work = DispatchWorkItem {
            timers.pendingAutoClose[name] = nil
            if pointerOverPanels.contains(name) { restartAutoClose(name) } else { forceClose(name) }
        }
        panelTimers.pendingAutoClose[name] = work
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
        let document = layoutStore.document
        if let list = document.node(name), list.isList {
            return document.ancestors(of: name).filter { $0.isPanel && !$0.settings.alwaysShowing }
        }
        guard LayoutDocument.panelID(name) == nil, let definition = layoutStore.definition(for: name),
              definition.opensAs == .placed, definition.alwaysOpen else { return [] }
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
        var opened = Set(layoutStore.activeDefinitions.map(\.type).filter { isOpen($0) })
        let document = layoutStore.document
        for (list, host) in LayoutStore.providedLists(in: document, components: layoutStore.userComponents)
            where document.ancestors(of: list.id).filter(\.isPanel).allSatisfy({ isOpen($0.name) }) {
            for provider in Contributions.sources(for: host, in: layoutStore.userComponents)
                where !list.listSettings.disabledProviders.contains(provider.type) {
                opened.insert(LayoutDocument.instanceName(provider.type, list.id))
            }
        }
        if let workspace = browser.pages.workspace { opened.insert(workspace) }
        return opened
    }

    /// Runs components' onOpen and onClose, and puts closed components back to their starting state.
    private func componentsChanged(from before: Set<String>, to after: Set<String>) {
        browser.isConsoleVisible = after.contains { layoutStore.definition(for: $0)?.uses.contains("console") == true }
        browser.isHistoryVisible = after.contains { layoutStore.definition(for: $0)?.uses.contains("history") == true }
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
            panelTimers.pendingAutoClose.removeValue(forKey: name)?.cancel()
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
            if layoutStore.definition(for: node.name)?.application != nil { return false }
            return layoutStore.definition(for: node.name)?.opensAs != .placed || !isOpen(node.name, panelsAround: false)
        }.map(\.id))
    }

    /// Open overlay components, shown over the middle of the window.
    private var overlayComponents: [ComponentDefinition] {
        layoutStore.userComponents.filter { $0.opensAs == .overlay && isOpen($0.type) }
    }

    private func sizedComponent(_ definition: ComponentDefinition, environment: LayoutEnvironment) -> some View {
        ComponentView(node: LayoutNode(id: "overlay-\(definition.type)", type: definition.type), host: definition.type,
                      axis: .vertical, fills: definition.height != nil, environment: environment)
            .frame(width: definition.width, height: definition.height)
            .fixedSize(horizontal: definition.width == nil, vertical: definition.height == nil)
    }

    private func activeHandler(for command: String, excluding component: String) -> ComponentDefinition? {
        layoutStore.behavior.provider("command." + command) {
            $0.type != LayoutDocument.baseType(component) && $0.handles[command] != nil
        }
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
                return isComponentPageFocused(definition)
            }
            return isOpen(action.target)
        }
        if action.kind == .command {
            if let handler = activeHandler(for: action.target, excluding: "") {
                if handler.opensAs == .page {
                    return isComponentPageFocused(handler)
                }
                return isOpen(handler.type)
            }

        }
        return false
    }

    /// Runs an action from `component`. `host` is the enclosing window-level component (kept open while
    /// a child opened from its slot stays open). `origin` gates sensitive host actions.
    private func perform(_ action: PieceAction, in component: String, host: String, origin: ActionOrigin,
                         event: AnyJSON?, handled: Set<String> = [], keyItem: AnyJSON? = nil) {
        let target = action.target.isEmpty ? component : action.target
        // A component that's always open inside a panel opens and closes with that panel: the one the
        // action came from, else an open one, else the first.
        let panels = action.kind == .open || action.kind == .toggle || action.kind == .close ? panelsOpening(target) : []
        let panel = panels.first { $0.name == host } ?? panels.first { isOpen($0.name) } ?? panels.first
        let name = panel?.name ?? layoutStore.document.node(target).flatMap { $0.isList ? $0.name : nil } ?? target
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
                guard AriaSDK.Policy.isAllowed("openPage", origin: origin) else { return }
                let page = BrowserInternalPage.component(route: definition.pageRoute)
                if action.kind == .toggle && isComponentPageFocused(definition) {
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
                guard AriaSDK.Policy.isAllowed("closePage", origin: origin) else { return }
                browser.closeInternalPage(.component(route: definition.pageRoute))
            } else {
                if panels.isEmpty || panels.contains(where: { $0.name == host }) { runtime.close(name) }
                else { for panel in panels { runtime.close(panel.name) } }
            }
        case .command:
            var arg = action.arg ?? event
            // An input set as it's typed takes what was typed.
            if action.target == "setInput", case .object(var object)? = action.arg, object["text"] == nil, let text = event?.string {
                object["text"] = AnyJSON(text)
                arg = .object(object)
            }
            runCommand(action.target, arg, from: component, host: ownerHost, origin: origin, handled: handled)
        case .openAddress:
            guard AriaSDK.Policy.isAllowed("openPage", origin: origin) else { return }
            _ = browser.openNewPage(from: action.target.isEmpty ? event?.string ?? "" : action.target)
        case .navigate:
            guard AriaSDK.Policy.isAllowed("navigatePage", origin: origin) else { return }
            _ = browser.navigateAddress(action.target.isEmpty ? event?.string ?? "" : action.target)
        case .set:
            guard !component.isEmpty else { return }
            runtime.setLocal(component, action.target, action.arg ?? event)
        case .fn:
            let profile = browser.profileGeneration
            let source = layoutStore.sources[LayoutDocument.baseType(component)]
            Task {
                guard profile == browser.profileGeneration else { return }
                let actions = await runtime.call(component, action, event: event, keyItem: keyItem)
                guard profile == browser.profileGeneration, source == layoutStore.sources[LayoutDocument.baseType(component)] else { return }
                for next in actions where next.kind != .fn {
                    perform(next, in: component, host: host, origin: origin, event: nil, handled: handled)
                }
            }
        }
    }

    /// Runs a command. Security policy runs first; then an active component that `handles` it runs
    /// (unless host-protected or the component itself is calling through to Aria's SDK).
    private func runCommand(_ command: String, _ arg: AnyJSON? = nil, from component: String = "",
                            host: String = "", origin: ActionOrigin = .userAction, handled: Set<String> = []) {
        let callerUses = layoutStore.definition(for: component)?.uses ?? []
        if let denial = AriaSDK.Policy.denialReason(command, origin: origin, callerComponent: component, callerUses: callerUses) {
            if !component.isEmpty { runtime.report(component, denial) }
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
        if origin == .userKey, ["moveSelection", "listKey", "chooseSelection"].contains(command),
           let list = arg?["list"]?.string, let shown = providedList(named: list) {
            if command == "moveSelection" && !isOpen(shown.list.name) {
                perform(PieceAction(kind: .open, target: shown.list.id), in: component, host: component, origin: origin, event: nil)
            }
            let address = browser.address
            let values = LayoutStore.boundInputs(for: shown.list, provider: shown.provider,
                addressList: address.owner == nil ? nil : address.list ?? "", value: browser.inputValue)
            let instance = LayoutDocument.instanceName(shown.provider.type, shown.list.id)
            // Plain Return submits free text immediately unless an arrow is still waiting.
            let needsRows = command != "chooseSelection" || arg?["otherwise"] == nil || browser.listSelection[shown.list.id] != nil
            if runtime.enqueueIfRendering(instance, inputs: values, needsRows: needsRows, perform: {
                runCommand(command, arg, from: component, host: host, origin: origin, handled: handled)
            }) { return }
        }
        // Existing command consumers use the selected contract's extension chain, too.
        if let target = services.hookedContract(for: command), !component.isEmpty {
            let profile = browser.activeProfileID
            Task {
                do {
                    _ = try await services.callFromComponent(component, windowID: browser.eventWindowID, profile: profile,
                        contract: target, range: "^1", method: command, payload: arg ?? .null,
                        origin: origin, uses: callerUses, browser: browser)
                } catch { if browser.activeProfileID == profile { runtime.report(component, error.localizedDescription) } }
            }
            return
        }
        switch command {
        case "requestService":
            guard let contract = arg?["contract"]?.string, let method = arg?["method"]?.string,
                  let key = arg?["key"]?.string, !key.isEmpty,
                  let range = layoutStore.definition(for: component)?.services[contract] else { return }
            let ticket = runtime.beginRequest(component, key: key)
            let profile = browser.activeProfileID
            let generation = browser.profileGeneration
            let source = layoutStore.sources[LayoutDocument.baseType(component)]
            Task {
                do {
                    let reply = try await AddonRuntime.shared.callFromComponent(component, windowID: browser.eventWindowID,
                        profile: profile, contract: contract, range: range, method: method, payload: arg?["payload"] ?? .null, origin: origin, uses: callerUses, browser: browser)
                    guard runtime.finishRequest(component, key: key, ticket: ticket), generation == browser.profileGeneration, source == layoutStore.sources[LayoutDocument.baseType(component)] else { return }
                    runtime.setLocal(component, key, reply)
                } catch {
                    if runtime.finishRequest(component, key: key, ticket: ticket), generation == browser.profileGeneration { runtime.report(component, error.localizedDescription) }
                }
            }
        case "useWorkspace":
            guard let name = arg?.string ?? arg?["name"]?.string else { return }
            let active = arg?["active"]?.bool ?? (name != browser.pages.workspace)
            if name.isEmpty || (!active && name == browser.pages.workspace) { browser.pages.workspace = nil }
            else if active && layoutStore.definition(for: name)?.isWorkspace == true { browser.pages.workspace = name }
        case "openPage":
            if let raw = arg?["url"]?.string, let url = URL(string: raw), BrowserNavigation.isAllowedExternalURL(url) {
                let page = browser.openKernelPage(url: url, background: arg?["background"]?.bool == true)
                if let metadata = arg?["metadata"], !component.isEmpty {
                    browser.pages.annotate(metadata, page: page.id.uuidString, owner: LayoutDocument.baseType(component))
                    browser.persistSession()
                }
            }
        case "pageMetadata":
            guard let id = arg?["id"]?.string, !component.isEmpty, let value = arg?["value"] else { return }
            let key = LayoutDocument.baseType(component)
            if browser.pages.metadata[key]?[id] != value {
                browser.pages.annotate(value, page: id, owner: key)
                browser.persistSession()
            }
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
            layoutHistory.clear(for: profileStore.activeProfileID)
        case "editAddress" where !layoutStore.nodes(withRole: "address").isEmpty:
            beginAddress(.navigate, text: arg?.string ?? browser.focusedPage?.addressText ?? "", sender: component)
        case "newPage" where (arg?.string ?? "").trimmingCharacters(in: .whitespaces).isEmpty
            && !layoutStore.nodes(withRole: "address").isEmpty:
            // A field that's always showing edits in place on a blank tab; one in a panel opens it, and
            // what's typed opens in a new tab. The layout editor covers the window's panels, so from it
            // the new tab opens first and its address is edited there.
            if isLayoutEditorActive || layoutStore.nodes(withRole: "address").contains(where: { panelsOpening($0.name).isEmpty }) {
                browser.newPage()
                beginAddress(.navigate, text: "")
            } else {
                beginAddress(.newPage, text: "")
            }
        case "focusAddress":
            // The address field took the keyboard: start editing, unless that's already under way.
            if !browser.address.isEditing || component != browser.address.owner {
                runCommand("editAddress", nil, from: component, host: host, origin: origin, handled: handled)
            }
        case "typeAddress":
            if let field = layoutStore.nodes(withRole: "address").first(where: { $0.name == component }), field.name != browser.address.owner {
                beginAddress(.navigate, text: "", sender: component)
            }
            browser.typeAddress(arg?.string ?? "")
            openLinked(by: layoutStore.nodes(withRole: "address").filter { $0.name == browser.address.owner }, typed: browser.address.text)
        case "setInput":
            guard let name = arg?["name"]?.string, !name.isEmpty else { return }
            let text = arg?["text"]?.string ?? ""
            browser.setInput(name, text)
            openLinked(by: layoutStore.nodes(withRole: "input").filter { $0.props?["input"]?.string == name }, typed: text)
        case "blurInput":
            guard let name = arg?.string, !name.isEmpty else { return }
            blurInput(name)
        case "moveSelection":
            guard let list = arg?["list"]?.string, let by = arg?["by"]?.number else { return }
            moveSelection(in: list, by: Int(by), host: component)
        case "chooseSelection":
            guard let list = arg?["list"]?.string, !chooseSelection(in: list, origin: origin) else { return }
            // Nothing highlighted: the field's own action, like opening the address typed, or the first row.
            if let otherwise = arg?["otherwise"]?.string, !otherwise.isEmpty, otherwise != "chooseSelection" {
                runCommand(otherwise, nil, from: component, host: host, origin: origin, handled: handled)
            } else if let shown = providedList(named: list), let id = shown.rows.first?["id"]?.string {
                chooseRow(id, inList: shown.list.id, origin: origin)
            }
        case "chooseRow":
            guard let list = arg?["list"]?.string, let id = arg?["id"]?.string else { return }
            chooseRow(id, inList: list, action: arg?["action"]?.string, origin: origin)
        case "listKey":
            guard let list = arg?["list"]?.string, let key = arg?["key"]?.string,
                  let shown = providedList(named: list) else { return }
            // A row can opt into a key (e.g. Tab completion). Only its own provider
            // receives the row. Without an opt-in keep the original list handler.
            let selected = browser.listSelection[shown.list.id]
            let matches = shown.rows.filter { $0["keys"]?.array?.contains(AnyJSON(key)) == true }
            let item = matches.first { $0["id"]?.string == selected }
                ?? (shown.provider.merge?.bestKeys?.contains(key) == true ? matches.first : nil)
            let owner = item?["_source"]?.string.flatMap { layoutStore.definition(for: $0) } ?? shown.provider
            guard let action = owner.onKey else { return }
            let name = LayoutDocument.instanceName(owner.type, shown.list.id)
            perform(action, in: name, host: name, origin: origin, event: AnyJSON(key), keyItem: item.map(Contributions.payload))
        case "submitAddress":
            let address = browser.address
            let text = arg?.string ?? address.shown
            let inPanel = address.owner.map { !panelsOpening($0).isEmpty } ?? false
            // Close the field and its list while we still know which panel owns them.
            finishAddress(focusPage: false)
            if address.mode == .newPage {
                _ = browser.openNewPage(from: text)
            } else {
                _ = browser.navigateAddress(text, openSearchInNewPage: inPanel)
            }
            browser.focusActivePage()
        case "endAddress":
            finishAddress(focusPage: true)
        case "blurAddress":
            if component == browser.address.owner { blurAddress() }
        case "find" where arg == nil && !layoutStore.nodes(withRole: "find").isEmpty:
            for field in layoutStore.nodes(withRole: "find") where !panelsOpening(field.name).isEmpty {
                perform(PieceAction(kind: .open, target: field.name), in: field.name, host: field.name, origin: origin, event: nil)
            }
            FocusKeyBuffer.start(in: windowReference.window)
            browser.focusFind()
        default:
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

    // MARK: Provided lists

    /// A field's linked list, like its suggestions, opens once something is typed, and closes when it's
    /// cleared, unless a panel the field itself sits in opens with it (like an Arc-style centered prompt).
    private func openLinked(by fields: [LayoutNode], typed text: String) {
        runtime.cancelListKeys()
        let typed = !text.trimmingCharacters(in: .whitespaces).isEmpty
        for field in fields {
            guard let linked = layoutStore.document.linkedList(for: field)?.id else { continue }
            browser.selectListRow(linked, nil)
            if !typed {
                let ancestors = Set(layoutStore.document.ancestors(of: field.id).map(\.id))
                if panelsOpening(linked).contains(where: { ancestors.contains($0.id) }) { continue }
            }
            perform(PieceAction(kind: typed ? .open : .close, target: linked), in: field.name, host: field.name,
                    origin: .userAction, event: nil)
        }
    }

    /// The first list matching `name` (by node id or list name) showing rows, else the first matching, with its provider.
    private func providedList(named name: String) -> (list: LayoutNode, provider: ComponentDefinition, rows: [AnyJSON])? {
        let rows = providedRows
        let lists = LayoutStore.providedLists(in: layoutStore.document, components: layoutStore.userComponents)
            .filter { $0.list.id == name || $0.list.name == name }
        guard let shown = lists.first(where: { !(rows[$0.list.id] ?? []).isEmpty }) ?? lists.first else { return nil }
        return (shown.list, shown.provider, rows[shown.list.id] ?? [])
    }

    /// Moves the highlighted row of the list `name` by `by`, wrapping cleanly through no row, and opens it.
    /// Stores the highlighted row's `id` keyed by `shown.list.id` so async provider re-ranks never pick a stale row.
    private func moveSelection(in name: String, by: Int, host: String) {
        guard let shown = providedList(named: name), by != 0 else { return }
        perform(PieceAction(kind: .open, target: name), in: host, host: host, origin: .userKey, event: nil)
        let count = shown.rows.count
        guard count > 0 else { return }
        let currentID = browser.listSelection[shown.list.id]
        let current = currentID.flatMap { id in shown.rows.firstIndex { $0["id"]?.string == id } } ?? -1
        let next: Int
        if by > 0 {
            let candidate = current + by
            next = candidate >= count ? -1 : candidate
        } else {
            let candidate = current == -1 ? count - 1 : current + by
            next = candidate < 0 ? -1 : candidate
        }
        let targetID = next >= 0 && next < count ? shown.rows[next]["id"]?.string : nil
        browser.selectListRow(shown.list.id, targetID)
        // Tell the provider which row the arrow keys are on now, or that they're on none.
        let target = targetID.flatMap { id in shown.rows.first { $0["id"]?.string == id } } ?? .null
        let owner = target["_source"]?.string.flatMap { layoutStore.definition(for: $0) }
        let previous = shown.rows.first { $0["id"]?.string == currentID }?["_source"]?.string
        if let previous, previous != owner?.type, let action = layoutStore.definition(for: previous)?.onHighlight {
            let name = LayoutDocument.instanceName(previous, shown.list.id)
            perform(action, in: name, host: name, origin: .userKey, event: .null)
        }
        if let owner, let action = owner.onHighlight {
            let name = LayoutDocument.instanceName(owner.type, shown.list.id)
            perform(action, in: name, host: name, origin: .userKey, event: Contributions.payload(target))
        }
    }

    /// Each live instance receives its own state and bound inputs.
    private func dispatchEvent(_ event: String, _ payload: AnyJSON) {
        if event != "serviceChanged" && browser.activeProfileID == profileStore.activeProfileID {
            AddonRuntime.shared.pageEvent(event, payload: payload, windowID: browser.eventWindowID)
        }
        let lists = LayoutStore.providedLists(in: layoutStore.document, components: layoutStore.userComponents)
        for definition in layoutStore.activeComponents {
            guard let action = definition.on[event] else { continue }
            if event == "serviceChanged" {
                guard let name = payload["contract"]?.string, let range = definition.services[name],
                      let spec = services.publicContract(name), AddonSemver(spec.version)?.satisfies(range) == true,
                      spec.section.map({ definition.uses.contains($0) }) ?? true else { continue }
            }
            if definition.provider != nil {
                for (list, host) in lists where !list.listSettings.disabledProviders.contains(definition.type)
                    && Contributions.sources(for: host, in: layoutStore.userComponents).contains(where: { $0.type == definition.type }) {
                    let name = LayoutDocument.instanceName(definition.type, list.id)
                    perform(action, in: name, host: name, origin: .lifecycle, event: payload)
                }
            } else {
                perform(action, in: definition.type, host: definition.type, origin: .lifecycle, event: payload)
            }
        }
    }

    /// Picks the highlighted row of the list `name`. Returns false when no row is currently highlighted.
    private func chooseSelection(in name: String, origin: ActionOrigin) -> Bool {
        guard let shown = providedList(named: name),
              let id = browser.listSelection[shown.list.id],
              shown.rows.contains(where: { $0["id"]?.string == id }) else { return false }
        chooseRow(id, inList: shown.list.id, origin: origin)
        return true
    }

    /// Runs a provider's `select` for one of the rows it gave a list. When triggered by an item's
    /// declarative action or dismiss button, passes `row["action"]`.
    private func chooseRow(_ id: String, inList listID: String, action actionID: String? = nil, origin: ActionOrigin) {
        guard let shown = LayoutStore.providedLists(in: layoutStore.document, components: layoutStore.userComponents)
                .first(where: { $0.list.id == listID }),
              let data = providedRows[listID]?.first(where: { $0["id"]?.string == id }),
              let source = data["_source"]?.string,
              let owner = Contributions.sources(for: shown.provider, in: layoutStore.userComponents).first(where: { $0.type == source }),
              let action = owner.onSelect,
              case .object(var row) = Contributions.payload(data) else { return }
        if let actionID { row["action"] = AnyJSON(actionID) }
        let name = LayoutDocument.instanceName(owner.type, shown.list.id)
        perform(action, in: name, host: name, origin: origin, event: .object(row))
    }

    // MARK: Address & Inputs

    /// Starts typing an address, opening the panels around the address fields.
    private func beginAddress(_ mode: AddressEditing.Mode, text: String, sender: String = "") {
        runtime.cancelListKeys()
        let fields = layoutStore.nodes(withRole: "address")
        guard let field = fields.first(where: { $0.name == sender })
                ?? fields.first(where: { $0.name == browser.address.owner })
                ?? fields.first(where: { panelsOpening($0.name).isEmpty }) ?? fields.first else { return }
        if browser.address.isEditing && browser.address.owner != field.name { finishAddress(focusPage: false) }
        FocusKeyBuffer.start(in: windowReference.window)
        browser.beginAddress(mode, text: text, owner: field.name, list: layoutStore.document.linkedList(for: field)?.id)
        browser.refreshHistoryEntries()
        if !panelsOpening(field.name).isEmpty {
            perform(PieceAction(kind: .open, target: field.name), in: field.name, host: field.name, origin: .userAction, event: nil)
        }
    }

    /// Stops typing an address: closes what the address fields opened, and the panels around them.
    private func finishAddress(focusPage: Bool) {
        runtime.cancelListKeys()
        FocusKeyBuffer.cancel()
        let owner = browser.address.owner
        browser.endAddress()
        for field in layoutStore.nodes(withRole: "address") where field.name == owner {
            if let linked = layoutStore.document.linkedList(for: field)?.id {
                perform(PieceAction(kind: .close, target: linked), in: field.name, host: field.name, origin: .userAction, event: nil)
            }
            if !panelsOpening(field.name).isEmpty {
                perform(PieceAction(kind: .close, target: field.name), in: field.name, host: field.name, origin: .userAction, event: nil)
            }
        }
        if focusPage { browser.focusActivePage() }
    }

    /// Runs `action` after a short delay once any in-progress mouse click ends, cleaning up if the app resigns
    /// active or times out so local monitors never leak when clicking outside Aria.
    private func afterMouseUp(delay: TimeInterval = 0.15, _ action: @escaping @MainActor () -> Void) {
        let schedule: @MainActor () -> Void = {
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                action()
            }
        }
        guard NSEvent.pressedMouseButtons & 1 != 0 else { schedule(); return }
        whenMouseUp(schedule)
    }

    /// An address field lost the keyboard. Editing stops once a click in progress, like one on a
    /// suggestion, has finished, unless editing started again meanwhile.
    private func blurAddress() {
        let focus = browser.address.focus
        afterMouseUp {
            guard browser.address.isEditing, browser.address.focus == focus else { return }
            finishAddress(focusPage: false)
        }
    }

    /// A named input field lost the keyboard: close its linked panel once any click in progress finishes.
    private func blurInput(_ name: String) {
        runtime.cancelListKeys()
        let snapshot = browser.inputValue(name)
        afterMouseUp {
            guard browser.inputValue(name) == snapshot else { return }
            for field in layoutStore.nodes(withRole: "input") where field.props?["input"]?.string == name {
                guard let linked = layoutStore.document.linkedList(for: field)?.id else { continue }
                let ancestors = Set(layoutStore.document.ancestors(of: field.id).map(\.id))
                if panelsOpening(linked).contains(where: { ancestors.contains($0.id) }) { continue }
                perform(PieceAction(kind: .close, target: linked), in: field.name, host: field.name,
                        origin: .userAction, event: nil)
            }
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

    private func layoutEnvironment(isPreview: Bool, rows: [ListSource: [AnyJSON]],
                                   provided: [String: [AnyJSON]], input: RenderInput) -> LayoutEnvironment {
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
            webView: { pageIDString, radius in
                AnyView(embeddedWebView(pageIDString: pageIDString, cornerRadius: radius))
            },
            arrangements: runtime.arrangements,
            accent: .accentColor,
            listItems: rows,
            providedItems: provided
        )
    }

    /// What only Aria can draw.
    @ViewBuilder
    private func builtInView(_ type: String) -> some View {
        if type == LayoutDocument.trafficLightsType {
            TrafficLightControls(window: windowReference.window)
        }
    }

    /// Imperative preview pieces never claim or reparent a live page.
    @ViewBuilder
    private func embeddedWebView(pageIDString: String?, cornerRadius: CGFloat) -> some View {
        let id = pageIDString.flatMap(UUID.init(uuidString:)) ?? browser.focusedPageID
        if let page = browser.openWebPages.first(where: { $0.id == id }) {
            PagePreview(page: page).clipShape(RoundedRectangle(cornerRadius: cornerRadius)).id(page.id)
        }
    }

    @ViewBuilder
    private func containerBackground(_ style: String, radius: CGFloat, corners: String, isPreview: Bool) -> some View {
        if style == "solid" {
            ComponentShape(radius: radius, corners: corners).fill(Color(nsColor: .windowBackgroundColor))
        } else {
            // The editor's scaled preview avoids AppKit-backed glass.
            BrowserChromeBackground(
                bezelStyle: browser.bezelStyle,
                cornerRadius: radius,
                maskedCorners: Self.cornerMask(corners),
                effect: isPreview ? .material : .liquidGlass(style: .regular,
                                                             tintColor: NSColor.black.withAlphaComponent(0.06))
            )
        }
    }

    private static func cornerMask(_ corners: String) -> CACornerMask {
        switch corners {
        case "left": [.layerMinXMinYCorner, .layerMinXMaxYCorner]
        case "right": [.layerMaxXMinYCorner, .layerMaxXMaxYCorner]
        case "top": [.layerMinXMaxYCorner, .layerMaxXMaxYCorner]
        case "bottom": [.layerMinXMinYCorner, .layerMaxXMinYCorner]
        default: .all
        }
    }

    /// Opens components whose hover area or open view the pointer is over. They close a
    /// moment after it leaves, so crossing a gap doesn't close them. Hover areas on the edge
    /// of the content reach the window's edge, so flinging the pointer there opens them.
    private func trackPointer(_ point: CGPoint?, frames: WindowFrames, bounds: CGRect, size: CGSize) {
        var inside = Set<String>()
        var over = Set<String>()
        if let point {
            let document = layoutStore.document
            for node in document.allNodes {
                guard var rect = frames.frames[node.id] else { continue }
                switch node.role {
                case .hover:
                    if rect.minX <= bounds.minX + 0.5 { rect = CGRect(x: 0, y: rect.minY, width: rect.maxX, height: rect.height) }
                    if rect.maxX >= bounds.maxX - 0.5 { rect.size.width = size.width - rect.minX }
                    if rect.minY <= bounds.minY + 0.5 { rect = CGRect(x: rect.minX, y: 0, width: rect.width, height: rect.maxY) }
                    if rect.maxY >= bounds.maxY - 0.5 { rect.size.height = size.height - rect.minY }
                    if rect.contains(point), document.triggerIsEnabled(node) { inside.insert(node.type) }
                // A closed component still has a frame, but the pointer can't be inside it.
                case .view:
                    guard rect.contains(point) else { continue }
                    let name = node.name
                    if node.isPanel, node.settings.closeAfter != nil, isOpen(name) { over.insert(name) }
                    if layoutStore.definition(for: name)?.activator(.hover) != nil, isOpen(name) {
                        inside.insert(name)
                    }
                default:
                    break
                }
            }
        }
        if over != pointerOverPanels { pointerOverPanels = over }
        let timers = panelTimers
        for name in inside {
            timers.pendingHoverClose.removeValue(forKey: name)?.cancel()
            if !hovered.contains(name) { hovered.insert(name) }
        }
        for name in hovered.subtracting(inside) where timers.pendingHoverClose[name] == nil {
            let delay = layoutStore.definition(for: name)?.activator(.hover)?.closeDelay ?? 0.1
            let work = DispatchWorkItem {
                timers.pendingHoverClose[name] = nil
                hovered.remove(name)
            }
            timers.pendingHoverClose[name] = work
            DispatchQueue.main.asyncAfter(deadline: .now() + min(3600, max(0, delay)), execute: work)
        }
    }

    private func forceClose(_ name: String) {
        runtime.close(name)
        panelTimers.pendingAutoClose.removeValue(forKey: name)?.cancel()
        panelTimers.pendingHoverClose.removeValue(forKey: name)?.cancel()
        hovered.remove(name)
    }

    private func clearHover() {
        panelTimers.pendingHoverClose.values.forEach { $0.cancel() }
        panelTimers.pendingHoverClose.removeAll()
        hovered = []
    }

    private static func rectsApproximatelyEqual(_ lhs: [CGRect], _ rhs: [CGRect]) -> Bool {
        guard lhs.count == rhs.count else { return false }
        for (a, b) in zip(lhs, rhs) {
            if abs(a.origin.x - b.origin.x) > 0.5
                || abs(a.origin.y - b.origin.y) > 0.5
                || abs(a.size.width - b.size.width) > 0.5
                || abs(a.size.height - b.size.height) > 0.5 {
                return false
            }
        }
        return true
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

/// Only the native view can display the image. No pixels cross the add-on bridge.
private struct PagePreview: View {
    @ObservedObject var page: BrowserPage
    @State private var image: NSImage?
    var body: some View {
        ZStack {
            Color(nsColor: .controlBackgroundColor)
            if let image { Image(nsImage: image).resizable().scaledToFit() }
            else { Text(page.displayTitle).lineLimit(1) }
        }
        .task(id: page.isLoading) {
            guard !page.isLoading, !page.webView.bounds.isEmpty else { return }
            let config = WKSnapshotConfiguration()
            config.snapshotWidth = 480
            let captured = try? await page.webView.takeSnapshot(configuration: config)
            if !Task.isCancelled { image = captured }
        }
    }
}
