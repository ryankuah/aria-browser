import SwiftUI

/// The layout editor's undo and redo, per profile, kept across Settings section switches and tab changes.
/// Each step is a whole editor document: the window layout with the page content layout in its WebView.
@MainActor
final class LayoutEditorHistory: ObservableObject {
    static let shared = LayoutEditorHistory()

    struct Entry {
        var undo: [LayoutDocument] = []
        var redo: [LayoutDocument] = []
    }

    /// The most steps kept each way.
    static let limit = 100

    @Published private var entries: [String: Entry] = [:]

    func entry(for profileID: String) -> Entry {
        entries[profileID] ?? Entry()
    }

    func update(_ entry: Entry, for profileID: String) {
        var entry = entry
        entry.undo = Array(entry.undo.suffix(Self.limit))
        entry.redo = Array(entry.redo.suffix(Self.limit))
        entries[profileID] = entry.undo.isEmpty && entry.redo.isEmpty ? nil : entry
    }

    func clear(for profileID: String) {
        entries.removeValue(forKey: profileID)
    }
}

/// The layout editor. Everything is placed freely: the WebView, the traffic lights,
/// components and panels in the window, and components inside panels. Double-clicking
/// a panel zooms in on it, so things can be placed inside it.
///
/// It edits one unified document: the window layout, with page overlay panels (such as the autofill list
/// and the video control) held directly in its WebView over an example page. Every change applies live
/// to `ui-config.json` and can be undone.
struct LayoutEditor: View {
    @ObservedObject var store: LayoutStore
    @ObservedObject private var services = AddonRuntime.shared
    let windowSize: CGSize
    /// The part of the window the layout can use.
    let contentBounds: CGRect
    let profile: BrowserProfile
    private var profileID: String { profile.id }
    @ObservedObject var history: LayoutEditorHistory
    /// The browser state component files render with.
    let state: RuntimeState
    let environment: LayoutEnvironment
    let windowBackground: AnyView
    let onOpenPasswords: () -> Void
    let onOpenGeneralSettings: () -> Void
    let onBackToSettings: (() -> Void)?

    /// Renders component files with the props being edited.
    @StateObject private var runtime = ComponentRuntime()
    @State private var draft: LayoutDocument
    /// The draft as of the last recorded step, which undo returns to.
    @State private var historyBase: LayoutDocument
    @State private var dragRevision: UInt64?
    @State private var lastUndoPushTime: Date = .distantPast
    @State private var lastPaste: (id: String, changeCount: Int)?
    @State private var showsStyles = false
    @State private var libraryTab = ComponentGroup.generic
    /// The editor's download items show a finished download, with its buttons, instead of one in progress.
    @State private var showsFinishedDownload = false
    /// Lists the editor shows with no items, so their empty state can be seen and edited.
    @State private var emptyListExamples: Set<String> = []
    /// Frames and what's hidden, worked out once per change rather than for every lookup while dragging.
    @State private var cache = EditorCache()
    @State private var previewZoomIn = true
    @State private var selection: String?
    /// A panel is selected as a whole, rather than one of its parts.
    @State private var isPanelGroupSelected = false
    /// Only rows explicitly expanded during this editing session show their children.
    @State private var expandedLayers: Set<String> = []
    /// Layers taken off the canvas while editing, with everything they hold. Only the editor
    /// hides them: nothing is saved, and they show again when the editor closes.
    @State private var hiddenLayers: Set<String> = []
    /// On-demand views kept open with the eye even as the selection changes.
    @State private var shownLayers: Set<String> = []
    /// What the inspector shows when nothing placed is selected, by name.
    @State private var component: String?
    /// The panel being edited, zoomed in to fill the canvas. Nil edits the window.
    @State private var focus: String?
    @State private var interaction: Interaction?
    @State private var target: DropTarget?
    @State private var pointer: CGPoint?
    @State private var regions: [EditorRegion: CGRect] = [:]
    @State private var saveError: String?
    @State private var lastTap: (id: String?, time: Date)?

    init(store: LayoutStore, windowSize: CGSize, contentBounds: CGRect, profile: BrowserProfile,
         history: LayoutEditorHistory, state: RuntimeState,
         environment: LayoutEnvironment, windowBackground: AnyView,
         onOpenPasswords: @escaping () -> Void,
         onOpenGeneralSettings: @escaping () -> Void,
         onBackToSettings: (() -> Void)?) {
        self.store = store
        self.windowSize = windowSize
        self.contentBounds = contentBounds
        self.profile = profile
        self.history = history
        self.state = state
        self.environment = environment
        self.windowBackground = windowBackground
        self.onOpenPasswords = onOpenPasswords
        self.onOpenGeneralSettings = onOpenGeneralSettings
        self.onBackToSettings = onBackToSettings
        let initial = store.document
        _draft = State(initialValue: initial)
        _historyBase = State(initialValue: initial)
    }

    // MARK: Page overlays inside WebView

    /// The WebView and everything in it: the page panels, their lists, rows and parts.
    private var pageContentIDs: Set<String> {
        Set(draft.webViews.flatMap(\.flattened).map(\.id))
    }

    private func isWebView(_ node: LayoutNode) -> Bool {
        node.type == LayoutDocument.webViewType
    }

    /// An anchored overlay panel inside the WebView.
    private func isPagePanel(_ node: LayoutNode) -> Bool {
        node.isPanel && draft.parent(of: node.id).map(isWebView) == true
    }

    /// Whether a node sits inside the WebView's page overlay tree.
    private func isInPage(_ node: LayoutNode) -> Bool {
        !isWebView(node) && pageContentIDs.contains(node.id)
    }

    /// Double-clicking zooms in on it: a panel, list, row or section, or the WebView to reach page overlays.
    private func canEditInside(_ node: LayoutNode) -> Bool {
        if isWebView(node) { return !node.children.isEmpty }
        return node.holdsChildren
    }

    private func registeredAnchorInfo(for anchor: PanelSettings.PageAnchor) -> AddonPageAnchor? {
        AddonRuntime.shared.registeredAnchors.first { $0.id == anchor.rawValue }
    }

    private func availablePageAnchors() -> [AddonPageAnchor] {
        var byID: [String: AddonPageAnchor] = [
            "page": AddonPageAnchor(
                id: "page",
                title: "Page Overlay",
                icon: "rectangle.on.rectangle",
                summary: "Pinned over web pages inside the WebView.",
                addonName: "Kernel"
            ),
            "field": AddonPageAnchor(
                id: "field",
                title: "Autofill",
                icon: "key",
                summary: "It hangs under the field being typed in. Double-click a row to move its parts.",
                addonName: "AutofillDetector"
            ),
            "video": AddonPageAnchor(
                id: "video",
                title: "Video Control",
                icon: "play.rectangle",
                summary: "It keeps to the video’s nearest corner. Double-click a row to move its parts.",
                addonName: "VideoDetector"
            ),
        ]
        for anchor in AddonRuntime.shared.registeredAnchors {
            byID[anchor.id] = anchor
        }
        return byID.values.sorted { lhs, rhs in
            let order = ["field", "video", "page"]
            let li = order.firstIndex(of: lhs.id) ?? Int.max
            let ri = order.firstIndex(of: rhs.id) ?? Int.max
            return li != ri ? li < ri : lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending
        }
    }

    private func pagePanelTitle(_ node: LayoutNode) -> String {
        if !node.settings.title.isEmpty && node.settings.title != "Panel" { return node.settings.title }
        let anchor = PageContentLayout.anchor(of: node)
        if let registered = registeredAnchorInfo(for: anchor) { return registered.title }
        switch anchor {
        case .field: return "Autofill"
        case .video: return "Video Control"
        case .page: return "Page Overlay"
        default: return anchor.rawValue.capitalized
        }
    }

    private func pagePanelIcon(_ node: LayoutNode) -> String {
        let anchor = PageContentLayout.anchor(of: node)
        if let registered = registeredAnchorInfo(for: anchor) { return registered.icon }
        switch anchor {
        case .field: return "key"
        case .video: return "play.rectangle"
        case .page: return "rectangle.on.rectangle"
        default: return "rectangle.on.rectangle"
        }
    }

    private var editorContent: some View {
        VStack(spacing: 0) {
            topBar
            if let notice = store.layoutNotice {
                Divider()
                HStack(spacing: 10) {
                    Image(systemName: "info.circle.fill")
                        .foregroundStyle(.blue)
                    Text(notice)
                        .font(.caption)
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                    Spacer()
                    Button("Open Folder") { NSWorkspace.shared.open(store.directory) }
                        .controlSize(.small)
                    Button("Dismiss") { store.layoutNotice = nil }
                        .controlSize(.small)
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 8)
                .background(Color.blue.opacity(0.1))
            }
            if store.hasConfigReadError {
                Divider()
                HStack(spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Text(store.fileError ?? "ui-config.json couldn’t be read. Saving is blocked until you fix it or back it up and replace it.")
                        .font(.caption)
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                    Spacer()
                    Button("Open Folder") {
                        NSWorkspace.shared.open(store.directory)
                    }
                    .controlSize(.small)
                    Button("Back Up & Replace") {
                        apply(allowOverwriteAfterBackup: true)
                    }
                    .controlSize(.small)
                    .buttonStyle(.borderedProminent)
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 8)
                .background(Color.orange.opacity(0.12))
            }
            Divider()
            HStack(spacing: 0) {
                canvasArea
                Divider()
                VStack(spacing: 0) {
                    if selection != nil || component != nil {
                        inspector
                    } else {
                        Text("Select something in the window or in Layers to change it.")
                            .font(.callout).foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(16)
                        Spacer(minLength: 0)
                    }
                    if let message = saveError ?? store.fileError ?? runtime.errors["engine"] {
                        Divider()
                        Label(message, systemImage: "exclamationmark.triangle")
                            .font(.caption).foregroundStyle(.orange).padding(8)
                    }
                }
                .frame(width: 280)
            }
        }
    }

    var body: some View {
        HStack(spacing: 0) {
            if let onBackToSettings {
                VStack(alignment: .leading, spacing: 0) {
                    Button(action: onBackToSettings) {
                        Label("Back to Settings", systemImage: "chevron.left")
                            .font(.callout.weight(.semibold))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(14)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    Divider()
                    layersColumn
                }
                .frame(width: BrowserSettingsPage.sidebarWidth)
                .background(Color(nsColor: .underPageBackgroundColor))
                Divider()
            }
            editorContent
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .background(LayoutEditorShortcuts(handle: handleShortcut))
        .sheet(isPresented: $showsStyles) {
            BrowserOnboardingView(
                profile: profile,
                isSwitchingExisting: true,
                catalog: AddonCatalogStore.shared.catalog,
                styles: store.styles,
                initialFeatures: Set(store.currentFeatures),
                initialStyleID: store.currentStyleID,
                onApply: applySetup,
                onStartBlank: {},
                onDismiss: { showsStyles = false }
            )
                .frame(minWidth: 680, idealWidth: 760, minHeight: 500, idealHeight: 540)
        }
        .coordinateSpace(name: EditorRegion.space)
        .onPreferenceChange(EditorRegionFrames.self) { regions = $0 }
        .simultaneousGesture(editorGesture)
        .overlay(alignment: .topLeading) { dragChip }
        .task(id: renderInput) { [input = renderInput] in await runtime.update(input) }
        .onChange(of: draft) { _, _ in
            if interaction == nil { recordDraftChange(coalesce: true) }
            // Something removed, or replaced by a preset, can't stay selected or zoomed into.
            if let focus, draft.node(focus).map(canEditInside) != true { self.focus = nil }
            if let selection, draft.node(selection) == nil { select(nil) }
        }
        .onDisappear { store.flushPendingSave() }
        .onChange(of: store.directory) { _, _ in
            loadFromStore()
            resetLayerState()
            focus = nil
            select(nil)
            saveError = nil
        }
        .onChange(of: store.document) { _, _ in reloadIfChangedElsewhere() }
    }

    /// Replaces the draft with what's saved, without recording an undo step.
    private func loadFromStore() {
        let saved = store.document
        historyBase = saved
        draft = saved
    }

    /// Another window, a layout style or a reset changed what's saved: show that instead.
    private func reloadIfChangedElsewhere() {
        guard interaction == nil else { return }
        guard draft != store.document else { return }
        loadFromStore()
        saveError = nil
    }

    private var renderInput: RenderInput {
        let key = EditorCache.RenderInputKey(
            draft: draft,
            sourcesRevision: store.sourcesRevision,
            state: state,
            showsFinishedDownload: showsFinishedDownload,
            focus: focus,
            selection: selection
        )
        if let cached = cache.renderInput, cache.renderInputKey == key { return cached }
        var input = RenderInput(sources: LayoutStore.renderSources(store.sources, in: draft, components: store.userComponents),
                                props: LayoutStore.renderProps(in: draft, components: store.userComponents),
                                state: previewState)
        input.addArrangements(in: draft, hidden: hiddenViews, components: store.userComponents, bounds: contentBounds) { natural($0) }
        // Components inside items show the example row the editor draws.
        let finished = showsFinishedDownload
        let components = store.userComponents
        LayoutStore.addRows(to: &input, sources: store.sources, in: draft, components: components) { list in
            let provider = list.listSettings.provider.flatMap { name in components.first { $0.type == name }?.provider }
            return list.children.filter(\.isItem).map {
                ListSamples.item(list.listSettings.source, kind: $0.itemSettings.kind, finished: finished, provider: provider)
            }
        }
        cache.renderInputKey = key
        cache.renderInput = input
        return input
    }

    /// Examples belong to this editor's renderer. Driven by components' declared `preview` rules.
    private var previewState: RuntimeState {
        var preview = state
        let rules = activePreviewRules
        guard !rules.isEmpty else { return preview }
        for rule in rules {
            if let overrides = rule.state {
                for (section, patch) in overrides {
                    if case .object(let patchObj) = patch {
                        var current = preview.sections[section]?.object ?? [:]
                        for (k, v) in patchObj { current[k] = v }
                        preview.sections[section] = .object(current)
                    } else {
                        preview.sections[section] = patch
                    }
                }
            }
            if rule.kind == "zoom" {
                var page = preview.sections["page"]?.object ?? [:]
                let percent: AnyJSON = previewZoomIn ? "110%" : "90%"
                page["zoom"] = previewZoomIn ? 1.1 : 0.9
                page["zoomText"] = percent
                page["zoomFlash"] = percent
                preview.sections["page"] = .object(page)
            }
        }
        return preview
    }

    private var activePreviewRules: [ComponentPreviewRule] {
        guard let selection, let node = draft.node(selection) else { return [] }
        return node.flattened.flatMap { sub -> [ComponentPreviewRule] in
            guard sub.role == .view, !LayoutDocument.builtInTypes.contains(sub.type),
                  let def = store.userComponents.first(where: { $0.type == sub.type }) else { return [] }
            return def.matchingPreviews(props: draft.values(for: sub))
        }
    }

    private var isPreviewingZoom: Bool {
        activePreviewRules.contains { $0.kind == "zoom" }
    }

    // MARK: Top bar

    private var topBar: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Layout Editor").font(.headline)
                Text("Place the WebView, panels and components anywhere in the window.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Menu {
                let routes = BehaviorGraph(store.activeComponents, routing: draft.routing).choices
                ForEach(routes.keys.sorted(), id: \.self) { key in
                    Picker(key, selection: Binding(get: { draft.routing[key] ?? "" }, set: { owner in
                        draft.routing[key] = owner.isEmpty ? nil : owner
                    })) {
                        Text("Automatic").tag("")
                        Text("Use browser default").tag("$native")
                        ForEach(routes[key] ?? [], id: \.self) { owner in Text(owner).tag(owner) }
                    }
                }
                if routes.isEmpty { Text("No active behavior providers") }
                Divider()
                Menu("Service contracts") {
                    ForEach(services.publicCapabilities.keys.sorted(), id: \.self) { name in
                        if let spec = services.publicContract(name) {
                            Menu(name + "@" + spec.version) {
                                let provider = services.activeProviders[name] ?? "Unavailable"
                                Text(provider == ServiceContract.native ? "Aria" : provider)
                                ForEach(spec.actions, id: \.self) { Text($0) }
                                if spec.metadata { Text("Record metadata") }
                                ForEach(spec.hooks, id: \.self) { Text("Hook · " + $0) }
                                ForEach(spec.contributions, id: \.self) { Text("Area · " + $0) }
                            }
                        }
                    }
                }
            } label: { Label("Behavior", systemImage: "arrow.triangle.branch") }
            .fixedSize()
            let steps = history.entry(for: profileID)
            ControlGroup {
                Button { undo() } label: { Label("Undo", systemImage: "arrow.uturn.backward") }
                    .disabled(steps.undo.isEmpty && draft == historyBase)
                    .help("Undo (⌘Z)")
                Button { redo() } label: { Label("Redo", systemImage: "arrow.uturn.forward") }
                    .disabled(steps.redo.isEmpty)
                    .help("Redo (⇧⌘Z)")
            }
            .fixedSize()
            Button("Features & Layout…") { showsStyles = true }
            Menu {
                Button("Start From Empty") {
                    draft.root = []
                    focus = nil
                    select(nil)
                }
                Divider()
                Button("Open Add-ons Folder") { NSWorkspace.shared.open(store.addonsURL) }
                Button("Reload Add-ons") {
                    store.reloadConfigIfErrored()
                    store.reloadComponents()
                }
                if !store.componentErrors.isEmpty {
                    Menu("\(store.componentErrors.count) not loaded") {
                        ForEach(store.componentErrors.sorted(by: { $0.key < $1.key }), id: \.key) { file, error in
                            Button("\(file): \(error)") { NSWorkspace.shared.open(store.addonsURL.appendingPathComponent(file)) }
                        }
                    }
                }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .accessibilityLabel("Layout options")
            .fixedSize()
            // Esc clears the selection first, then zooms out of a panel.
            Button("") {
                if let selection, selection != focus { select(nil) }
                else if let focus { zoom(to: draft.parent(of: focus)?.id); select(focus) }
                else { select(nil) }
            }
                .keyboardShortcut(.cancelAction).frame(width: 0).opacity(0)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
    }

    // MARK: Library and layers

    /// The palette's tabs. Component files and presets name theirs with `group`; any other name gets a tab after these.
    private enum ComponentGroup {
        static let generic = "Generic", other = "Other"
        static let order = [ComponentCatalogGroups.parts, ComponentCatalogGroups.list, generic, "Navigation", "Tabs",
                            "Bookmarks", "Find & zoom", "Downloads", "History", "Notifications", "Settings", "Window"]
    }

    private func group(of item: PlaceItem) -> String {
        if let preset = item.preset { return preset.group }
        switch item.type {
        case LayoutDocument.panelType: return ComponentGroup.generic
        case LayoutDocument.webViewType, LayoutDocument.trafficLightsType: return "Window"
        default: return definition(for: item.type)?.group ?? ComponentGroup.other
        }
    }

    private func showLibrary(_ group: String) {
        libraryTab = group
    }

    private var placeableItems: [PlaceItem] {
        // Inside a list only sections go: its items are fixed by what it shows. Inside an item go its
        // kind's parts and components; inside a section, components.
        if let focused = focus.flatMap(draft.node) {
            // The page panels and their lists are fixed; only their rows' parts change.
            let inPage = isWebView(focused) || isInPage(focused)
            if inPage && !focused.isItem { return [] }
            if focused.isList { return [PlaceItem(type: LayoutDocument.sectionType, role: .view)] }
            if focused.isItem, let list = draft.parent(of: focused.id) {
                return list.listSettings.source.parts(for: focused.itemSettings.kind, provider: provider(of: list)).map { PlaceItem(type: $0, role: .view) }
                    + (inPage ? [] : componentItems(hoverAreas: false))
            }
            if focused.isSection { return componentItems(hoverAreas: false) }
        }
        var items = [PlaceItem(type: LayoutDocument.panelType, role: .view)]
            + (ComponentCatalog.listPresets.filter { $0.source?.isPageContent != true }
                + ComponentCatalog.providerPresets(store.userComponents))
                .map { PlaceItem(type: LayoutDocument.listType, role: .view, preset: $0) }
        items.append(.init(type: LayoutDocument.webViewType, role: .view))
        if draft.trafficLights == nil { items.append(.init(type: LayoutDocument.trafficLightsType, role: .view)) }
        return items + componentItems(hoverAreas: focus == nil)
    }

    /// Component files, and their presets, that can be placed at the level being edited.
    private func componentItems(hoverAreas: Bool) -> [PlaceItem] {
        var items: [PlaceItem] = []
        for definition in store.userComponents {
            if let parent = focus.flatMap(draft.node), parent.isItem || parent.isSection,
               definition.blueprint != nil || definition.application != nil { continue }
            if definition.blueprint != nil { items.append(.init(type: definition.type, role: .view)) }
            for role in definition.placeableRoles where role != .hover || hoverAreas {
                items.append(.init(type: definition.type, role: role))
            }
            if definition.instanced {
                for preset in definition.presets {
                    items.append(.init(type: definition.type, role: .view, preset: preset))
                }
            }
        }
        return items
    }

    @State private var libraryQuery = ""
    @State private var byPackage = true

    private var componentStrip: some View {
        let filtered = placeableItems.filter { entry in
            let type = entry.preset?.props["provider"]?.string ?? entry.type
            let text = [type, entry.preset?.title ?? "", definition(for: type)?.title ?? "", definition(for: type)?.package ?? "", group(of: entry)].joined(separator: " ")
            return libraryQuery.isEmpty || text.localizedCaseInsensitiveContains(libraryQuery)
        }
        let items = Dictionary(grouping: filtered) { item in
            let type = item.preset?.props["provider"]?.string ?? item.type
            if byPackage, let name = definition(for: type)?.package { return name }
            return group(of: item)
        }
        let named = Set(items.keys).subtracting(ComponentGroup.order + [ComponentGroup.other]).sorted()
        let tabs = (ComponentGroup.order + named + [ComponentGroup.other])
            .filter { items[$0] != nil }
        let active = tabs.contains(libraryTab) ? libraryTab : tabs.first ?? ComponentGroup.generic
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                TextField("Search components", text: $libraryQuery).textFieldStyle(.roundedBorder).frame(maxWidth: 220)
                Picker("Group by", selection: $byPackage) {
                    Text("Add-on").tag(true)
                    Text("Category").tag(false)
                }.pickerStyle(.segmented).fixedSize()
            }
            ScrollView(.horizontal) {
                HStack(spacing: 12) {
                    ForEach(tabs, id: \.self) { tab in
                        Button(tab) { showLibrary(tab) }
                            .buttonStyle(.plain)
                            .font(.callout.weight(tab == active ? .semibold : .regular))
                            .foregroundStyle(tab == active ? Color.accentColor : .secondary)
                            .padding(.bottom, 4)
                            .overlay(alignment: .bottom) { if tab == active { Rectangle().fill(Color.accentColor).frame(height: 2) } }
                            .accessibilityAddTraits(tab == active ? .isSelected : [])
                    }
                }
            }
            .scrollIndicators(.hidden)
            if tabs.isEmpty {
                Text("Nothing else goes here. Double-click the autofill list or the video control to change its rows.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            FlowLayout(spacing: 6) {
                ForEach(items[active] ?? [], id: \.self) { item in
                    if let preset = item.preset {
                        chip(item, title: preset.title, icon: preset.icon, help: preset.summary)
                    } else if let definition = definition(for: item.type) {
                        chip(item, title: item.role == .hover ? "\(definition.title) hover area" : definition.title,
                             icon: item.role == .hover ? "cursorarrow.rays" : definition.icon, help: definition.summary)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func chip(_ item: PlaceItem, title: String, icon: String, help: String) -> some View {
        Label(title, systemImage: icon)
            .font(.callout)
            .padding(.horizontal, 10).padding(.vertical, 5)
            .background(Color.secondary.opacity(item.preset == nil && component == item.type && item.role == .view && selection == nil ? 0.25 : 0.12),
                        in: Capsule())
            .overlay { Capsule().strokeBorder(Color.secondary.opacity(0.2)) }
            .fixedSize()
            .help(help)
            .editorRegion(.item(item))
    }

    private var layersColumn: some View {
        let hidden = hiddenViews
        return ScrollView {
            VStack(alignment: .leading, spacing: 2) {
                Text("Layers").font(.headline).padding(.bottom, 6)
                if draft.root.isEmpty {
                    Text("Nothing placed yet.").font(.caption).foregroundStyle(.secondary)
                }
                ForEach(draft.root.reversed().filter { $0.triggerOwnerID == nil && layerHost(of: $0) == nil }) { node in
                    layerRows(node, depth: 0, hidden: hidden)
                }
            }
            .padding(14)
        }
    }

    private func layerRows(_ node: LayoutNode, depth: Int, hidden: Set<String>) -> AnyView {
        let isNested = draft.parent(of: node.id) != nil
        // A panel's row stands for it with its buttons and hover zones; the page panels have none.
        let hasParts = node.isPanel && !isPagePanel(node)
        let expanded = expandedLayers.contains(node.id)
        let dimmed = hidden.contains(node.id)
        return AnyView(VStack(alignment: .leading, spacing: 2) {
            layerLine(node.id, depth: depth, collapsible: node.isPanel || !node.children.isEmpty, dimmed: dimmed) {
                Button { reveal(node.id, panelGroup: hasParts) } label: {
                    row(icon: icon(of: node), title: title(of: node), selected: selection == node.id && (!hasParts || isPanelGroupSelected),
                        detail: node.layout.attach != nil ? "fills gap"
                            : (runtime.errors[node.name] ?? runtime.errors[node.type]) != nil ? "error"
                            : opensOnDemand(node) ? "opens" : nil)
                }
                .buttonStyle(.plain)
                .contextMenu {
                    if canEditInside(node) {
                        Button(isWebView(node) ? "Edit Page Controls" : node.isList ? "Edit Items"
                               : node.isItem ? "Edit Parts" : "Edit Contents") {
                            zoom(to: node.id); select(nil)
                        }
                        Divider()
                    }
                    Button(dimmed ? "Show in Editor" : "Hide in Editor") { toggleHidden(node.id) }
                    Divider()
                    if node.isStacked {
                        Button("Move Up") { draft.reorder(node.id, by: -1) }
                        Button("Move Down") { draft.reorder(node.id, by: 1) }
                    } else {
                        Button("Bring Forward") { draft.reorder(node.id, by: 1) }
                        Button("Send Backward") { draft.reorder(node.id, by: -1) }
                    }
                    if canMove(node) { moveMenu(node) }
                    if node.layout.attach != nil {
                        Button("Detach") {
                            if let rect = frame(of: node.id) { draft.update(node.id) { $0.layout.place(rect, in: contentBounds) } }
                        }
                    }
                    if canDelete(node) {
                        Divider()
                        Button("Delete", role: .destructive) { delete(node.id) }
                    }
                }
                .help(isNested ? "In \(draft.parent(of: node.id).map(panelTitle) ?? "a panel")" : "")
            }
            if expanded {
                if hasParts {
                    ForEach(draft.triggers(of: node).filter(draft.triggerIsEnabled)) { trigger in
                        layerLine(trigger.id, depth: depth + 1, collapsible: false, dimmed: hidden.contains(trigger.id)) {
                            Button { reveal(trigger.id) } label: {
                                row(icon: icon(of: trigger), title: trigger.role == .hover ? "Hover zone" : "Button",
                                    selected: selection == trigger.id)
                            }
                            .buttonStyle(.plain)
                            .contextMenu { if canMove(trigger) { moveMenu(trigger) } }
                        }
                    }
                    // The panel's own body. Its eye is the one on the panel's row.
                    layerLine(nil, depth: depth + 1, collapsible: false, dimmed: dimmed) {
                        Button { reveal(node.id) } label: {
                            row(icon: "rectangle", title: "Panel", selected: selection == node.id && !isPanelGroupSelected)
                        }
                        .buttonStyle(.plain)
                    }
                }
                // A list's rows read top to bottom, as they stack; elsewhere the frontmost comes first.
                ForEach(node.isList ? node.children : node.children.reversed()) { child in
                    let childDepth = depth + (hasParts ? 2 : 1)
                    if child.triggerOwnerID == nil {
                        layerRows(child, depth: childDepth, hidden: hidden)
                    } else if let owner = child.triggerOwnerID.flatMap(draft.node),
                              buttonPanel(of: owner)?.trigger.id == child.id, layerHost(of: owner)?.id == node.id {
                        layerRows(owner, depth: childDepth, hidden: hidden)
                    }
                }
            }
        })
    }

    /// One row in Layers: a chevron that folds what it holds, the row itself, and an eye that takes
    /// it off the canvas. `id` is nil for a row with no eye of its own.
    private func layerLine<Content: View>(_ id: String?, depth: Int, collapsible: Bool, dimmed: Bool,
                                          @ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: 2) {
            if collapsible, let id {
                let expanded = expandedLayers.contains(id)
                Button {
                    withAnimation(.easeInOut(duration: 0.15)) {
                        if expanded { expandedLayers.remove(id) } else { expandedLayers.insert(id) }
                    }
                } label: {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9, weight: .semibold))
                        .rotationEffect(.degrees(expanded ? 90 : 0))
                        .frame(width: 14, height: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help(expanded ? "Collapse" : "Expand")
                .accessibilityLabel(expanded ? "Collapse" : "Expand")
            } else {
                Color.clear.frame(width: 14, height: 1)
            }
            content()
                .opacity(dimmed ? 0.45 : 1)
            if let id {
                let hidden = dimmed
                Button { toggleHidden(id) } label: {
                    Image(systemName: hidden ? "eye.slash" : "eye")
                        .font(.system(size: 11))
                        .frame(width: 20, height: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(hidden ? AnyShapeStyle(.secondary) : AnyShapeStyle(.tertiary))
                .help(hidden ? "Show in the editor" : "Hide in the editor")
                .accessibilityLabel(hidden ? "Show in the editor" : "Hide in the editor")
            } else {
                Color.clear.frame(width: 20, height: 1)
            }
        }
        .padding(.leading, CGFloat(depth) * 14)
    }

    private func resetLayerState() {
        expandedLayers.removeAll()
        hiddenLayers.removeAll()
        shownLayers.removeAll()
    }

    /// The item each list shows alone in the editor: the one selected or edited, when one is. Otherwise a
    /// list shows one of each.
    private var soloItems: [String: String] {
        var result: [String: String] = [:]
        for node in path(to: selection) + path(to: focus) where node.isItem {
            if let list = draft.parent(of: node.id) { result[list.id] = node.id }
        }
        return result
    }

    private func path(to id: String?) -> [LayoutNode] {
        guard let id, let node = draft.node(id) else { return [] }
        return draft.ancestors(of: id) + [node]
    }

    private func opensOnDemand(_ node: LayoutNode) -> Bool {
        guard node.role == .view else { return false }
        if definition(for: node.name)?.application != nil { return false }
        return node.isPanel ? !node.settings.alwaysShowing : definition(for: node.name)?.alwaysOpen == false
    }

    private func toggleHidden(_ id: String) {
        if hiddenViews.contains(id) {
            let path = path(to: id)
            if path.contains(where: \.isStacked) && !path.contains(where: { hiddenLayers.contains($0.id) }) {
                // Hidden by the list's example: show it by switching the example.
                reveal(id)
            } else {
                hiddenLayers.subtract(path.map(\.id))
                shownLayers.formUnion(path.filter(opensOnDemand).map(\.id))
            }
            return
        }
        shownLayers.remove(id)
        hiddenLayers.insert(id)
        if path(to: focus).contains(where: { $0.id == id }) {
            zoom(to: draft.parent(of: id)?.id)
        }
        if path(to: selection).contains(where: { $0.id == id }) { select(nil) }
    }

    /// The panel holding a window-level popup's button, and that button.
    private func buttonPanel(of node: LayoutNode) -> (panel: LayoutNode, trigger: LayoutNode)? {
        guard node.isPanel, draft.parent(of: node.id) == nil,
              let trigger = draft.triggers(of: node).first(where: { $0.role == .button && draft.triggerIsEnabled($0) }),
              let panel = draft.parent(of: trigger.id), draft.host(of: panel.id)?.id != node.id else { return nil }
        return (panel, trigger)
    }

    /// The panel Layers lists a popup under: the one holding its button. One level only, so two popups
    /// whose buttons sit in each other can't hide both.
    private func layerHost(of node: LayoutNode) -> LayoutNode? {
        guard let panel = buttonPanel(of: node)?.panel,
              let root = draft.host(of: panel.id), buttonPanel(of: root) == nil else { return nil }
        return panel
    }

    private func row(icon: String, title: String, selected: Bool, detail: String? = nil) -> some View {
        HStack(spacing: 6) {
            Image(systemName: icon).frame(width: 16)
            Text(title).lineLimit(1)
            Spacer(minLength: 0)
            if let detail { Text(detail).font(.caption2).foregroundStyle(.secondary) }
        }
        .padding(.horizontal, 6).padding(.vertical, 4)
        .background(selected ? Color.accentColor.opacity(0.2) : .clear, in: RoundedRectangle(cornerRadius: 5))
        .contentShape(Rectangle())
    }

    private func title(of node: LayoutNode) -> String {
        if let ownerID = node.triggerOwnerID, let owner = draft.node(ownerID) {
            return title(of: owner) + (node.role == .button ? " button" : " hover zone")
        }
        if isPagePanel(node) { return pagePanelTitle(node) }
        if node.isPanel { return panelTitle(node) }
        if node.isItem, let list = draft.parent(of: node.id) {
            if let provider = provider(of: list) { return provider.title(of: node.itemSettings.kind) }
            return list.listSettings.source.title(of: node.itemSettings.kind)
        }
        if node.isSection { return node.sectionSettings.title }
        if node.isInstance, let custom = node.title?.trimmingCharacters(in: .whitespaces), !custom.isEmpty {
            return custom
        }
        let name = definition(for: node.name)?.title ?? definition(for: node.type)?.title ?? "Missing \(node.type)"
        return node.role == .hover ? "\(name) hover area" : name
    }

    private func panelTitle(_ node: LayoutNode) -> String {
        guard node.isPanel, !isPagePanel(node) else { return title(of: node) }
        let title = node.settings.title.trimmingCharacters(in: .whitespaces)
        return title.isEmpty ? "Panel" : title
    }

    private func icon(of node: LayoutNode) -> String {
        node.role == .hover ? "cursorarrow.rays" : definition(for: node.name)?.icon ?? "questionmark.square"
    }

    // MARK: Canvas

    private var canvasArea: some View {
        VStack(spacing: 12) {
            componentStrip
            windowCanvas
        }
        .padding(.horizontal, 20).padding(.top, 14).padding(.bottom, 12)
    }

    @ViewBuilder private var windowCanvas: some View {
        GeometryReader { proxy in
            let transform = canvasTransform(in: proxy.size)
            canvas(transform)
                .frame(width: transform.canvasSize.width, height: transform.canvasSize.height, alignment: .topLeading)
                .editorRegion(.canvas)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .contentShape(Rectangle())
        .editorRegion(.stage)
        HStack(spacing: 8) {
            breadcrumb
            Text(canvasHint).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            Spacer(minLength: 0)
        }
    }

    /// Where the canvas is: the window, or the panels around the one being edited.
    @ViewBuilder private var breadcrumb: some View {
        if let focus {
            HStack(spacing: 4) {
                Button("Window") { zoom(to: nil); select(draft.host(of: focus)?.id) }
                    .buttonStyle(.link)
                ForEach(draft.ancestors(of: focus) + [draft.node(focus)].compactMap { $0 }) { panel in
                    Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.secondary)
                    if panel.id == focus {
                        Text(panelTitle(panel)).font(.callout.weight(.semibold))
                    } else {
                        Button(panelTitle(panel)) { zoom(to: panel.id); select(nil) }
                            .buttonStyle(.link)
                    }
                }
                Button("Done") { zoom(to: draft.parent(of: focus)?.id); select(focus) }
                    .controlSize(.small)
                    .padding(.leading, 6)
            }
            .font(.callout)
            .fixedSize()
        }
    }

    private var canvasHint: String {
        if let focus, let node = draft.node(focus), isWebView(node) {
            return "What Aria shows over pages, on an example page. Drag to place them; double-click one to change its rows."
        }
        if let focus, let node = draft.node(focus), isPagePanel(node) {
            let anchor = PageContentLayout.anchor(of: node)
            if let registered = registeredAnchorInfo(for: anchor), !registered.summary.isEmpty {
                return registered.summary
            }
            switch anchor {
            case .video: return "It keeps to the video’s nearest corner. Double-click a row to move its parts."
            case .field: return "It hangs under the field being typed in. Double-click a row to move its parts."
            case .page: return "It stays pinned over web pages. Drag components from above into it."
            default: return "Anchored to “\(anchor.rawValue)” elements detected by an add-on."
            }
        }
        if let focus, let panel = draft.node(focus), panel.isList {
            return "Rows stack in order. Drag a row’s edge to change its height, or add a section from above."
        }
        if let focus, let panel = draft.node(focus) {
            switch interaction {
            case .place, .move: return "Drop it anywhere inside \(panelTitle(panel)). Hold ⇧ to snap to edges and neighbours."
            default: return "Drag components from above into it. Click outside it, or press Esc, when you’re done."
            }
        }
        switch interaction {
        case .place, .move:
            return "Drop it anywhere, or beside the WebView to fill the gap. Hold ⌥ to place freely, ⇧ to snap."
        default:
            if let selection, let node = draft.node(selection), isWebView(node), !node.children.isEmpty {
                return "Double-click the WebView to edit the autofill list and video control shown over pages."
            }
            if let selection, let node = draft.node(selection), node.role == .hover {
                return node.triggerOwnerID != nil
                    ? "Hovering here opens the panel. Drag it anywhere inside the panel, or drag the handles to resize."
                    : "Double-click to show what it opens. Drag to move, or drag the handles to resize."
            }
            return "Click a component to select it, then drag to move it. Click outside to deselect."
        }
    }

    /// Maps the part of the window being edited onto the canvas.
    private struct CanvasTransform {
        /// What the canvas shows, in window points.
        var viewport: CGRect
        var scale: CGFloat

        var canvasSize: CGSize { CGSize(width: viewport.width * scale, height: viewport.height * scale) }

        /// A window rectangle in the canvas's own coordinates.
        func local(_ rect: CGRect) -> CGRect {
            CGRect(x: (rect.minX - viewport.minX) * scale, y: (rect.minY - viewport.minY) * scale,
                   width: rect.width * scale, height: rect.height * scale)
        }

        func local(_ point: CGPoint) -> CGPoint {
            CGPoint(x: (point.x - viewport.minX) * scale, y: (point.y - viewport.minY) * scale)
        }

        /// A point on the canvas, whose top-left corner is at `origin` in the editor, in window points.
        func window(_ point: CGPoint, canvasOrigin origin: CGPoint) -> CGPoint {
            CGPoint(x: viewport.minX + (point.x - origin.x) / scale, y: viewport.minY + (point.y - origin.y) / scale)
        }
    }

    /// Fits the window, or the panel being edited with a margin around it, into `size`.
    private func canvasTransform(in size: CGSize) -> CanvasTransform {
        if let focus, let rect = frame(of: focus), rect.width > 0, rect.height > 0 {
            let margin: CGFloat = 24
            let viewport = rect.insetBy(dx: -margin, dy: -margin)
            let scale = max(0.05, min(size.width / viewport.width, size.height / viewport.height, 4))
            return CanvasTransform(viewport: viewport, scale: scale)
        }
        let scale = max(0.05, min(size.width / max(1, windowSize.width), size.height / max(1, windowSize.height), 1))
        return CanvasTransform(viewport: CGRect(origin: .zero, size: windowSize), scale: scale)
    }

    /// The canvas as it is now, for turning pointer positions into window points.
    private var currentTransform: CanvasTransform? {
        regions[.stage].map { canvasTransform(in: $0.size) }
    }

    private func canvas(_ transform: CanvasTransform) -> some View {
        let windowFrames = self.windowFrames
        return ZStack(alignment: .topLeading) {
            preview(windowFrames)
                .frame(width: windowSize.width, height: windowSize.height, alignment: .topLeading)
                .scaleEffect(transform.scale, anchor: .topLeading)
                .offset(x: -transform.viewport.minX * transform.scale, y: -transform.viewport.minY * transform.scale)
                .frame(width: transform.canvasSize.width, height: transform.canvasSize.height, alignment: .topLeading)
                .allowsHitTesting(false)
            if let focus, let rect = windowFrames.frames[focus] {
                // Everything but the panel being edited fades back.
                Path { path in
                    path.addRect(CGRect(origin: .zero, size: transform.canvasSize))
                    path.addRect(transform.local(rect))
                }
                .fill(Color.black.opacity(0.45), style: FillStyle(eoFill: true))
                .allowsHitTesting(false)
            }
            overlays(transform, frames: windowFrames)
                .allowsHitTesting(false)
        }
        .clipShape(RoundedRectangle(cornerRadius: focus == nil ? 14 * transform.scale + 4 : 10, style: .continuous))
        .shadow(color: .black.opacity(0.25), radius: 12, y: 4)
    }

    private func preview(_ windowFrames: WindowFrames) -> some View {
        var env = previewEnvironment
        let base = env
        let hidden = hiddenViews
        env.surface = { web in
            let rect = windowFrames.frames[web.id] ?? .zero
            let radius = CGFloat(draft.props(of: LayoutDocument.webViewType)["cornerRadius"]?.number ?? 14)
            return AnyView(ZStack(alignment: .topLeading) {
                ExamplePage()
                LayoutWindowView(document: LayoutDocument(root: web.children, props: draft.props),
                                 frames: windowFrames, size: windowSize, environment: base, hidden: hidden)
                    .offset(x: -rect.minX, y: -rect.minY)
            }
            .frame(width: rect.width, height: rect.height, alignment: .topLeading)
            .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous)))
        }
        return ZStack(alignment: .topLeading) {
            windowBackground.frame(width: windowSize.width, height: windowSize.height)
            if draft.root.isEmpty {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(Color.secondary.opacity(0.6), style: .init(lineWidth: 2, dash: [10]))
                    .overlay {
                        VStack(spacing: 8) {
                            Image(systemName: "square.dashed").font(.system(size: 40))
                            Text("An empty window. Drag a WebView here, then place components around it.").font(.title3)
                        }
                        .foregroundStyle(.secondary)
                    }
                    .frame(width: contentBounds.width, height: contentBounds.height)
                    .position(x: contentBounds.midX, y: contentBounds.midY)
            }
            LayoutWindowView(document: draft, frames: windowFrames, size: windowSize, environment: env,
                             hidden: hidden)
        }
    }

    @ViewBuilder
    private func overlays(_ transform: CanvasTransform, frames: WindowFrames) -> some View {
        let s = { (rect: CGRect) in transform.local(rect) }
        let hidden = hiddenViews
        ZStack(alignment: .topLeading) {
            Color.clear
            ForEach(visibleZones) { node in
                    if let rect = frames.frames[node.id] {
                        let shown = zoneRect(s(rect))
                        Rectangle().fill(Color.orange.opacity(node.type == component ? 0.45 : 0.28))
                            .overlay { Rectangle().strokeBorder(Color.orange, style: .init(lineWidth: 1, dash: [4])) }
                            .frame(width: shown.width, height: shown.height)
                            .offset(x: shown.minX, y: shown.minY)
                    }
            }
            if let focus, let panel = draft.node(focus) {
                // The panel's edge, and a faint outline around each thing in it.
                if let rect = frames.frames[focus].map(s) {
                    Rectangle().strokeBorder(Color.accentColor.opacity(0.8), style: .init(lineWidth: 1.5, dash: [6, 3]))
                        .frame(width: rect.width, height: rect.height)
                        .offset(x: rect.minX, y: rect.minY)
                }
                ForEach(panel.children.filter { !hidden.contains($0.id) && $0.id != selection }) { child in
                    if let rect = frames.frames[child.id].map(s) {
                        Rectangle().strokeBorder(Color.accentColor.opacity(0.3), lineWidth: 1)
                            .frame(width: rect.width, height: rect.height)
                            .offset(x: rect.minX, y: rect.minY)
                    }
                }
            }
            if interaction?.isDrag == true, let target { dropIndicator(target, s: s, frames: frames) }
            if let selection, isAtCurrentLevel(selection), let rect = frames.frames[selection],
               interaction?.movedID != selection || target == nil {
                selectionOverlay(selection, rect: s(rect), transform: transform)
            }
        }
    }

    @ViewBuilder
    private func dropIndicator(_ target: DropTarget, s: (CGRect) -> CGRect, frames: WindowFrames) -> some View {
        switch target {
        case .free(let rect):
            RoundedRectangle(cornerRadius: 6)
                .strokeBorder(Color.accentColor, style: .init(lineWidth: 2, dash: [6]))
                .background(Color.accentColor.opacity(0.12))
                .frame(width: max(4, s(rect).width), height: max(4, s(rect).height))
                .offset(x: s(rect).minX, y: s(rect).minY)
        case .attach(let side):
            if let web = frames.webView {
                let gap = WindowFrames.gap(side, beside: web, in: contentBounds)
                RoundedRectangle(cornerRadius: 6)
                    .fill(Color.accentColor.opacity(0.25))
                    .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(Color.accentColor, lineWidth: 2) }
                    .overlay { Text("Fill \(side.rawValue) gap").font(.caption.bold()).foregroundStyle(Color.accentColor) }
                    .frame(width: max(8, s(gap).width), height: max(8, s(gap).height))
                    .offset(x: s(gap).minX, y: s(gap).minY)
            }
        }
    }

    private func selectionOverlay(_ id: String, rect: CGRect, transform: CanvasTransform) -> some View {
        let rect = draft.node(id)?.role == .hover ? zoneRect(rect) : rect
        return ZStack(alignment: .topLeading) {
            Rectangle().strokeBorder(Color.accentColor, lineWidth: 2)
                .frame(width: rect.width, height: rect.height)
                .offset(x: rect.minX, y: rect.minY)
            ForEach(Array(handles(for: id).enumerated()), id: \.offset) { _, handle in
                RoundedRectangle(cornerRadius: 2)
                    .fill(.white)
                    .overlay { RoundedRectangle(cornerRadius: 2).strokeBorder(Color.accentColor, lineWidth: 1.5) }
                    .frame(width: handle.edges.count == 1 ? (handle.edges.first!.vertical ? 6 : 18) : 9,
                           height: handle.edges.count == 1 ? (handle.edges.first!.vertical ? 18 : 6) : 9)
                    .position(transform.local(handle.point))
            }
        }
    }

    private var dragLabel: (title: String, icon: String)? {
        switch interaction {
        case .place(let item), .move(_, let item, _, _):
            if let preset = item.preset { return (preset.title, preset.icon) }
            let definition = definition(for: item.type)
            return item.role == .hover
                ? ("\(definition?.title ?? item.type) hover area", "cursorarrow.rays")
                : (definition?.title ?? item.type, definition?.icon ?? "square")
        default:
            return nil
        }
    }

    @ViewBuilder private var dragChip: some View {
        if let label = dragLabel, let pointer {
            Label(label.title, systemImage: label.icon)
                .font(.callout)
                .padding(.horizontal, 10).padding(.vertical, 6)
                .background(.regularMaterial, in: Capsule())
                .overlay { Capsule().strokeBorder(Color.accentColor) }
                .shadow(radius: 4)
                .fixedSize()
                .offset(x: pointer.x + 12, y: pointer.y + 10)
                .allowsHitTesting(false)
        }
    }

    // MARK: Inspector

    @ViewBuilder private var inspector: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if let selection, let node = draft.node(selection) {
                    if isPagePanel(node) {
                        Label(pagePanelTitle(node), systemImage: pagePanelIcon(node))
                            .font(.headline)
                    } else if node.isPanel {
                        TextField("Panel name", text: Binding(
                            get: { node.settings.title },
                            set: { title in updatePanel(node.id) { $0.title = title } }))
                            .font(.headline)
                            .textFieldStyle(.plain)
                    } else if node.isInstance {
                        HStack(spacing: 6) {
                            Image(systemName: icon(of: node))
                                .foregroundStyle(.secondary)
                            TextField(definition(for: node.type)?.title ?? node.type, text: Binding(
                                get: { node.title ?? "" },
                                set: { value in
                                    let trimmed = value.trimmingCharacters(in: .whitespaces)
                                    draft.update(node.id) { $0.title = trimmed.isEmpty ? nil : value }
                                }))
                                .font(.headline)
                                .textFieldStyle(.plain)
                        }
                    } else {
                        Label(inspectorTitle(node), systemImage: icon(of: node))
                            .font(.headline)
                    }
                    if let source = node.componentRef, let component = definition(for: source) {
                        Text("From " + (component.package ?? component.title)).font(.caption).foregroundStyle(.secondary)
                        if let url = component.source { ComponentFileMenu(store: store, source: url) }
                    }
                    if let parent = draft.parent(of: node.id), parent.isPanel, parent.settings.layoutProvider == nil,
                       parent.settings.flow == .horizontal || parent.settings.flow == .vertical {
                        Button("Use Flexible Size") {
                            draft.update(node.id) { child in
                                if parent.settings.flow == .horizontal { child.layout.width = nil } else { child.layout.height = nil }
                            }
                        }
                    }
                    if isPagePanel(node) { pagePanelInspector(node) }
                    else if node.isPanel { panelControls(node) }
                    if isPreviewingZoom { zoomPreviewPicker }
                    if node.triggerOwnerID != nil { triggerInspector(node) }
                    if node.isList { listInspector(node) }
                    else if node.isItem { itemInspector(node) }
                    else if node.isSection { sectionInspector(node) }
                    else if node.isItemPart { partInspector(node) }
                    else if node.role == .view && !node.isPanel { componentInspector(node) }
                    if isWebView(node) { webViewInspector(node) }
                } else if let component, let definition = definition(for: component) {
                    Label(definition.title, systemImage: definition.icon).font(.headline)
                    if definition.instanced {
                        Text(definition.summary).font(.callout).foregroundStyle(.secondary)
                        Text("Drag onto the window or into a panel to place and configure an instance.")
                            .font(.caption).foregroundStyle(.secondary)
                        if let source = definition.source {
                            ComponentFileMenu(store: store, source: source)
                        }
                    } else {
                        componentInspector(component)
                    }
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func inspectorTitle(_ node: LayoutNode) -> String {
        if isPanelGroupSelected { return title(of: node) }
        if node.isPanel { return "Panel" }
        return title(of: node)
    }

    // MARK: Lists, items and sections

    private func number(_ label: String, _ value: Double, in range: ClosedRange<Double>, step: Double = 1,
                        _ set: @escaping (Double) -> Void) -> some View {
        PropControl(spec: PropSpec(name: label, label: label, kind: .number(min: range.lowerBound, max: range.upperBound, step: step),
                                   defaultValue: .number(value)),
                    value: Binding(get: { .number(value) }, set: { set($0.number ?? value) }))
    }

    /// Whether the editor shows a list with items, or as it looks empty.
    private func examplePicker(_ list: LayoutNode) -> some View {
        Picker("Example", selection: Binding(
            get: { !emptyListExamples.contains(list.id) },
            set: { showsItems in if showsItems { emptyListExamples.remove(list.id) } else { emptyListExamples.insert(list.id) } })) {
            Text("With items").tag(true)
            Text("Empty").tag(false)
        }
        .labelsHidden().pickerStyle(.segmented)
    }

    private var downloadExamplePicker: some View {
        Picker("Download", selection: $showsFinishedDownload) {
            Text("Downloading").tag(false)
            Text("Finished").tag(true)
        }
        .labelsHidden().pickerStyle(.segmented)
    }

    /// A source or provider script a window list can draw from.
    private enum ListSourceChoice: Hashable {
        case builtIn(ListSource)
        case provider(String)
    }

    /// An input field (or fallback virtual input) a provided list can read from.
    private enum InputFieldChoice: Hashable {
        case none
        case field(String)
        case virtual(String)
    }

    /// How a list attaches to a source/script, wires to an input field, and lays out its rows.
    @ViewBuilder
    private func listInspector(_ node: LayoutNode) -> some View {
        let settings = node.listSettings
        let source = settings.source
        let provider = provider(of: node)
        if !isInPage(node) && !source.isPageContent {
            let currentChoice: ListSourceChoice = source == .component
                ? .provider(settings.provider ?? "")
                : .builtIn(source)
            let builtIns: [ListSource] = [.notices]
            let providers = store.userComponents
                .filter { $0.provider != nil }
                .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
            section("Source") {
                Picker("Script or source", selection: Binding(
                    get: { currentChoice },
                    set: { choice in changeListSource(of: node.id, to: choice) })) {
                    Section("Built-in") {
                        ForEach(builtIns, id: \.self) { src in
                            Text(src.title).tag(ListSourceChoice.builtIn(src))
                        }
                    }
                    if !providers.isEmpty || (source == .component && provider == nil) {
                        Section("Scripts") {
                            ForEach(providers) { comp in
                                Text(comp.provider?.title ?? comp.title).tag(ListSourceChoice.provider(comp.type))
                            }
                            if source == .component, let missing = settings.provider,
                               !providers.contains(where: { $0.type == missing }) {
                                Text("\(missing) (missing)").tag(ListSourceChoice.provider(missing))
                            }
                        }
                    }
                }
                .labelsHidden()
            }
        }
        if source == .component {
            if let provider {
                Text(provider.summary).font(.callout).foregroundStyle(.secondary)
            } else {
                Label("No component called \(settings.provider ?? "") provides lists. Add its file to the Components folder.",
                      systemImage: "exclamationmark.triangle")
                    .font(.callout).foregroundStyle(.orange)
            }
        } else {
            Text(source.summary).font(.callout).foregroundStyle(.secondary)
        }
        if let name = settings.provider, let providerDef = definition(for: name), let provider {
            let contributors = Array(Contributions.sources(for: providerDef, in: store.userComponents).dropFirst())
            if !contributors.isEmpty {
                section("Contributors") {
                    ForEach(contributors) { component in
                        Toggle(component.title, isOn: Binding(get: {
                            !settings.disabledProviders.contains(component.type)
                        }, set: { enabled in
                            updateList(node.id) { list in
                                if enabled { list.disabledProviders.remove(component.type) }
                                else { list.disabledProviders.insert(component.type) }
                            }
                        }))
                    }
                }
            }
            if !provider.inputs.isEmpty {
                let fields = placedInputFields
                section("Input Field") {
                    ForEach(provider.inputs.map(\.name), id: \.self) { input in
                        let current = selectedInputChoice(for: input, in: node, provider: provider, fields: fields)
                        Picker(provider.inputs.count == 1 ? "Input field" : input.capitalized, selection: Binding(
                            get: { current },
                            set: { chosen in bindInput(input, of: node.id, to: chosen, provider: provider) })) {
                            Text("None").tag(InputFieldChoice.none)
                            if !fields.isEmpty {
                                Divider()
                                ForEach(fields) { field in
                                    Text(fieldLabel(field)).tag(InputFieldChoice.field(field.id))
                                }
                            }
                            if case .virtual(let key) = current {
                                Divider()
                                Text(inputTitle(key)).tag(InputFieldChoice.virtual(key))
                            }
                        }
                        .labelsHidden()
                    }
                    if fields.isEmpty, definition(for: "Field") != nil {
                        Button("Add Input Field") { addInputField(for: node.id, provider: provider) }
                            .controlSize(.small)
                    } else {
                        Text("Typing in this field opens this list; ↑, ↓ and Return pick a row.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            let props = providerDef.props.filter(\.isComponentSetting)
            if !props.isEmpty {
                DisclosureGroup("Shared defaults for " + providerDef.title) {
                    componentSettings(providerDef.type)
                }
                section("Shows") {
                    ForEach(props) { prop in
                        PropControl(spec: prop, value: propBinding(prop, of: node, keepsInstance: false, sharedType: providerDef.type))
                    }
                }
            }
            if let error = runtime.errors[LayoutStore.providerName(of: node)] {
                Label(error, systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(.orange).textSelection(.enabled)
            }
        }
        if node.children.contains(where: { $0.isSection && $0.sectionSettings.show != .always }) {
            section("Preview") { examplePicker(node) }
        }
        section("Layout") {
            Picker("Grows", selection: Binding(get: { settings.grow }, set: { grow in updateList(node.id) { $0.grow = grow } })) {
                Text("Down").tag(ListSettings.Grow.down)
                Text("Up").tag(ListSettings.Grow.up)
                Text("Right").tag(ListSettings.Grow.right)
            }
            .pickerStyle(.segmented)
            if !settings.isRow && source == .component {
                Stepper(value: Binding(get: { settings.columns }, set: { value in updateList(node.id) { $0.columns = value } }),
                        in: 1...6) {
                    Text(settings.columns == 1 ? "One column" : "\(settings.columns) columns")
                }
            }
        }
        section("Rows") {
            ForEach(node.children) { row in
                HStack {
                    Label(title(of: row), systemImage: icon(of: row))
                    Spacer(minLength: 0)
                    Button("Edit") { zoom(to: row.id); select(nil) }.controlSize(.small)
                }
            }
            // Page overlay lists show only their rows.
            if !isInPage(node) {
                Menu("Add Section") {
                    Button(settings.isRow ? "Before Items" : "Header") { addSection(SectionSettings(show: .always, position: .above), to: node.id) }
                    Button(settings.isRow ? "After Items" : "Footer") { addSection(SectionSettings(show: .always, position: .below), to: node.id) }
                    Button("Empty State") { addSection(SectionSettings(show: .empty, position: .below, height: 44), to: node.id) }
                }
                .controlSize(.small).fixedSize()
            }
        }
        DisclosureGroup("More") {
            VStack(alignment: .leading, spacing: 10) {
                if source.isTimeline || provider?.timeline == true {
                    Picker("Newest", selection: Binding(get: { settings.newestFirst },
                                                         set: { first in updateList(node.id) { $0.newestFirst = first } })) {
                        Text("First").tag(true)
                        Text("Last").tag(false)
                    }
                    .pickerStyle(.segmented)
                }
                number("Space between", settings.spacing, in: 0...32) { value in updateList(node.id) { $0.spacing = value } }
                if source == .notices || source == .component {
                    number("Most at once", Double(settings.limit), in: 1...50) { value in updateList(node.id) { $0.limit = Int(value) } }
                }
                Toggle("Animate changes", isOn: Binding(
                    get: { settings.animation == .slide },
                    set: { on in updateList(node.id) { $0.animation = on ? .slide : .none } }))
                    .toggleStyle(.checkbox)
                if let name = settings.provider, let file = definition(for: name)?.source {
                    ComponentFileMenu(store: store, source: file)
                }
            }
            .padding(.top, 6)
        }
        .font(.subheadline.weight(.semibold))
    }

    /// Switches a window list to a different built-in source or JS provider script, preserving its sections,
    /// regenerating default item templates for the new source, and updating linked fields cleanly.
    private func changeListSource(of listID: String, to choice: ListSourceChoice) {
        guard let node = draft.node(listID), node.isList else { return }
        let oldName = node.listSettings.name
        let newSource: ListSource
        let newProvider: (name: String, spec: ProviderSpec)?
        switch choice {
        case .builtIn(let src):
            newSource = src
            newProvider = nil
        case .provider(let name):
            newSource = .component
            guard let spec = definition(for: name)?.provider else { return }
            newProvider = (name, spec)
        }
        guard node.listSettings.source != newSource || node.listSettings.provider != newProvider?.name else { return }
        let template = LayoutNode.list(newSource, provider: newProvider, id: node.id, layout: node.layout, components: store.userComponents)
        let newItems = template.children.filter(\.isItem)
        let sections = node.children.filter(\.isSection)
        let above = sections.filter { $0.sectionSettings.position == .above }
        let below = sections.filter { $0.sectionSettings.position == .below }
        let newName = template.listSettings.name
        draft.update(listID) { target in
            var settings = target.listSettings
            settings.source = newSource
            settings.provider = newProvider?.name
            settings.disabledProviders = []
            settings.knownKinds = template.listSettings.knownKinds
            settings.inputs = [:]
            if newSource == .component { settings.limit = min(max(settings.limit, 1), 20) }
            target.list = settings
            target.props = nil
            target.children = above + newItems + below
        }
        // Keep any linked Field pointed at this list when nothing else still uses the old list name.
        if oldName != newName, !draft.allNodes.contains(where: { $0.isList && $0.listSettings.name == oldName }) {
            for field in draft.allNodes where field.props?["linked"]?.string == oldName {
                draft.update(field.id) { target in
                    var props = target.props ?? [:]
                    props["linked"] = newSource == .component ? .string(newName) : nil
                    target.props = props
                }
            }
        }
        // If the newly chosen script expects a default input (like "address") and a matching Field isn't steering anything yet, link it.
        if let spec = newProvider?.spec, let firstInput = spec.inputs.first, !firstInput.input.isEmpty,
           let matchingField = placedInputFields.first(where: {
               fieldInputKey($0) == firstInput.input && ($0.props?["linked"]?.string?.nonEmpty == nil)
           }),
           definition(for: matchingField.type)?.prop("linked") != nil {
            draft.update(matchingField.id) { target in
                var props = target.props ?? [:]
                props["linked"] = .string(newName)
                target.props = props
            }
        }
        recordDraftChange(coalesce: false)
    }

    /// All placed components in the draft that fulfill an input role (`address`, `find`, or `input`).
    private var placedInputFields: [LayoutNode] {
        draft.allNodes.filter { fieldInputRole($0) != nil }
    }

    private func fieldInputRole(_ node: LayoutNode) -> String? {
        guard node.role == .view, !LayoutDocument.builtInTypes.contains(node.type),
              let def = store.userComponents.first(where: { $0.type == node.type }) else { return nil }
        let props = draft.values(for: node)
        if def.hasRole("address", props: props) { return "address" }
        if def.hasRole("find", props: props) { return "find" }
        if def.hasRole("input", props: props) { return "input" }
        return nil
    }

    private func fieldInputKey(_ node: LayoutNode) -> String? {
        guard let role = fieldInputRole(node) else { return nil }
        if role == "address" || role == "find" { return role }
        return draft.values(for: node)["input"]?.string?.nonEmpty
    }

    private func fieldLabel(_ node: LayoutNode) -> String {
        let base = title(of: node)
        if let panel = draft.ancestors(of: node.id).last(where: \.isPanel) {
            return "\(base) (in \(panelTitle(panel)))"
        }
        return base
    }

    private func selectedInputChoice(for inputName: String, in list: LayoutNode,
                                     provider: ProviderSpec, fields: [LayoutNode]) -> InputFieldChoice {
        let current = provider.input(inputName, in: list.listSettings)
        guard !current.isEmpty else { return .none }
        let listName = list.listSettings.name
        if let linked = fields.first(where: { fieldInputKey($0) == current && $0.props?["linked"]?.string == listName }) {
            return .field(linked.id)
        }
        if let match = fields.first(where: { fieldInputKey($0) == current }) {
            return .field(match.id)
        }
        return .virtual(current)
    }

    /// Wires a provided list's input parameter to a placed Field (or unbinds it), updating both sides.
    private func bindInput(_ inputName: String, of listID: String, to choice: InputFieldChoice, provider: ProviderSpec) {
        guard let list = draft.node(listID), list.isList else { return }
        let listName = list.listSettings.name
        let defaultInput = provider.inputs.first { $0.name == inputName }?.input
        let previous = selectedInputChoice(for: inputName, in: list, provider: provider, fields: placedInputFields)

        // Unlink the previously wired field if we're moving away from it.
        if case .field(let oldID) = previous, choice != previous,
           let oldField = draft.node(oldID), oldField.props?["linked"]?.string == listName {
            draft.update(oldID) { target in
                var props = target.props ?? [:]
                props["linked"] = nil
                target.props = props
            }
        }

        switch choice {
        case .none:
            updateList(listID) { $0.inputs[inputName] = "" }
        case .virtual(let key):
            updateList(listID) { $0.inputs[inputName] = key == defaultInput ? nil : key }
        case .field(let fieldID):
            guard let field = draft.node(fieldID) else { return }
            let key: String
            if let existing = fieldInputKey(field) {
                key = existing
            } else {
                // Auto-assign a clean input name on a generic input Field that doesn't have one yet.
                let used = Set(placedInputFields.compactMap(fieldInputKey))
                let candidate = used.contains(inputName) ? "\(inputName)-\(field.id.prefix(4))" : inputName
                key = candidate
                draft.update(fieldID) { target in
                    var props = target.props ?? [:]
                    props["input"] = .string(candidate)
                    target.props = props
                }
            }
            updateList(listID) { $0.inputs[inputName] = key == defaultInput ? nil : key }
            if definition(for: field.type)?.prop("linked") != nil {
                draft.update(fieldID) { target in
                    var props = target.props ?? [:]
                    props["linked"] = .string(listName)
                    target.props = props
                }
            }
        }
        recordDraftChange(coalesce: false)
    }

    /// Creates a new input Field inside a header section of `listID` and wires it to the list's first input.
    private func addInputField(for listID: String, provider: ProviderSpec) {
        guard let list = draft.node(listID), list.isList, let first = provider.inputs.first else { return }
        let isAddress = first.input == "address"
        let inputName = isAddress ? "" : first.input
        let fieldProps: [String: JSONValue] = isAddress
            ? ["content": "address", "linked": .string(list.listSettings.name), "style": "bar", "size": .number(14)]
            : ["content": "input", "input": .string(inputName), "linked": .string(list.listSettings.name), "style": "bar", "size": .number(13)]
        let field = LayoutNode(type: "Field", layout: Placement(left: 4, top: 4, right: 4, height: 32),
                               props: fieldProps, title: isAddress ? "Address field" : "Search field")
        let section = LayoutNode.section(SectionSettings(show: .always, position: .above, height: 42), children: [field])
        draft.insert(section, into: listID, at: 0)
        bindInput(first.name, of: listID, to: .field(field.id), provider: provider)
    }

    /// Whether `id`'s list runs left to right, so its rows' size is a width.
    private func isInRow(_ id: String) -> Bool { draft.parent(of: id)?.listSettings.isRow == true }

    /// One kind of item: its size along the list. Its parts are placed on the canvas.
    @ViewBuilder
    private func itemInspector(_ node: LayoutNode) -> some View {
        let settings = node.itemSettings
        let row = isInRow(node.id)
        Text("How every \(title(of: node).lowercased()) in the list looks. Double-click it to move its parts, or drag its edge to resize it.")
            .font(.callout).foregroundStyle(.secondary)
        if settings.kind == "download" {
            section("Preview") { downloadExamplePicker }
        }
        number(row ? "Width" : "Height", settings.height, in: 16...320) { value in updateItem(node.id) { $0.height = max(16, value) } }
    }

    /// When and where a section shows. Its components are placed on the canvas.
    @ViewBuilder
    private func sectionInspector(_ node: LayoutNode) -> some View {
        let settings = node.sectionSettings
        let row = isInRow(node.id)
        Text("Double-click it to place components in it, like a title or a button.")
            .font(.callout).foregroundStyle(.secondary)
        Picker("Shows", selection: Binding(get: { settings.show }, set: { show in updateSection(node.id) { $0.show = show } })) {
            Text("Always").tag(SectionSettings.Show.always)
            Text("Only when empty").tag(SectionSettings.Show.empty)
            Text("Only with items").tag(SectionSettings.Show.items)
        }
        Picker("Sits", selection: Binding(get: { settings.position },
                                           set: { position in updateSection(node.id) { $0.position = position } })) {
            Text(row ? "Before items" : "Above items").tag(SectionSettings.Position.above)
            Text(row ? "After items" : "Below items").tag(SectionSettings.Position.below)
        }
        .pickerStyle(.segmented)
        number(row ? "Width" : "Height", settings.height, in: 8...320) { value in updateSection(node.id) { $0.height = max(8, value) } }
    }

    /// The provider a provided list shows, from its file.
    private func provider(of list: LayoutNode) -> ProviderSpec? {
        list.listSettings.provider.flatMap { definition(for: $0)?.provider }
    }

    private func inputTitle(_ input: String) -> String {
        switch input {
        case "address": "The address"
        case "find": "Find in Page"
        default: "Input “\(input)”"
        }
    }

    @ViewBuilder
    private func partInspector(_ node: LayoutNode) -> some View {
        if let definition = definition(for: node.type) {
            Text(definition.summary).font(.callout).foregroundStyle(.secondary)
        }
        if let binding = ItemPartField.binding(of: node.type),
           let item = draft.parent(of: node.id), let list = draft.parent(of: item.id) {
            let fields = (provider(of: list)?.fields ?? list.listSettings.source.fields).filter { $0.kind == binding.kind }.map(\.name)
            let current = ItemPartField.field(of: node) ?? binding.field
            if !fields.isEmpty {
                Picker("Shows", selection: Binding(
                    get: { current },
                    set: { field in
                        draft.update(node.id) { target in
                            var props = target.props ?? [:]
                            props["field"] = field == binding.field ? nil : .string(field)
                            target.props = props.isEmpty ? nil : props
                        }
                    })) {
                    ForEach(fields.contains(current) ? fields : fields + [current], id: \.self) { Text($0).tag($0) }
                }
            }
        }
        if let item = draft.parent(of: node.id), item.itemSettings.kind == "download",
           node.type == "ItemActions" || node.type == "ItemProgress" {
            downloadExamplePicker
        }
    }

    private func updateList(_ id: String, _ change: (inout ListSettings) -> Void) {
        draft.update(id) { node in
            var settings = node.listSettings
            change(&settings)
            if settings != node.list { node.list = settings }
        }
    }

    private func updateItem(_ id: String, _ change: (inout ItemSettings) -> Void) {
        draft.update(id) { node in
            var settings = node.itemSettings
            change(&settings)
            if settings != node.item { node.item = settings }
        }
    }

    private func updateSection(_ id: String, _ change: (inout SectionSettings) -> Void) {
        draft.update(id) { node in
            var settings = node.sectionSettings
            change(&settings)
            if settings != node.section { node.section = settings }
        }
    }

    private func addSection(_ settings: SectionSettings, to list: String) {
        let section = LayoutNode.section(settings)
        draft.insert(section, into: list, at: settings.position == .above ? 0 : nil)
        reveal(section.id)
    }

    /// Switches a list's example so `id`, one of its rows, shows.
    private func showInExample(_ id: String) {
        guard let node = draft.node(id), node.isStacked, let list = draft.parent(of: id) else { return }
        if node.isItem {
            emptyListExamples.remove(list.id)
            return
        }
        let hasItems = !emptyListExamples.contains(list.id) && list.children.contains(where: \.isItem)
        guard !node.sectionSettings.shows(hasItems: hasItems) else { return }
        if node.sectionSettings.show == .empty { emptyListExamples.insert(list.id) } else { emptyListExamples.remove(list.id) }
    }

    /// Basic surface appearance for both window panels and WebView overlay panels.
    @ViewBuilder
    private func panelAppearanceControls(_ node: LayoutNode) -> some View {
        let settings = node.settings
        section("Appearance") {
            Picker("Background", selection: Binding(
                get: { settings.background },
                set: { value in updatePanel(node.id) { $0.background = value } })) {
                Text("Glass").tag("glass")
                Text("Solid").tag("solid")
                Text("None").tag("none")
            }
            .pickerStyle(.segmented)
            Picker("Border", selection: Binding(
                get: { settings.border },
                set: { value in updatePanel(node.id) { $0.border = value } })) {
                Text("None").tag("none")
                Text("Outline").tag("outline")
                Text("Left").tag("left")
                Text("Right").tag("right")
                Text("Top").tag("top")
                Text("Bottom").tag("bottom")
            }
        }
    }

    /// How a panel looks, appears, and what opens it — keeping basic controls upfront and fine-grained sliders under More.
    @ViewBuilder
    private func panelControls(_ node: LayoutNode) -> some View {
        let settings = node.settings
        panelAppearanceControls(node)
        section("Contents") {
            Picker("Layout", selection: Binding(get: { settings.flow }, set: { flow in
                updatePanel(node.id) { $0.flow = flow; $0.layoutProvider = nil }
            })) {
                ForEach(PanelSettings.Flow.allCases, id: \.self) { mode in
                    Text(mode.rawValue.capitalized).tag(mode)
                }
            }
            let providers = store.userComponents.filter(\.isLayoutProvider)
            if !providers.isEmpty || settings.layoutProvider != nil {
                Picker("Layout provider", selection: Binding(get: { settings.layoutProvider ?? "" }, set: { name in
                    updatePanel(node.id) { $0.layoutProvider = name.isEmpty ? nil : name }
                })) {
                    Text("Built-in flow").tag("")
                    ForEach(providers) { provider in Text(provider.title).tag(provider.type) }
                }
            }
            if settings.flow == .split {
                Slider(value: Binding(get: { settings.splitRatio }, set: { value in
                    updatePanel(node.id) { $0.splitRatio = value }
                }), in: 0.05...0.95) { Text("First pane") }
            }
            TextField("Slot name", text: Binding(get: { node.slot ?? "" }, set: { value in
                draft.update(node.id) { $0.slot = value.isEmpty ? nil : value }
            }))
            TextField("Accepted contract", text: Binding(get: { settings.accepts ?? "" }, set: { value in
                updatePanel(node.id) { $0.accepts = value.isEmpty ? nil : value }
            }))
            if settings.flow != .free && settings.flow != .overlay {
                number("Gap", settings.spacing, in: 0...48) { value in updatePanel(node.id) { $0.spacing = value } }
            }
            if settings.flow == .grid {
                number("Columns", Double(settings.columnCount), in: 1...12) { value in updatePanel(node.id) { $0.columnCount = Int(value) } }
            }
        }
        section("Opens") {
            Toggle("Always showing", isOn: Binding(
                get: { settings.alwaysShowing },
                set: { showing in
                    updateTriggers(node) {
                        $0.alwaysShowing = showing
                        if !showing && $0.triggers.isEmpty { $0.triggers = [.button] }
                    }
                }))
                .toggleStyle(.checkbox)
            if !settings.alwaysShowing {
                Text("Opened by").font(.callout).foregroundStyle(.secondary)
                triggerToggle(node, .hover, "Hover zone")
                if settings.triggers.contains(.hover) {
                    HStack {
                        Text("Drag it anywhere inside the panel.").font(.caption).foregroundStyle(.secondary)
                        Spacer(minLength: 0)
                        if let zone = draft.triggers(of: node).first(where: { $0.role == .hover }) {
                            Button("Edit Zone") { reveal(zone.id) }.controlSize(.small)
                        }
                    }
                    .padding(.leading, 20)
                }
                triggerToggle(node, .button, "Button")
                if settings.triggers.contains(.button) {
                    TextField("Button icon (SF Symbol)", text: Binding(
                        get: { settings.icon ?? "" },
                        set: { icon in
                            let trimmed = icon.trimmingCharacters(in: .whitespaces)
                            updatePanel(node.id) { $0.icon = trimmed.isEmpty ? nil : trimmed }
                        }))
                        .textFieldStyle(.roundedBorder)
                        .padding(.leading, 20)
                }
                triggerToggle(node, .keybind, "Keybind")
                if settings.triggers.contains(.keybind) {
                    PanelKeybindsField(keybinds: Binding(
                        get: { settings.keybinds },
                        set: { keys in updatePanel(node.id) { $0.keybinds = keys } }))
                        .padding(.leading, 20)
                }
                if settings.triggers.isEmpty {
                    Text("Only a component or command opens it.").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        section("Animation") {
            Picker("Animation", selection: Binding(
                get: { settings.animation },
                set: { value in updatePanel(node.id) { $0.animation = value } })) {
                Text("None").tag(PanelSettings.Animation.none)
                Text("Slide").tag(PanelSettings.Animation.slide)
            }
            .labelsHidden().pickerStyle(.segmented)
            if settings.animation == .slide {
                Picker("Slide from", selection: Binding(
                    get: { settings.slideFrom },
                    set: { edge in updatePanel(node.id) { $0.slideFrom = edge } })) {
                    Text("Nearest edge (\(slideEdge(of: node).rawValue))").tag(PanelEdge?.none)
                    ForEach(PanelEdge.allCases, id: \.self) { Text($0.rawValue.capitalized).tag(PanelEdge?.some($0)) }
                }
            }
        }
        DisclosureGroup("More") {
            VStack(alignment: .leading, spacing: 10) {
                number("Corner radius", settings.cornerRadius, in: 0...32) { value in
                    updatePanel(node.id) { $0.cornerRadius = value }
                }
                if !settings.alwaysShowing && settings.triggers.contains(.hover) {
                    PropControl(spec: PropSpec(name: "closeDelay", label: "Stays open after leaving (s)",
                                               kind: .number(min: 0, max: 2, step: 0.05), defaultValue: .number(0.1)),
                                value: Binding(
                                    get: { .number(settings.closeDelay ?? 0.1) },
                                    set: { value in updatePanel(node.id) { $0.closeDelay = value.number } }))
                }
                if !settings.alwaysShowing {
                    Toggle("Close by itself", isOn: Binding(
                        get: { settings.closeAfter != nil },
                        set: { on in updatePanel(node.id) { $0.closeAfter = on ? 1.5 : nil } }))
                        .toggleStyle(.checkbox)
                    if let closeAfter = settings.closeAfter {
                        PropControl(spec: PropSpec(name: "closeAfter", label: "After inactivity (s)",
                                                   kind: .number(min: 0.2, max: 10, step: 0.1), defaultValue: .number(1.5)),
                                    value: Binding(
                                        get: { .number(closeAfter) },
                                        set: { value in updatePanel(node.id) { $0.closeAfter = value.number } }))
                    }
                }
                Toggle("Clicks go through it", isOn: Binding(
                    get: { settings.clickThrough },
                    set: { on in updatePanel(node.id) { $0.clickThrough = on } }))
                    .toggleStyle(.checkbox)
            }
            .padding(.top, 6)
        }
        .font(.subheadline.weight(.semibold))
    }

    // MARK: Page content

    /// Where a page overlay panel sits, its basic appearance, and a way back to the standard layout.
    @ViewBuilder
    private func pagePanelInspector(_ node: LayoutNode) -> some View {
        let anchor = PageContentLayout.anchor(of: node)
        let isVideo = anchor == .video
        let registeredSummary = registeredAnchorInfo(for: anchor)?.summary
        let allAnchors = availablePageAnchors()
        Text(registeredSummary?.isEmpty == false ? registeredSummary!
             : anchor == .video
                ? "Shows over a video while the pointer is on it, as far from the video’s nearest corner as here."
                : anchor == .field
                    ? "Shows under a sign-in field while it’s being typed in, with saved logins and passkeys for the site."
                    : anchor == .page
                        ? "Pinned over web pages inside the WebView."
                        : "Anchored to “\(anchor.rawValue)” elements registered by an add-on.")
            .font(.callout).foregroundStyle(.secondary)
        if allAnchors.count > 1 {
            Picker("Anchor", selection: Binding(
                get: { anchor.rawValue },
                set: { nextID in
                    updatePanel(node.id) { $0.anchor = PanelSettings.PageAnchor(rawValue: nextID) }
                }
            )) {
                ForEach(allAnchors) { item in
                    Text(item.title).tag(item.id)
                }
            }
        }
        if (anchor == .field || anchor == .video), let rect = pageRect(of: node.id) {
            let positions = pagePositions(for: node)
            Picker("Position", selection: Binding(
                get: { pageAnchor(of: rect, video: isVideo) },
                set: { pos in setPageAnchor(pos, of: node.id, rect: rect, video: isVideo) })) {
                ForEach(positions, id: \.self) { Text($0).tag($0) }
            }
        }
        panelAppearanceControls(node)
        DisclosureGroup("More") {
            VStack(alignment: .leading, spacing: 10) {
                number("Corner radius", node.settings.cornerRadius, in: 0...32) { value in
                    updatePanel(node.id) { $0.cornerRadius = value }
                }
            }
            .padding(.top, 6)
        }
        .font(.subheadline.weight(.semibold))
        HStack(spacing: 8) {
            Button("Behavior Settings…", action: onOpenGeneralSettings).controlSize(.small)
            if anchor == .field {
                Button("Saved Passwords…", action: onOpenPasswords).controlSize(.small)
            }
        }
        if let standard = standardPanel(node.id) {
            Button("Reset to Standard Layout") { resetPagePanel(node.id) }
                .disabled(normalizedPagePanel(standard) == node)
                .help("Go back to the standard " + pagePanelTitle(node).lowercased() + " layout")
        }
    }

    /// The WebView's layout controls: jump into page overlays, or open General settings for password/video behavior.
    @ViewBuilder
    private func webViewInspector(_ node: LayoutNode) -> some View {
        section("Page source") {
            Picker("Binding", selection: Binding(get: { node.props?["binding"]?.string ?? "auto" }, set: { value in
                draft.update(node.id) { target in
                    var values = target.props ?? [:]
                    values["binding"] = value == "auto" ? nil : .string(value)
                    target.props = values.isEmpty ? nil : values
                }
            })) {
                Text("Automatic").tag("auto")
                Text("Workspace").tag("workspace")
                Text("Focused page").tag("focused")
                ForEach(state.sections["pages"]?["all"]?.array ?? [], id: \.self) { page in
                    Text(page["title"]?.string ?? "Page").tag(page["id"]?.string ?? "")
                }
            }
        }
        if !node.children.isEmpty {
            section("Over Pages") {
                HStack {
                    ForEach(node.children.filter(\.isPanel)) { panel in
                        Button(pagePanelTitle(panel)) { reveal(panel.id) }
                    }
                }
                .controlSize(.small)
            }
        }
        section("Page Behavior") {
            Text("Password autofill, passkeys, and video speed preferences live in General Settings.")
                .font(.caption).foregroundStyle(.secondary)
            HStack(spacing: 8) {
                Button("Open General Settings…", action: onOpenGeneralSettings).controlSize(.small)
                Button("Saved Passwords…", action: onOpenPasswords).controlSize(.small)
            }
        }
    }

    /// A page panel's frame on the reference page: inside the WebView, from its top left.
    private func pageRect(of id: String) -> CGRect? {
        guard let web = draft.webView.flatMap({ frame(of: $0.id) }), let rect = frame(of: id) else { return nil }
        return rect.offsetBy(dx: -web.minX, dy: -web.minY)
    }

    private func pagePositions(for node: LayoutNode) -> [String] {
        PageContentLayout.anchor(of: node) == .video
            ? ["Top left", "Top right", "Bottom left", "Bottom right"]
            : ["Below field", "Above field"]
    }

    private func pageAnchor(of rect: CGRect, video: Bool) -> String {
        if !video { return rect.maxY <= PageContentLayout.field.minY ? "Above field" : "Below field" }
        let reference = PageContentLayout.video
        let vertical = rect.midY < reference.midY ? "Top" : "Bottom"
        let horizontal = rect.midX < reference.midX ? "left" : "right"
        return vertical + " " + horizontal
    }

    private func setPageAnchor(_ anchor: String, of id: String, rect: CGRect, video: Bool) {
        var target = rect
        if video {
            let reference = PageContentLayout.video
            target.origin.x = anchor.hasSuffix("left") ? reference.minX + 10 : reference.maxX - rect.width - 10
            target.origin.y = anchor.hasPrefix("Top") ? reference.minY + 10 : reference.maxY - rect.height - 10
        } else {
            let field = PageContentLayout.field
            target.origin.y = anchor == "Above field" ? field.minY - 4 - rect.height : field.maxY + 4
        }
        draft.update(id) { $0.layout = Placement(left: target.minX, top: target.minY, width: target.width, height: target.height) }
    }

    /// A page panel as the editor holds it: pinned to the WebView's top left.
    private func normalizedPagePanel(_ panel: LayoutNode) -> LayoutNode {
        let reference = CGRect(origin: .zero, size: PageContentLayout.canvasSize)
        let rect = panel.layout.rect(in: reference, natural: natural(panel))
        var panel = panel
        panel.layout = Placement(left: rect.minX, top: rect.minY, width: rect.width, height: rect.height)
        return panel
    }

    private func standardPanel(_ id: String) -> LayoutNode? {
        guard let key = draft.placements.first(where: { $0.value == id })?.key else { return nil }
        for source in store.userComponents {
            if let placement = source.placements.first(where: { source.type + ":" + $0.node.id == key }) {
                return placement.node.instantiated(as: id, keepingSlots: true)
            }
        }
        return nil
    }

    private func resetPagePanel(_ id: String) {
        guard let standard = standardPanel(id) else { return }
        draft.update(id) { $0 = normalizedPagePanel(standard) }
        if let selection, draft.node(selection) == nil { select(id) }
    }

    private var zoomPreviewPicker: some View {
        section("Preview") {
            Picker("Zoom preview", selection: $previewZoomIn) {
                Text("Zoom in").tag(true)
                Text("Zoom out").tag(false)
            }
            .labelsHidden().pickerStyle(.segmented)
        }
    }

    /// A panel's hover zone or button, selected on its own.
    @ViewBuilder
    private func triggerInspector(_ node: LayoutNode) -> some View {
        if let owner = node.triggerOwnerID.flatMap(draft.node) {
            Text(node.role == .hover
                 ? "Hovering here opens \(panelTitle(owner)). It stays inside the panel, so moving onto the panel keeps it open."
                 : "Clicking this opens and closes \(panelTitle(owner)).")
                .font(.callout).foregroundStyle(.secondary)
            Button("Panel Settings") { reveal(owner.id, panelGroup: true) }.controlSize(.small)
        }
    }

    private func triggerToggle(_ node: LayoutNode, _ trigger: PanelSettings.Trigger, _ title: String) -> some View {
        Toggle(title, isOn: Binding(
            get: { node.settings.triggers.contains(trigger) },
            set: { on in updateTriggers(node) { if on { $0.triggers.insert(trigger) } else { $0.triggers.remove(trigger) } } }))
            .toggleStyle(.checkbox)
    }

    /// Changes what opens a panel, adding the hover zone or button it now needs. A panel that opens on
    /// demand sits in the window, so its button can sit in the panel it came from.
    private func updateTriggers(_ node: LayoutNode, _ change: (inout PanelSettings) -> Void) {
        let host = draft.parent(of: node.id)?.id
        let button = frame(of: node.id).map { buttonPlacement(beside: $0, in: area(of: host)) }
        var next = node.settings
        change(&next)
        if !next.alwaysShowing, host != nil {
            move(node.id, into: nil)
            isPanelGroupSelected = true
        }
        updatePanel(node.id, change)
        draft.ensureTriggers(for: node.id, hoverEdge: slideEdge(of: node), buttonHost: host, buttonLayout: button)
    }

    /// The edge a panel slides in from: the one it names, or the window edge it sits nearest.
    private func slideEdge(of node: LayoutNode) -> PanelEdge {
        if let edge = node.settings.slideFrom { return edge }
        guard let rect = frame(of: node.id) else { return .left }
        return ComponentMotion.edge(nil, rect: rect, in: windowSize)
    }

    private func buttonPlacement(beside rect: CGRect, in bounds: CGRect) -> Placement {
        let x = rect.maxX + 34 <= bounds.maxX ? rect.maxX + 20 : rect.minX - 20
        let button = centred(CGSize(width: 28, height: 28), at: CGPoint(x: x, y: rect.minY + 14), in: bounds)
        var placement = Placement()
        placement.place(button, in: bounds)
        return placement
    }

    private func updatePanel(_ id: String, _ change: (inout PanelSettings) -> Void) {
        draft.update(id) { node in
            var settings = node.settings
            change(&settings)
            if settings != node.panel { node.panel = settings }
        }
    }

    /// A strip along one edge of the window's content.
    private func edgeStrip(_ edge: PanelEdge, thickness: CGFloat) -> CGRect {
        let b = contentBounds
        return switch edge {
        case .left: CGRect(x: b.minX, y: b.minY, width: thickness, height: b.height)
        case .right: CGRect(x: b.maxX - thickness, y: b.minY, width: thickness, height: b.height)
        case .top: CGRect(x: b.minX, y: b.minY, width: b.width, height: thickness)
        case .bottom: CGRect(x: b.minX, y: b.maxY - thickness, width: b.width, height: thickness)
        }
    }

    @ViewBuilder
    private func componentInspector(_ node: LayoutNode) -> some View {
        if node.isInstance {
            instanceSettings(node)
        } else {
            componentSettings(node.type)
        }
        if let source = definition(for: node.type)?.source {
            ComponentFileMenu(store: store, source: source)
        }
        if let error = runtime.errors[node.name] ?? runtime.errors[node.type] {
            Label(error, systemImage: "exclamationmark.triangle")
                .font(.caption).foregroundStyle(.orange).textSelection(.enabled)
        }
    }

    @ViewBuilder
    private func componentInspector(_ name: String) -> some View {
        componentSettings(name)
        if let source = definition(for: name)?.source {
            ComponentFileMenu(store: store, source: source)
        }
        if let error = runtime.errors[name] {
            Label(error, systemImage: "exclamationmark.triangle")
                .font(.caption).foregroundStyle(.orange).textSelection(.enabled)
        }
    }

    /// The settings for one placed instance of an instanced component, stored on the node itself.
    @ViewBuilder
    private func instanceSettings(_ node: LayoutNode) -> some View {
        if let definition = definition(for: node.type) {
            let resolved = definition.resolved(draft.values(for: node))
            DisclosureGroup("Shared defaults for " + definition.title) {
                componentSettings(node.type)
            }
            Text("This instance").font(.subheadline.weight(.semibold))
            let isInputField = fieldInputRole(node) != nil
            ForEach(definition.props.filter(\.isComponentSetting)) { prop in
                if isInputField && prop.name == "input" && resolved["content"]?.string != "input" {
                    EmptyView()
                } else if isInputField && prop.name == "linked" && resolved["content"]?.string == "find" {
                    EmptyView()
                } else if isInputField && prop.name == "linked" {
                    linkedListPicker(for: node, prop: prop)
                } else {
                    PropControl(spec: prop, value: propBinding(prop, of: node, keepsInstance: true))
                }
            }
        }
    }

    /// Picker for a Field's `linked` prop: lets the user pick a placed provided list instead of typing `list:...`.
    @ViewBuilder
    private func linkedListPicker(for field: LayoutNode, prop: PropSpec) -> some View {
        let current = draft.values(for: field)[prop.name]?.string ?? prop.defaultValue.string ?? ""
        let providedLists = draft.allNodes.filter { $0.isList && $0.listSettings.source == .component }
        let uniqueByName: [(name: String, label: String, list: LayoutNode)] = {
            var seen = Set<String>()
            var result: [(String, String, LayoutNode)] = []
            for list in providedLists {
                let name = list.listSettings.name
                guard seen.insert(name).inserted else { continue }
                let base = title(of: list)
                let label = draft.ancestors(of: list.id).last(where: \.isPanel).map { "\(base) (in \(panelTitle($0)))" } ?? base
                result.append((name, label, list))
            }
            return result
        }()
        VStack(alignment: .leading, spacing: 4) {
            Picker("Steers list", selection: Binding(
                get: { current },
                set: { chosen in
                    draft.update(field.id) { target in
                        var props = target.props ?? [:]
                        props[prop.name] = chosen.isEmpty ? nil : .string(chosen)
                        target.props = props
                    }
                    // Also bind the chosen list's first input to this field when wiring from the Field side.
                    if !chosen.isEmpty,
                       let match = providedLists.first(where: { $0.listSettings.name == chosen }),
                       let spec = provider(of: match),
                       let firstInput = spec.inputs.first {
                        bindInput(firstInput.name, of: match.id, to: .field(field.id), provider: spec)
                    } else {
                        recordDraftChange(coalesce: false)
                    }
                })) {
                Text("None").tag("")
                if !uniqueByName.isEmpty {
                    Divider()
                    ForEach(uniqueByName, id: \.name) { entry in
                        Text(entry.label).tag(entry.name)
                    }
                }
                if !current.isEmpty, !uniqueByName.contains(where: { $0.name == current }) {
                    Divider()
                    Text(current).tag(current)
                }
            }
        }
    }

    /// The settings a component's file declares.
    @ViewBuilder
    private func componentSettings(_ name: String) -> some View {
        if let definition = definition(for: name) {
            ForEach(definition.props.filter(\.isComponentSetting)) { prop in
                PropControl(spec: prop, value: Binding(
                    get: { draft.props(of: name)[prop.name] ?? prop.defaultValue },
                    set: { value in
                        var props = draft.props(of: name)
                        props[prop.name] = value == prop.defaultValue ? nil : value
                        draft.props[name] = props.isEmpty ? nil : props
                    }))
            }
        }
    }

    /// A node's own value for `prop`, which goes back to the default by removing it. With
    /// `keepsInstance`, its props stay non-nil when emptied, so the node stays an instance.
    private func propBinding(_ prop: PropSpec, of node: LayoutNode, keepsInstance: Bool, sharedType: String? = nil) -> Binding<JSONValue> {
        Binding(
            get: { node.props?[prop.name] ?? draft.props(of: sharedType ?? node.type)[prop.name] ?? prop.defaultValue },
            set: { value in
                let inherited = draft.props(of: sharedType ?? node.type)[prop.name] ?? prop.defaultValue
                draft.update(node.id) { target in
                    var props = target.props ?? [:]
                    props[prop.name] = value == inherited ? nil : value
                    target.props = props.isEmpty && !keepsInstance ? nil : props
                }
            })
    }

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.subheadline.weight(.semibold))
            content()
        }
    }

    /// Whether a node can go into a panel or back out to the window.
    private func canMove(_ node: LayoutNode) -> Bool {
        node.role != .hover && !(node.isPanel && !node.settings.alwaysShowing)
            && !node.isStacked && !node.isItemPart && !isInPage(node)
            && (draft.parent(of: node.id) != nil || !panels(accepting: node).isEmpty)
    }

    /// The page panels and their lists stay; items are one per kind and stay too.
    private func canDelete(_ node: LayoutNode) -> Bool {
        !node.isItem && node.triggerOwnerID == nil && !(isInPage(node) && (node.isPanel || node.isList))
    }

    /// Panels a node could move into: not itself, nor one inside it, nor the one it's in.
    private func panels(accepting node: LayoutNode) -> [LayoutNode] {
        let inside = Set(node.flattened.map(\.id))
        let parent = draft.parent(of: node.id)?.id
        let owners = Set(node.flattened.compactMap(\.triggerOwnerID))
        let page = pageContentIDs
        return draft.panels.filter { panel in
            !page.contains(panel.id) && !inside.contains(panel.id) && panel.id != parent && !owners.contains(panel.id)
                && !draft.ancestors(of: panel.id).contains { owners.contains($0.id) }
        }
    }

    private func moveMenu(_ node: LayoutNode) -> some View {
        Menu("Move To") {
            if draft.parent(of: node.id) != nil {
                Button("Window") { move(node.id, into: nil) }
            }
            ForEach(panels(accepting: node)) { panel in
                Button(panelTitle(panel)) { move(node.id, into: panel.id) }
            }
        }
    }

    // MARK: Geometry

    /// What a name opens, looking panels up in the draft.
    private func definition(for name: String) -> ComponentDefinition? {
        LayoutStore.definition(for: name, in: draft, components: store.userComponents)
    }

    private var windowFrames: WindowFrames {
        let key = EditorCache.FramesKey(draft: draft, sourcesRevision: store.sourcesRevision, bounds: contentBounds, hidden: hiddenViews,
                                        emptyLists: emptyListExamples, soloItems: soloItems)
        if let cached = cache.frames, cache.framesKey == key, runtime.arrangements.isEmpty { return cached }
        let frames = WindowFrames(draft, in: contentBounds, hidden: key.hidden, emptyLists: emptyListExamples,
                                  soloItems: key.soloItems, arrangements: runtime.arrangements) { natural($0) }
        cache.framesKey = key
        cache.frames = frames
        return frames
    }

    private func natural(_ node: LayoutNode) -> CGSize {
        definition(for: node.name)?.natural(node.role) ?? CGSize(width: 240, height: 200)
    }

    /// Where a node is, in window points.
    private func frame(of id: String) -> CGRect? {
        windowFrames.frames[id]
    }

    /// The area things are placed in: a panel's frame, or the window's content when `panel` is nil.
    private func area(of panel: String?) -> CGRect {
        panel.flatMap { frame(of: $0) } ?? contentBounds
    }

    /// Whether a node sits at the level being edited: in the window, or in the panel zoomed into.
    private func isAtCurrentLevel(_ id: String) -> Bool {
        draft.parent(of: id)?.id == focus
    }

    /// The renderer's settings for the preview: the draft's props and panels, and buttons that do nothing.
    private var previewEnvironment: LayoutEnvironment {
        let input = renderInput
        var environment = self.environment
        let draft = self.draft
        let components = store.userComponents
        environment.definition = { LayoutStore.definition(for: $0, in: draft, components: components) }
        environment.props = input.props
        environment.trees = runtime.trees
        environment.local = Dictionary(uniqueKeysWithValues: input.sources.keys.map { ($0, runtime.localState($0)) })
        environment.errors = runtime.errors
        environment.perform = { _, _, _, _, _ in }
        environment.setLocal = { _, _, _ in }
        environment.isActive = { _ in false }
        environment.hold = { _, _ in }
        environment.showsFinishedDownload = showsFinishedDownload
        return environment
    }

    /// Selection reveals the physical containers of a layer. A popup's button may live in a
    /// different panel from its body, even though Layers groups the two together.
    private var hiddenViews: Set<String> {
        let key = EditorCache.HiddenKey(draft: draft, sourcesRevision: store.sourcesRevision, selection: selection, focus: focus,
                                        shown: shownLayers, hidden: hiddenLayers, emptyLists: emptyListExamples)
        if let cached = cache.hidden, cache.hiddenKey == key { return cached }
        let active = Set((path(to: selection) + path(to: focus)).map(\.id))
        let solo = soloItems
        var hidden: Set<String> = []
        func visit(_ node: LayoutNode) {
            let needsSelection = !shownLayers.contains(node.id) && opensOnDemand(node)
            let closed = needsSelection && !active.contains(node.id)
            if closed || hiddenLayers.contains(node.id) || !draft.triggerIsEnabled(node) {
                hidden.formUnion(node.flattened.map(\.id))
                return
            }
            // A list shows the rows its example has: its sections for that, and its items unless it's empty.
            let stacked = node.isList
                ? Set(WindowFrames.stack(node, hasItems: !emptyListExamples.contains(node.id), only: solo[node.id]).map(\.id)) : nil
            for child in node.children {
                if let stacked, !stacked.contains(child.id) {
                    hidden.formUnion(child.flattened.map(\.id))
                } else {
                    visit(child)
                }
            }
        }
        for node in draft.root { visit(node) }
        cache.hiddenKey = key
        cache.hidden = hidden
        return hidden
    }

    /// Hover areas to draw: those at the level being edited, and in the window, the zones inside panels.
    private var visibleZones: [LayoutNode] {
        let hidden = hiddenViews
        return draft.allNodes.filter { node in
            node.role == .hover && !hidden.contains(node.id)
                && (draft.parent(of: node.id)?.id == focus || (focus == nil && node.triggerOwnerID != nil))
        }
    }

    /// In the window, a click on a zone inside a panel picks the panel, so double-clicking zooms into it.
    private func zoneOwner(at point: CGPoint) -> LayoutNode? {
        guard focus == nil, let transform = currentTransform else { return nil }
        let zone = visibleZones.last { node in
            node.triggerOwnerID != nil && frame(of: node.id).map {
                zoneRect(transform.local($0)).contains(transform.local(point))
            } == true
        }
        return zone?.triggerOwnerID.flatMap(draft.node)
    }

    /// Hover areas are often a few points thick, so draw them at least 10 points across.
    private func zoneRect(_ rect: CGRect) -> CGRect {
        var rect = rect
        if rect.width < 10 { rect = rect.insetBy(dx: (rect.width - 10) / 2, dy: 0) }
        if rect.height < 10 { rect = rect.insetBy(dx: 0, dy: (rect.height - 10) / 2) }
        return rect
    }

    private struct Handle {
        var edges: Set<PanelEdge>
        var point: CGPoint
    }

    /// Resize handles for something placed at the level being edited, in window points.
    private func handles(for id: String) -> [Handle] {
        guard isAtCurrentLevel(id), let rect = frame(of: id), let node = draft.node(id) else { return [] }
        // An item or section sits in its list's stack and spans it, so only its size along the list changes.
        if node.isStacked {
            let edge: PanelEdge = switch draft.parent(of: id)?.listSettings.grow {
            case .up: .top
            case .right: .right
            default: .bottom
            }
            return [Handle(edges: [edge], point: point(on: edge, of: rect))]
        }
        if let side = node.layout.attach {
            let inner: PanelEdge = switch side { case .left: .right; case .right: .left; case .top: .bottom; case .bottom: .top }
            return [Handle(edges: [inner], point: point(on: inner, of: rect))]
        }
        let corners: [Handle] = [
            Handle(edges: [.left, .top], point: CGPoint(x: rect.minX, y: rect.minY)),
            Handle(edges: [.right, .top], point: CGPoint(x: rect.maxX, y: rect.minY)),
            Handle(edges: [.left, .bottom], point: CGPoint(x: rect.minX, y: rect.maxY)),
            Handle(edges: [.right, .bottom], point: CGPoint(x: rect.maxX, y: rect.maxY)),
        ]
        return corners + PanelEdge.allCases.map { Handle(edges: [$0], point: point(on: $0, of: rect)) }
    }

    private func point(on edge: PanelEdge, of rect: CGRect) -> CGPoint {
        switch edge {
        case .left: CGPoint(x: rect.minX, y: rect.midY)
        case .right: CGPoint(x: rect.maxX, y: rect.midY)
        case .top: CGPoint(x: rect.midX, y: rect.minY)
        case .bottom: CGPoint(x: rect.midX, y: rect.maxY)
        }
    }

    /// What a click can select at the level being edited, frontmost first: hover areas,
    /// visible components and panels, then the WebView.
    private var selectableNodes: [LayoutNode] {
        let hidden = hiddenViews
        let level = draft.children(of: focus).filter { !hidden.contains($0.id) }
        let visible = level.filter { $0.role != .hover && $0.type != LayoutDocument.webViewType }
        return level.filter { $0.role == .hover }.reversed()
            + visible.reversed()
            + level.filter { $0.type == LayoutDocument.webViewType }
    }

    private func contains(_ point: CGPoint, in node: LayoutNode) -> Bool {
        guard let rect = frame(of: node.id) else { return false }
        if node.role == .hover, let transform = currentTransform {
            return zoneRect(transform.local(rect)).contains(transform.local(point))
        }
        return rect.contains(point)
    }

    private func dropTarget(for item: PlaceItem, at point: CGPoint, moving id: String?) -> DropTarget? {
        let area = area(of: focus)
        guard area.insetBy(dx: -40, dy: -40).contains(point) else { return nil }
        if item.type == LayoutDocument.webViewType { return .free(area) }
        let presetSize: CGSize? = item.preset.map { preset in
            let base = definition(for: item.type)?.natural(item.role) ?? CGSize(width: 240, height: 200)
            return CGSize(width: preset.width ?? base.width, height: preset.height ?? base.height)
        }
        let size = id.flatMap { draft.node($0)?.layout.attach == nil ? frame(of: $0)?.size : nil }
            ?? presetSize
            ?? definition(for: item.type)?.natural(item.role) ?? CGSize(width: 240, height: 200)
        if focus == nil, item.role == .view, let web = windowFrames.webView, !web.contains(point), contentBounds.contains(point),
           !NSEvent.modifierFlags.contains(.option) {
            if point.x < web.minX { return .attach(.left) }
            if point.x > web.maxX { return .attach(.right) }
            return .attach(point.y < web.minY ? .top : .bottom)
        }
        // A new hover area runs along the edge its component or panel names.
        if focus == nil, id == nil, item.role == .hover, let hover = definition(for: item.type)?.activator(.hover),
           let edge = hover.edge {
            return .free(edgeStrip(edge, thickness: CGFloat(hover.size ?? 6)))
        }
        return .free(centred(size, at: point, in: area))
    }

    private func centred(_ size: CGSize, at point: CGPoint, in area: CGRect) -> CGRect {
        let w = min(size.width, area.width), h = min(size.height, area.height)
        return CGRect(x: min(max(area.minX, point.x - w / 2), area.maxX - w),
                      y: min(max(area.minY, point.y - h / 2), area.maxY - h), width: w, height: h)
    }

    // MARK: Gestures

    private var editorGesture: some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .named(EditorRegion.space))
            .onChanged { value in
                if interaction == nil {
                    guard hypot(value.translation.width, value.translation.height) > 3 else { return }
                    lastTap = nil
                    recordDraftChange()
                    dragRevision = store.externalRevision
                    interaction = begin(at: value.startLocation) ?? .idle
                }
                pointer = value.location
                if let canvas = regions[.canvas], let transform = currentTransform {
                    let point = transform.window(value.location, canvasOrigin: canvas.origin)
                    update(point: point, translation: CGSize(width: value.translation.width / transform.scale,
                                                             height: value.translation.height / transform.scale),
                           inCanvas: canvas.contains(value.location), scale: transform.scale)
                }
            }
            .onEnded { value in
                if interaction == nil {
                    tap(at: value.location)
                } else if let dragRevision, dragRevision != store.externalRevision {
                    do {
                        try store.preserveConflict(draft)
                        loadFromStore()
                    } catch { saveError = error.localizedDescription }
                } else {
                    let original = draft
                    finish()
                    if (try? draft.validate()) == nil {
                        draft = original
                        select(nil)
                        saveError = "This container cannot accept that item."
                    }
                }
                dragRevision = nil
                interaction = nil
                recordDraftChange()
                target = nil
                pointer = nil
            }
    }

    private func windowPoint(_ point: CGPoint) -> CGPoint? {
        guard let canvas = regions[.canvas], canvas.contains(point), let transform = currentTransform else { return nil }
        return transform.window(point, canvasOrigin: canvas.origin)
    }

    private func item(at location: CGPoint) -> PlaceItem? {
        for (region, rect) in regions where rect.contains(location) {
            if case .item(let item) = region { return item }
        }
        return nil
    }

    private func begin(at location: CGPoint) -> Interaction? {
        if let item = item(at: location) { return .place(item) }
        guard let point = windowPoint(location), let transform = currentTransform else { return nil }
        guard let selection, isAtCurrentLevel(selection), let node = draft.node(selection), let rect = frame(of: selection) else { return nil }
        // Leave a draggable interior even when a small control is scaled down in the preview.
        let tolerance = min(7 / transform.scale, min(rect.width, rect.height) / 4)
        for handle in handles(for: selection) where hypot(point.x - handle.point.x, point.y - handle.point.y) <= tolerance {
            if let side = node.layout.attach, let web = draft.webView, let webRect = windowFrames.webView {
                return .resizeGap(webID: draft.ancestors(of: web.id).first?.id ?? web.id, side: side, start: webRect)
            }
            return .resize(id: selection, edges: handle.edges, start: rect)
        }
        guard contains(point, in: node), !node.isStacked else { return nil }
        return .move(id: node.id, item: PlaceItem(type: node.role == .hover ? node.type : node.name, role: node.role),
                     grab: CGSize(width: point.x - rect.minX, height: point.y - rect.minY), start: rect)
    }

    private func update(point: CGPoint, translation: CGSize, inCanvas: Bool, scale: CGFloat) {
        guard let interaction else { return }
        // Things move freely; holding Shift lines them up with edges and neighbours.
        let tolerance = NSEvent.modifierFlags.contains(.shift) ? 6 / scale : 0
        switch interaction {
        case .place(let item):
            let next = inCanvas ? dropTarget(for: item, at: point, moving: nil) : nil
            if next != target { target = next }
        case .move(let id, let item, let grab, let start):
            let next = inCanvas ? dropTarget(for: item, at: point, moving: id) : nil
            if let parent = draft.parent(of: id), parent.isPanel,
               parent.settings.flow != .free || parent.settings.layoutProvider != nil {
                target = nil
                guard inCanvas, let sibling = parent.children.first(where: {
                    $0.id != id && frame(of: $0.id)?.contains(point) == true
                }) else { return }
                let bounds = frame(of: sibling.id) ?? .zero
                let after = parent.settings.flow == .vertical ? point.y > bounds.midY : point.x > bounds.midX
                draft.update(parent.id) { panel in
                    guard let index = panel.children.firstIndex(where: { $0.id == id }) else { return }
                    let child = panel.children.remove(at: index)
                    let target = panel.children.firstIndex(where: { $0.id == sibling.id }) ?? panel.children.count
                    panel.children.insert(child, at: min(panel.children.count, target + (after ? 1 : 0)))
                }
                return
            }
            // It follows the pointer, unless it is about to fill a gap beside the WebView.
            if case .free = next, draft.node(id)?.layout.attach == nil {
                var rect = CGRect(origin: CGPoint(x: point.x - grab.width, y: point.y - grab.height), size: start.size)
                rect = snap(rect, edges: Set(PanelEdge.allCases), id: id, tolerance: tolerance, moving: true)
                setFrame(id, rect)
                if target != nil { target = nil }
            } else if next != target {
                target = next
            }
        case .resize(let id, let edges, let start) where draft.node(id)?.isStacked == true:
            let across = edges.contains(.right)
            let delta = edges.contains(.top) ? -translation.height : across ? translation.width : translation.height
            let height = Double(max(8, ((across ? start.width : start.height) + delta).rounded()))
            if draft.node(id)?.isItem == true { updateItem(id) { $0.height = max(16, height) } }
            else { updateSection(id) { $0.height = height } }
        case .resize(let id, let edges, let start):
            var rect = start
            if edges.contains(.left) { rect.origin.x += translation.width; rect.size.width -= translation.width }
            if edges.contains(.right) { rect.size.width += translation.width }
            if edges.contains(.top) { rect.origin.y += translation.height; rect.size.height -= translation.height }
            if edges.contains(.bottom) { rect.size.height += translation.height }
            rect = rect.standardized
            rect.size.width = max(2, rect.width)
            rect.size.height = max(2, rect.height)
            setFrame(id, snap(rect, edges: edges, id: id, tolerance: tolerance, moving: false))
        case .resizeGap(let webID, let side, let start):
            var web = start
            switch side {
            case .left: web.origin.x += translation.width; web.size.width -= translation.width
            case .right: web.size.width += translation.width
            case .top: web.origin.y += translation.height; web.size.height -= translation.height
            case .bottom: web.size.height += translation.height
            }
            web = web.standardized.intersection(contentBounds)
            guard web.width > 80, web.height > 80 else { return }
            draft.update(webID) { $0.layout.place(web, in: contentBounds) }
        case .idle:
            break
        }
    }

    private func finish() {
        guard let interaction, let target else { return }
        switch interaction {
        case .place(let item):
            var node = LayoutNode(type: item.type, role: item.role)
            if let template = definition(for: item.type)?.blueprint {
                let taken = Set(draft.allNodes.compactMap(\.slot))
                var placed = template.instantiated(as: node.id, keepingSlots: true)
                // Preserve each unique public slot on first placement. Repeated
                // instances remain editable without stealing a global connection.
                func prune(_ node: inout LayoutNode) {
                    if let slot = node.slot, taken.contains(slot) { node.slot = nil }
                    for index in node.children.indices { prune(&node.children[index]) }
                }
                prune(&placed)
                var package = LayoutDocument(root: [placed])
                package.installTemplates(store.userComponents)
                node = package.root[0]
                node.componentRef = item.type
                node.layout = Placement()
                drop(&node, at: target, into: focus)
                select(node.id)
                return
            }
            if let preset = item.preset, item.type != LayoutDocument.listType {
                node.title = preset.title
                node.props = preset.props
            } else if item.role == .view, definition(for: item.type)?.instanced == true {
                node.props = [:]
            }
            if item.type == LayoutDocument.webViewType {
                if focus == nil && draft.webViews.isEmpty {
                    node.layout = Placement(left: 0, top: 0, right: 0, bottom: 0)
                    draft.insert(node, at: 0)
                } else {
                    drop(&node, at: target, into: focus)
                }
            } else {
                if node.isPanel { node.panel = PanelSettings(title: newPanelTitle()) }
                if node.isList {
                    let source = item.preset?.props["source"]?.string.flatMap(ListSource.init) ?? .notices
                    let provider = item.preset?.props["provider"]?.string.flatMap { name in
                        definition(for: name)?.provider.map { (name: name, spec: $0) }
                    }
                    node = .list(source, provider: provider, id: node.id, layout: Placement(), components: store.userComponents)
                }
                if node.isSection {
                    // A section takes its place in the list's stack, so where it was dropped doesn't matter.
                    guard let list = focus.flatMap(draft.node), list.isList else { return }
                    let hasHeader = list.children.contains { $0.isSection && $0.sectionSettings.position == .above }
                    addSection(SectionSettings(show: .always, position: hasHeader ? .below : .above), to: list.id)
                    return
                }
                drop(&node, at: target, into: focus)
            }
            select(node.id)
        case .move(let id, _, _, _):
            guard var node = draft.remove(id) else { return }
            drop(&node, at: target, into: focus)
            select(id)
        default:
            break
        }
    }

    /// Puts a node where it was dropped: freely in a panel or the window, or into a gap beside the WebView.
    private func drop(_ node: inout LayoutNode, at target: DropTarget, into parent: String?) {
        switch target {
        case .free(let rect):
            if let owner = parent.flatMap(draft.node), owner.isPanel,
               owner.settings.flow != .free || owner.settings.layoutProvider != nil {
                node.layout = Placement(width: owner.settings.flow == .horizontal ? node.layout.width : nil,
                                        height: owner.settings.flow == .vertical ? node.layout.height : nil)
            } else {
                node.layout.place(rect, in: area(of: parent), pins: node.layout.attach == nil ? nil : [])
            }
            draft.insert(node, into: parent)
        case .attach(let side):
            node.layout = Placement(attach: side)
            draft.insert(node)
        }
    }

    private func newPanelTitle() -> String {
        let taken = Set(draft.panels.map(\.settings.title))
        if !taken.contains("Panel") { return "Panel" }
        return (2...).lazy.map { "Panel \($0)" }.first { !taken.contains($0) } ?? "Panel"
    }

    private func tap(at location: CGPoint) {
        if let item = item(at: location) {
            if item.type != LayoutDocument.webViewType { select(nil, component: item.type) }
            return
        }
        guard let point = windowPoint(location) else {
            if regions[.stage]?.contains(location) == true { select(nil); lastTap = nil }
            return
        }
        if selection == nil && component != nil {
            select(nil)
            lastTap = nil
            return
        }
        let hit: LayoutNode?
        if let selection, isAtCurrentLevel(selection), let selected = draft.node(selection) {
            guard contains(point, in: selected) else {
                select(nil)
                lastTap = nil
                return
            }
            hit = selected
        } else {
            hit = selectableNodes.first { contains(point, in: $0) } ?? zoneOwner(at: point)
        }
        // A click outside the panel being edited zooms back out.
        if let focus, let rect = frame(of: focus), !rect.contains(point) {
            zoom(to: draft.parent(of: focus)?.id)
            select(focus)
            return
        }
        let now = Date()
        defer { lastTap = (hit?.id, now) }
        if let last = lastTap, last.id == hit?.id, now.timeIntervalSince(last.time) < 0.35, let hit {
            if let id = hit.triggerOwnerID { reveal(id) }
            else if hit.role == .hover {
                // Show what a hover area opens.
                if let view = draft.view(of: hit.type) { reveal(view.id) } else { select(nil, component: hit.type) }
            } else if canEditInside(hit) {
                zoom(to: hit.id)
                select(nil)
            } else if let source = definition(for: hit.name)?.source {
                NSWorkspace.shared.open(source)
            }
            return
        }
        if selection != hit?.id { select(hit?.id) }
    }

    /// Lines up a rectangle with the edges of the area it's in and everything else placed there.
    private func snap(_ rect: CGRect, edges: Set<PanelEdge>, id: String, tolerance: CGFloat, moving: Bool) -> CGRect {
        let parent = draft.parent(of: id)?.id
        let slot = videoBounds(for: id) ?? area(of: parent)
        guard tolerance > 0 else {
            if moving {
                return CGRect(x: min(max(slot.minX, rect.minX), slot.maxX - rect.width),
                              y: min(max(slot.minY, rect.minY), slot.maxY - rect.height),
                              width: rect.width, height: rect.height)
            }
            return rect.intersection(slot)
        }
        let hidden = hiddenViews
        let frames = windowFrames.frames
        let others = draft.children(of: parent).filter { $0.id != id && !hidden.contains($0.id) }.compactMap { frames[$0.id] }
        let xs = [slot.minX, slot.maxX] + others.flatMap { [$0.minX, $0.maxX] }
        let ys = [slot.minY, slot.maxY] + others.flatMap { [$0.minY, $0.maxY] }
        func nearest(_ value: CGFloat, _ lines: [CGFloat]) -> CGFloat? {
            lines.min { abs($0 - value) < abs($1 - value) }.flatMap { abs($0 - value) < tolerance ? $0 : nil }
        }
        var rect = rect
        if moving {
            if let x = nearest(rect.minX, xs) { rect.origin.x = x }
            else if let x = nearest(rect.maxX, xs) { rect.origin.x = x - rect.width }
            if let y = nearest(rect.minY, ys) { rect.origin.y = y }
            else if let y = nearest(rect.maxY, ys) { rect.origin.y = y - rect.height }
            rect.origin.x = min(max(slot.minX, rect.minX), slot.maxX - rect.width)
            rect.origin.y = min(max(slot.minY, rect.minY), slot.maxY - rect.height)
        } else {
            if edges.contains(.left), let x = nearest(rect.minX, xs) { rect.size.width += rect.minX - x; rect.origin.x = x }
            if edges.contains(.right), let x = nearest(rect.maxX, xs) { rect.size.width = x - rect.minX }
            if edges.contains(.top), let y = nearest(rect.minY, ys) { rect.size.height += rect.minY - y; rect.origin.y = y }
            if edges.contains(.bottom), let y = nearest(rect.maxY, ys) { rect.size.height = y - rect.minY }
            rect = rect.intersection(slot)
        }
        return rect
    }

    /// The example video, in window points, when `id` is a video-anchored overlay panel: it stays over the video.
    private func videoBounds(for id: String) -> CGRect? {
        guard let node = draft.node(id), isPagePanel(node), PageContentLayout.anchor(of: node) == .video,
              let web = draft.webView.flatMap({ frame(of: $0.id) }) else { return nil }
        return PageContentLayout.video.offsetBy(dx: web.minX, dy: web.minY)
    }

    /// Places a node at a window rectangle, keeping which edges of its panel or the window it's pinned to.
    private func setFrame(_ id: String, _ rect: CGRect) {
        let parent = draft.parent(of: id)
        if let parent, parent.isPanel, parent.settings.flow != .free || parent.settings.layoutProvider != nil {
            guard parent.settings.layoutProvider == nil else { return }
            draft.update(id) { child in
                if parent.settings.flow == .horizontal { child.layout.width = rect.width.rounded() }
                if parent.settings.flow == .vertical { child.layout.height = rect.height.rounded() }
            }
            return
        }
        let area = area(of: parent?.id)
        draft.update(id) { node in
            var layout = node.layout
            layout.place(rect, in: area)
            if layout != node.layout { node.layout = layout }
        }
    }

    // MARK: Editing

    private static let pasteboardType = NSPasteboard.PasteboardType("com.ryankuah.aria.layout-component")

    /// Makes the change since the last step a step of its own, and applies it.
    /// Continuous inspector edits (typing, slider drags) coalesce within 0.45 s so they don't burn undo steps or hammer disk.
    private func recordDraftChange(coalesce: Bool = false) {
        guard draft != historyBase else { return }
        let now = Date()
        var steps = history.entry(for: profileID)
        let shouldCoalesce = coalesce && !steps.undo.isEmpty && now.timeIntervalSince(lastUndoPushTime) < 0.45
        if !shouldCoalesce {
            steps.undo.append(historyBase)
            steps.redo.removeAll()
            history.update(steps, for: profileID)
        }
        lastUndoPushTime = now
        historyBase = draft
        apply(debounceDisk: coalesce)
    }

    private func undo() {
        recordDraftChange(coalesce: false)
        var steps = history.entry(for: profileID)
        guard let previous = steps.undo.popLast() else { return }
        steps.redo.append(draft)
        history.update(steps, for: profileID)
        lastUndoPushTime = .distantPast
        historyBase = previous
        draft = previous
        apply(debounceDisk: false)
    }

    private func redo() {
        var steps = history.entry(for: profileID)
        guard let next = steps.redo.popLast() else { return }
        steps.undo.append(draft)
        history.update(steps, for: profileID)
        lastUndoPushTime = .distantPast
        historyBase = next
        draft = next
        apply(debounceDisk: false)
    }

    /// Saves the unified layout document (`ui-config.json`, including WebView page overlay panels).
    private func apply(allowOverwriteAfterBackup: Bool = false, debounceDisk: Bool = false) {
        do {
            try draft.validate()
            if draft != store.document || allowOverwriteAfterBackup {
                try store.save(draft, allowOverwriteAfterBackup: allowOverwriteAfterBackup,
                               debounceDisk: debounceDisk && !allowOverwriteAfterBackup)
            }
            saveError = nil
        } catch {
            saveError = error.localizedDescription
        }
    }

    private func handleShortcut(_ key: String) -> Bool {
        guard interaction == nil else { return false }
        let board = NSPasteboard.general
        switch key {
        case "c":
            guard let selection, var layer = draft.node(selection), let size = frame(of: selection)?.size else { return false }
            // Page overlay panels belong to their host. Parts in their rows can still be copied.
            if isInPage(layer) && !layer.isItemPart { NSSound.beep(); return true }
            if isWebView(layer) { layer.children = [] }
            let item = LayoutClipboardItem(layer: layer, document: draft, profileID: profileID, size: size)
            guard let data = try? JSONEncoder().encode(item) else { return false }
            board.clearContents()
            return board.setData(data, forType: Self.pasteboardType)
        case "v":
            guard let data = board.data(forType: Self.pasteboardType),
                  let item = try? JSONDecoder().decode(LayoutClipboardItem.self, from: data) else { return false }
            let layer = item.layer
            let needsWindow = layer.role == .hover
                || (layer.isPanel && !layer.settings.alwaysShowing)
            let parent = needsWindow ? nil : focus
            // Only a row's parts go into the page panels, and only into a row that shows them.
            if let parent, let host = draft.node(parent), isWebView(host) || isInPage(host) {
                let list = draft.parent(of: parent)
                guard host.isItem, layer.isItemPart,
                      list?.listSettings.source.parts(for: host.itemSettings.kind, provider: list.flatMap(provider(of:))).contains(layer.type) == true else {
                    NSSound.beep()
                    return true
                }
            }
            let bounds = area(of: parent)
            var placement = layer.layout
            if layer.type != LayoutDocument.webViewType {
                let previous = lastPaste.flatMap { paste in
                    paste.changeCount == board.changeCount && draft.parent(of: paste.id)?.id == parent ? frame(of: paste.id) : nil
                }
                let rect = previous ?? placement.rect(in: bounds, natural: item.size)
                placement.place(centred(rect.size, at: CGPoint(x: rect.midX + 12, y: rect.midY + 12), in: bounds), in: bounds)
            }
            guard let id = item.paste(into: &draft, parent: parent, placement: placement, profileID: profileID) else {
                NSSound.beep()
                return true
            }
            lastPaste = (id, board.changeCount)
            reveal(id, panelGroup: layer.isPanel)
            recordDraftChange()
            return true
        case "z":
            undo()
            return true
        case "⇧z":
            redo()
            return true
        default:
            return false
        }
    }

    private func select(_ id: String?, component: String? = nil, panelGroup: Bool = false) {
        if let id { showInExample(id) }
        selection = id
        // Unfold the rows around it in Layers, so the selection shows there.
        if let id {
            let path = path(to: id)
            hiddenLayers.subtract(path.map(\.id))
            var around = Set(path.dropLast().map(\.id))
            // A popup and its triggers may be listed under the panel that holds its button.
            for node in path {
                let owner = node.triggerOwnerID.flatMap(draft.node)
                if let owner { around.insert(owner.id) }
                if let host = layerHost(of: owner ?? node) {
                    around.formUnion(self.path(to: host.id).map(\.id))
                }
            }
            expandedLayers.formUnion(around)
        }
        isPanelGroupSelected = panelGroup
        self.component = id.flatMap { draft.node($0)?.name } ?? component
    }

    /// Selects a node, zooming to the panel that holds it so it can be moved there.
    private func reveal(_ id: String, panelGroup: Bool = false) {
        zoom(to: draft.parent(of: id)?.id)
        select(id, panelGroup: panelGroup)
    }

    private func zoom(to panel: String?) {
        hiddenLayers.subtract(path(to: panel).map(\.id))
        if let panel { showInExample(panel) }
        // Inside a list, its sections; inside an item, its parts come first in the library.
        let node = panel.flatMap(draft.node)
        if node?.isList == true { libraryTab = ComponentCatalogGroups.list }
        else if node?.isItem == true { libraryTab = ComponentCatalogGroups.parts }
        else if [ComponentCatalogGroups.list, ComponentCatalogGroups.parts].contains(libraryTab) { libraryTab = ComponentGroup.generic }
        guard panel != focus else { return }
        withAnimation(.easeInOut(duration: 0.28)) { focus = panel }
    }

    /// Moves a node into a panel, or out to the window, keeping it where it is on screen when it fits.
    private func move(_ id: String, into parent: String?) {
        var next = draft
        guard let rect = frame(of: id), var node = next.remove(id) else { return }
        let area = area(of: parent)
        let size = CGSize(width: min(rect.width, area.width), height: min(rect.height, area.height))
        let placed = CGRect(x: min(max(area.minX, rect.minX), area.maxX - size.width),
                            y: min(max(area.minY, rect.minY), area.maxY - size.height),
                            width: size.width, height: size.height)
        node.layout = Placement()
        node.layout.place(placed, in: area)
        next.insert(node, into: parent)
        guard (try? next.validate()) != nil else {
            saveError = "This container cannot accept that item."
            return
        }
        draft = next
        reveal(id)
    }

    private func delete(_ id: String) {
        guard let node = draft.node(id) else { return }
        // A list has one item for each kind it shows; they can be changed, but not taken out.
        guard canDelete(node) else { return }
        let owners = Set(node.flattened.filter(\.isPanel).map(\.id))
        // Keep buttons owned by other panels reachable if their physical host is removed.
        for trigger in node.flattened where trigger.triggerOwnerID.map({ !owners.contains($0) }) == true {
            move(trigger.id, into: nil)
        }
        draft.remove(id)
        for trigger in draft.allNodes where trigger.triggerOwnerID.map(owners.contains) == true {
            draft.remove(trigger.id)
        }
        if let focus, draft.node(focus) == nil { self.focus = nil }
        if selection.map({ draft.node($0) == nil }) ?? false { select(nil) }
    }

    /// Re-runs setup over the current layout, keeping its page overlays, as one undoable change.
    private func applySetup(_ choice: FeatureSetupChoice) async throws {
        try await store.applyFeatureSetup(
            features: choice.features, styleID: choice.styleID, providers: choice.providers, keepingPagePanelsFrom: draft
        )
        saveError = nil
        draft = store.document
        recordDraftChange(coalesce: false)
        resetLayerState()
        focus = nil
        select(nil)
        // A layout that couldn't be saved keeps the sheet open, showing why.
        if let saveError { throw CocoaError(.fileWriteUnknown, userInfo: [NSLocalizedDescriptionKey: saveError]) }
        showsStyles = false
    }
}

/// A panel's keybinds: each one, and a key cap that records another when clicked.
private struct PanelKeybindsField: View {
    @Binding var keybinds: [String]
    @State private var recording = false
    @State private var monitor: Any?
    @State private var message: String?
    @State private var recorderID = UUID()

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            FlowLayout(spacing: 6) {
                ForEach(keybinds, id: \.self) { keys in
                    HStack(spacing: 4) {
                        Text(KeyShortcut(keys)?.display ?? keys)
                            .font(.system(size: 11, weight: .semibold, design: .monospaced))
                            .foregroundStyle(KeyShortcut(keys) == nil ? Color.orange : .primary)
                        Button { keybinds.removeAll { $0 == keys } } label: { Image(systemName: "xmark.circle.fill") }
                            .buttonStyle(.plain).foregroundStyle(.secondary)
                            .accessibilityLabel("Remove \(keys)")
                    }
                    .padding(.horizontal, 8).padding(.vertical, 4)
                    .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
                }
                Button(recording ? "Press keys…" : "Add Shortcut") { recording ? stop() : start() }
                    .controlSize(.small)
            }
            if let message {
                Text(message).font(.caption).foregroundStyle(.orange)
            } else if let shadowed = shadowedBrowserKeybinds.first {
                Text("Shows the panel and still runs \(shadowed).").font(.caption).foregroundStyle(.secondary)
            }
        }
        .onDisappear { stop() }
    }

    /// Aria keybinds that share these shortcuts: the panel shows and the keybind runs too.
    private var shadowedBrowserKeybinds: [String] {
        let shortcuts = Set(keybinds.compactMap(KeyShortcut.init))
        return KeybindStore.shared.keybinds.filter { $0.shortcut.map(shortcuts.contains) == true }
            .map { KeybindCommandOption.label(for: $0.command, arg: $0.arg) }
    }

    private func start() {
        message = nil
        recording = true
        // Aria's own keybinds pause while this records.
        KeybindStore.shared.registerRecording(id: recorderID, windowNumber: NSApp.keyWindow?.windowNumber)
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == 53 { stop(); return nil }
            guard let keys = KeyShortcut.shortcutString(from: event), let shortcut = KeyShortcut(keys) else {
                message = "Use ⌘, ⌥ or ⌃ with one key."
                return nil
            }
            if AriaSDK.Policy.isReservedSystemShortcut(shortcut) {
                message = "\(shortcut.display) is reserved by macOS."
            } else if !keybinds.contains(where: { KeyShortcut($0) == shortcut }) {
                keybinds.append(keys)
            }
            stop()
            return nil
        }
    }

    private func stop() {
        recording = false
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        KeybindStore.shared.unregisterRecording(id: recorderID)
    }
}

/// A control generated from a prop declaration.
private struct PropControl: View {
    let spec: PropSpec
    @Binding var value: JSONValue

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            switch spec.kind {
            case .toggle:
                Toggle(spec.label, isOn: Binding(get: { value.bool ?? false }, set: { value = .bool($0) }))
            case .choice(let options):
                Picker(spec.label, selection: Binding(get: { value.string ?? options[0] }, set: { value = .string($0) })) {
                    ForEach(options, id: \.self) { Text($0.capitalized).tag($0) }
                }
            case .text:
                TextField(spec.label, text: Binding(get: { value.string ?? "" }, set: { value = .string($0) }))
                    .textFieldStyle(.roundedBorder)
            case .number(let low, let high, let step):
                Text(spec.label).font(.callout)
                HStack {
                    Slider(value: Binding(get: { value.number ?? low }, set: { value = .number(($0 / step).rounded() * step) }),
                           in: low...max(high, low + step))
                    TextField("", value: Binding(get: { value.number ?? low }, set: { value = .number(min(high, max(low, $0))) }),
                              format: .number)
                        .textFieldStyle(.roundedBorder).frame(width: 60)
                }
            }
        }
    }
}

/// Places views left to right, wrapping onto new rows when they run out of width.
private struct FlowLayout: Layout {
    var spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let frames = arrange(subviews, width: proposal.width ?? .infinity)
        let bounds = frames.reduce(CGRect.zero) { $0.union($1) }
        return CGSize(width: proposal.width ?? bounds.width, height: bounds.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (subview, frame) in zip(subviews, arrange(subviews, width: bounds.width)) {
            subview.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                          proposal: ProposedViewSize(frame.size))
        }
    }

    private func arrange(_ subviews: Subviews, width: CGFloat) -> [CGRect] {
        var frames: [CGRect] = []
        var x: CGFloat = 0, y: CGFloat = 0, row: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0 && x + size.width > width {
                x = 0
                y += row + spacing
                row = 0
            }
            frames.append(CGRect(origin: CGPoint(x: x, y: y), size: size))
            x += size.width + spacing
            row = max(row, size.height)
        }
        return frames
    }
}

/// What the editor works out from the draft, kept until what it depends on changes.
@MainActor
private final class EditorCache {
    struct FramesKey: Equatable {
        var draft: LayoutDocument
        var sourcesRevision: UInt64
        var bounds: CGRect
        var hidden: Set<String>
        var emptyLists: Set<String>
        var soloItems: [String: String]
    }

    struct HiddenKey: Equatable {
        var draft: LayoutDocument
        var sourcesRevision: UInt64
        var selection: String?
        var focus: String?
        var shown: Set<String>
        var hidden: Set<String>
        var emptyLists: Set<String>
    }

    struct RenderInputKey: Equatable {
        var draft: LayoutDocument
        var sourcesRevision: UInt64
        var state: RuntimeState
        var showsFinishedDownload: Bool
        var focus: String?
        var selection: String?
    }

    var framesKey: FramesKey?
    var frames: WindowFrames?
    var hiddenKey: HiddenKey?
    var hidden: Set<String>?
    var renderInputKey: RenderInputKey?
    var renderInput: RenderInput?
}

/// Something that can be dragged from the strip: the WebView, the traffic lights, a panel,
/// a component, or a hover area. `type` is what a new node gets, or the name a hover area opens.
private struct PlaceItem: Hashable {
    var type: String
    var role: LayoutNode.Role
    var preset: ComponentPreset? = nil
}

private enum Interaction: Equatable {
    case place(PlaceItem)
    case move(id: String, item: PlaceItem, grab: CGSize, start: CGRect)
    case resize(id: String, edges: Set<PanelEdge>, start: CGRect)
    /// Dragging the inner edge of a component that fills a gap moves the WebView's edge.
    case resizeGap(webID: String, side: PanelEdge, start: CGRect)
    /// A drag that began on nothing draggable.
    case idle

    var isDrag: Bool {
        switch self {
        case .place, .move: true
        default: false
        }
    }

    var dragged: PlaceItem? {
        switch self {
        case .place(let item), .move(_, let item, _, _): item
        default: nil
        }
    }

    var movedID: String? {
        if case .move(let id, _, _, _) = self { id } else { nil }
    }
}

private enum DropTarget: Equatable {
    case free(CGRect)
    case attach(PanelEdge)
}

private enum EditorRegion: Hashable {
    static let space = "AriaLayoutEditor"
    /// The space the canvas sits in, and the canvas itself.
    case stage, canvas, item(PlaceItem)
}

private struct EditorRegionFrames: PreferenceKey {
    static let defaultValue: [EditorRegion: CGRect] = [:]
    static func reduce(value: inout [EditorRegion: CGRect], nextValue: () -> [EditorRegion: CGRect]) {
        value.merge(nextValue()) { _, next in next }
    }
}

private extension View {
    func editorRegion(_ region: EditorRegion) -> some View {
        background {
            GeometryReader { proxy in
                Color.clear.preference(key: EditorRegionFrames.self,
                                       value: [region: proxy.frame(in: .named(EditorRegion.space))])
            }
        }
    }
}

/// Intercept editor shortcuts only in this window. AppKit keeps its standard editing
/// commands whenever a text field or a text selection owns the keyboard.
private struct LayoutEditorShortcuts: NSViewRepresentable {
    let handle: (String) -> Bool

    final class KeyView: NSView {
        var handle: ((String) -> Bool)?
        var monitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
                // ⌘ alone, or ⇧⌘, which the handler sees as "⇧" before the key.
                guard let self, let window = self.window, window.isKeyWindow, event.window === window,
                      !self.isHiddenOrHasHiddenAncestor, !(window.firstResponder is NSText),
                      modifiers == .command || modifiers == [.command, .shift],
                      let character = event.charactersIgnoringModifiers?.lowercased() else { return event }
                let key = (modifiers.contains(.shift) ? "⇧" : "") + character
                return self.handle?(key) == true ? nil : event
            }
        }
    }

    func makeNSView(context: Context) -> KeyView { KeyView() }
    func updateNSView(_ view: KeyView, context: Context) { view.handle = handle }
    static func dismantleNSView(_ view: KeyView, coordinator: ()) {
        if let monitor = view.monitor { NSEvent.removeMonitor(monitor); view.monitor = nil }
        view.handle = nil
    }
}

/// The page the editor shows in the WebView: a sign-in form and a video, where the reference layout has
/// them, so the autofill list and the video control can be placed against them.
private struct ExamplePage: View {
    private let ink = Color(white: 0.12)
    private let muted = Color(white: 0.45)
    private let line = Color(white: 0.8)

    var body: some View {
        let field = PageContentLayout.field
        let video = PageContentLayout.video
        ZStack(alignment: .topLeading) {
            Color.white
            Text("Sign in")
                .font(.system(size: 24, weight: .semibold))
                .foregroundStyle(ink)
                .offset(x: field.minX, y: field.minY - 72)
            label("Email or username").offset(x: field.minX, y: field.minY - 20)
            input("name@example.com", focused: true, frame: field)
            label("Password").offset(x: field.minX, y: field.maxY + 14)
            input("••••••••••", focused: false, frame: field.offsetBy(dx: 0, dy: field.height + 34))
            Text("Sign in")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: field.width, height: 32)
                .background(Color(red: 0.16, green: 0.38, blue: 0.86), in: RoundedRectangle(cornerRadius: 6))
                .offset(x: field.minX, y: field.maxY + 2 * field.height + 50)
            sampleVideo
                .frame(width: video.width, height: video.height)
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .offset(x: video.minX, y: video.minY)
            VStack(alignment: .leading, spacing: 8) {
                Text("How browsers paint").font(.system(size: 15, weight: .semibold)).foregroundStyle(ink)
                ForEach([1.0, 0.92, 0.66], id: \.self) { width in
                    Capsule().fill(line).frame(width: video.width * width, height: 6)
                }
            }
            .offset(x: video.minX, y: video.maxY + 16)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Example page with a sign-in form and a video")
    }

    private func label(_ text: String) -> some View {
        Text(text).font(.system(size: 12, weight: .medium)).foregroundStyle(muted)
    }

    private func input(_ text: String, focused: Bool, frame: CGRect) -> some View {
        Text(text)
            .font(.system(size: 13))
            .foregroundStyle(focused ? ink : muted)
            .padding(.horizontal, 9)
            .frame(width: frame.width, height: frame.height, alignment: .leading)
            .background(Color.white, in: RoundedRectangle(cornerRadius: 5))
            .overlay {
                RoundedRectangle(cornerRadius: 5)
                    .strokeBorder(focused ? Color(red: 0.16, green: 0.38, blue: 0.86) : line, lineWidth: focused ? 2 : 1)
            }
            .offset(x: frame.minX, y: frame.minY)
    }

    private var sampleVideo: some View {
        ZStack {
            LinearGradient(colors: [Color(red: 0.10, green: 0.17, blue: 0.24),
                                    Color(red: 0.28, green: 0.30, blue: 0.47),
                                    Color(red: 0.65, green: 0.40, blue: 0.34)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            Image(systemName: "play.fill").font(.system(size: 19, weight: .medium))
                .frame(width: 44, height: 44).background(.white.opacity(0.16), in: Circle())
            VStack {
                Spacer()
                HStack(spacing: 9) {
                    Image(systemName: "play.fill")
                    Capsule().fill(.white.opacity(0.35)).frame(height: 3)
                        .overlay(alignment: .leading) { Capsule().fill(.white).frame(width: 48, height: 3) }
                    Image(systemName: "speaker.wave.2.fill")
                }
                .font(.caption2).padding(11)
                .background(LinearGradient(colors: [.clear, .black.opacity(0.5)], startPoint: .top, endPoint: .bottom))
            }
        }
        .foregroundStyle(.white)
    }
}
