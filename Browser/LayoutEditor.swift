import SwiftUI

/// Preserves unsaved Layout Editor drafts per profile across Settings section switches and tab changes.
@MainActor
final class LayoutEditorDraftStore: ObservableObject {
    struct Entry {
        var draft: LayoutDocument
        var original: LayoutDocument
        var undoStack: [LayoutDocument] = []
    }

    @Published private var entries: [String: Entry] = [:]

    func entry(for key: String, document: LayoutDocument) -> Entry {
        entries[key] ?? Entry(draft: document, original: document)
    }

    func update(for profileID: String, draft: LayoutDocument, original: LayoutDocument, undoStack: [LayoutDocument]) {
        if draft != original {
            entries[profileID] = Entry(draft: draft, original: original, undoStack: undoStack)
        } else {
            entries.removeValue(forKey: profileID)
        }
    }

    func clear(for profileID: String) {
        entries.removeValue(forKey: profileID)
    }

    func hasUnsavedChanges(for profileID: String) -> Bool {
        entries[profileID] != nil
    }
}

/// The layout editor. Everything is placed freely: the WebView, the traffic lights,
/// components and panels in the window, and components inside panels. Double-clicking
/// a panel zooms in on it, so things can be placed inside it.
struct LayoutEditor: View {
    /// What's being laid out: the window, or what Aria draws over pages (the autofill list and the video control).
    enum Scope {
        case window, pageContent
    }

    @ObservedObject var store: LayoutStore
    var scope: Scope = .window
    let windowSize: CGSize
    /// The part of the window the layout can use.
    let contentBounds: CGRect
    let tab: BrowserTab?
    let initialSnapshot: NSImage?
    let profile: BrowserProfile
    private var profileID: String { profile.id }
    /// Where the draft is kept while Settings switches sections.
    private var draftKey: String { scope == .pageContent ? Self.pageContentDraftKey(profileID) : profileID }
    static func pageContentDraftKey(_ profileID: String) -> String { profileID + "|" + PageContentLayout.fileName }
    /// The saved document being edited.
    private var storedDocument: LayoutDocument { scope == .pageContent ? store.pageContent : store.document }
    let draftStore: LayoutEditorDraftStore
    /// The browser state component files render with.
    let state: RuntimeState
    let bookmarks: [BrowserBookmark]
    let environment: LayoutEnvironment
    let windowBackground: AnyView
    let onBackToSettings: (() -> Void)?

    /// Renders component files with the props being edited.
    @StateObject private var runtime = ComponentRuntime()
    @State private var draft: LayoutDocument
    @State private var undoStack: [LayoutDocument]
    @State private var historyBase: LayoutDocument
    @State private var lastPaste: (id: String, changeCount: Int)?
    @State private var original: LayoutDocument
    @State private var showsStyles = false
    @State private var showsCompactLayers = true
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
    @State private var snapshot: NSImage?
    @State private var saveError: String?
    @State private var saveConfirmation: String?
    @State private var lastTap: (id: String?, time: Date)?

    init(store: LayoutStore, windowSize: CGSize, contentBounds: CGRect, tab: BrowserTab?, initialSnapshot: NSImage?,
         profile: BrowserProfile, draftStore: LayoutEditorDraftStore, state: RuntimeState, bookmarks: [BrowserBookmark],
         environment: LayoutEnvironment, windowBackground: AnyView, scope: Scope = .window,
         onBackToSettings: (() -> Void)?) {
        self.store = store
        self.scope = scope
        self.windowSize = windowSize
        self.contentBounds = contentBounds
        self.tab = tab
        self.initialSnapshot = initialSnapshot
        self.profile = profile
        self.draftStore = draftStore
        self.state = state
        self.bookmarks = bookmarks
        self.environment = environment
        self.windowBackground = windowBackground
        self.onBackToSettings = onBackToSettings
        let key = scope == .pageContent ? Self.pageContentDraftKey(profile.id) : profile.id
        let initial = draftStore.entry(for: key, document: scope == .pageContent ? store.pageContent : store.document)
        _draft = State(initialValue: initial.draft)
        _original = State(initialValue: initial.original)
        _historyBase = State(initialValue: initial.draft)
        _undoStack = State(initialValue: initial.undoStack)
        _snapshot = State(initialValue: initialSnapshot)
    }

    private var hasUnsavedChanges: Bool { draft != original }

    private var editorContent: some View {
        VStack(spacing: 0) {
            topBar
            if scope == .window && store.hasConfigReadError {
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
                        save(allowOverwriteAfterBackup: true)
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
                    if scope == .pageContent {
                        Picker("Editor sidebar", selection: $showsCompactLayers) {
                            Text("Layers").tag(true)
                            Text("Inspector").tag(false)
                        }
                        .labelsHidden().pickerStyle(.segmented).padding(8)
                        Divider()
                    }
                    if scope == .pageContent && showsCompactLayers {
                        layersColumn
                    } else if selection != nil || component != nil {
                        inspector
                    } else {
                        Text(scope == .pageContent ? "Select a layer to inspect it." : "Select something in the window or in Layers to change it.")
                            .font(.callout).foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(16)
                        Spacer(minLength: 0)
                    }
                    if let message = saveError ?? (scope == .window ? store.fileError : nil) ?? runtime.errors["engine"] {
                        Divider()
                        Label(message, systemImage: "exclamationmark.triangle")
                            .font(.caption).foregroundStyle(.orange).padding(8)
                    }
                }
                .frame(width: scope == .pageContent ? 220 : 280)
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
            BrowserOnboardingView(profile: profile, isSwitchingExisting: true, onApply: chooseStyle,
                                  onStartBlank: {}, onDismiss: { showsStyles = false })
                .frame(minWidth: 680, idealWidth: 760, minHeight: 500, idealHeight: 540)
        }
        .coordinateSpace(name: EditorRegion.space)
        .onPreferenceChange(EditorRegionFrames.self) { regions = $0 }
        .simultaneousGesture(editorGesture)
        .overlay(alignment: .topLeading) { dragChip }
        .task(id: renderInput) { [input = renderInput] in await runtime.update(input) }
        .task {
            if let tab,
               BrowserInternalPage.page(for: tab.url) == nil,
               tab.webView.superview != nil,
               tab.webView.bounds.width > 10,
               let live = await tab.takeSnapshot() {
                snapshot = live
            } else if snapshot == nil {
                snapshot = initialSnapshot
            }
        }
        .onChange(of: initialSnapshot) { _, next in
            if snapshot == nil, let next {
                snapshot = next
            }
        }
        .onChange(of: draft) { _, _ in
            if interaction == nil { recordDraftChange() }
            // Something removed, or replaced by a preset, can't stay selected or zoomed into.
            if let focus, draft.node(focus)?.holdsChildren != true { self.focus = nil }
            if let selection, draft.node(selection) == nil { select(nil) }
        }
        .onChange(of: store.directory) { _, _ in
            load(draftStore.entry(for: draftKey, document: storedDocument))
            resetLayerState()
            focus = nil
            select(nil)
            saveError = nil
            saveConfirmation = nil
        }
        .onChange(of: storedDocument) { _, updated in
            if !hasUnsavedChanges && draft != updated {
                load(.init(draft: updated, original: updated))
                draftStore.clear(for: draftKey)
            }
        }
    }

    /// Replaces the draft and its history without recording an undo step.
    private func load(_ entry: LayoutEditorDraftStore.Entry) {
        historyBase = entry.draft
        undoStack = entry.undoStack
        draft = entry.draft
        original = entry.original
    }

    private var renderInput: RenderInput {
        var input = RenderInput(sources: LayoutStore.renderSources(store.sources, in: draft, components: store.userComponents),
                                props: LayoutStore.renderProps(in: draft, components: store.userComponents),
                                state: previewState)
        // Components inside items show the example row the editor draws.
        let finished = showsFinishedDownload
        LayoutStore.addRows(to: &input, sources: store.sources, in: draft, components: store.userComponents) { list in
            list.children.filter(\.isItem).map { ListSamples.item(list.listSettings.source, kind: $0.itemSettings.kind, finished: finished) }
        }
        return input
    }

    /// Examples belong to this editor's renderer. The live window keeps its own state and actions.
    private var previewState: RuntimeState {
        var preview = state
        // The page tools show an example while they, or the panel holding them, are selected.
        if isPreviewingZoom || isPreviewingFind {
            var page = preview.sections["page"]?.object ?? [:]
            if isPreviewingZoom {
                let percent: AnyJSON = previewZoomIn ? "110%" : "90%"
                page["zoom"] = previewZoomIn ? 1.1 : 0.9
                page["zoomText"] = percent
                page["zoomFlash"] = percent
            }
            if isPreviewingFind { page["find"] = ["query": "", "matched": nil, "focus": 0] }
            preview.sections["page"] = .object(page)
        }
        return preview
    }

    /// Whether a zoom text instance is selected, or placed inside what is selected.
    private var isPreviewingZoom: Bool {
        isPreviewing { $0.role == .view && $0.type == "Text" && $0.props?["content"]?.string == "zoom" }
    }

    /// Whether a find field instance is selected, or placed inside what is selected.
    private var isPreviewingFind: Bool {
        isPreviewing { $0.role == .view && $0.type == "Field" && $0.props?["content"]?.string == "find" }
    }

    private func isPreviewing(_ predicate: (LayoutNode) -> Bool) -> Bool {
        guard let selection, let node = draft.node(selection) else { return false }
        return node.flattened.contains(where: predicate)
    }

    // MARK: Top bar

    private var topBar: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(scope == .pageContent ? "Autofill and Video Control" : "Layout Editor").font(.headline)
                Text(scope == .pageContent
                     ? "Double-click the autofill list or the video control to change what's in it."
                     : "Place the WebView, panels and components anywhere in the window.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if scope == .window && draft.webView == nil {
                Label("Add a WebView to save", systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(.orange)
            } else if let saveConfirmation {
                Label(saveConfirmation, systemImage: "checkmark.circle.fill")
                    .font(.caption)
                    .foregroundStyle(.green)
            }
            if scope == .window { Button("Layout Style…") { showsStyles = true } }
            Menu {
                if scope == .pageContent {
                    Button("Restore Default Layout") {
                        draft = PageContentLayout.defaultDocument
                        resetLayerState()
                        focus = nil
                        select(nil)
                    }
                } else {
                    Button("Start From Empty") {
                        draft.root = []
                        focus = nil
                        select(nil)
                    }
                }
                Divider()
                Button("Open Components Folder") { NSWorkspace.shared.open(store.componentsURL) }
                Button("Reload Components") {
                    store.reloadConfigIfErrored()
                    store.reloadComponents()
                }
                let missing = store.bundledFiles.filter { !FileManager.default.fileExists(atPath: store.componentsURL.appendingPathComponent($0).path) }
                if !missing.isEmpty {
                    Menu("Restore Bundled File") {
                        ForEach(missing, id: \.self) { file in
                            Button(file) {
                                do {
                                    try store.installComponents(named: [file])
                                    store.reloadComponents()
                                } catch { saveError = error.localizedDescription }
                            }
                        }
                    }
                }
                if !store.componentErrors.isEmpty {
                    Menu("\(store.componentErrors.count) not loaded") {
                        ForEach(store.componentErrors.sorted(by: { $0.key < $1.key }), id: \.key) { file, error in
                            Button("\(file): \(error)") { NSWorkspace.shared.open(store.componentsURL.appendingPathComponent(file)) }
                        }
                    }
                }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .accessibilityLabel("Layout options")
            .fixedSize()
            Button("Revert") {
                draft = storedDocument
                original = storedDocument
                draftStore.clear(for: draftKey)
                focus = nil
                select(nil)
                saveError = nil
                saveConfirmation = nil
            }
            .disabled(!hasUnsavedChanges)
            Button("Save") { save() }
                .keyboardShortcut("s")
                .buttonStyle(.borderedProminent)
                .disabled(scope == .pageContent ? !hasUnsavedChanges
                          : draft.webView == nil || (!hasUnsavedChanges && !store.hasConfigReadError))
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
            if focused.isList { return [PlaceItem(type: LayoutDocument.sectionType, role: .view)] }
            if focused.isItem, let list = draft.parent(of: focused.id) {
                return list.listSettings.source.parts(for: focused.itemSettings.kind).map { PlaceItem(type: $0, role: .view) }
                    + componentItems(hoverAreas: false)
            }
            if focused.isSection { return componentItems(hoverAreas: false) }
            // A page content panel holds its list, and components.
            if scope == .pageContent {
                let source: ListSource? = focused.id == PageContentLayout.autofillPanelID ? .autofill
                    : focused.id == PageContentLayout.videoPanelID ? .video : nil
                let hasList = focused.flattened.contains { $0.isList }
                let presets = hasList ? [] : ComponentCatalog.listPresets.filter { $0.source == source }
                return presets.map { PlaceItem(type: LayoutDocument.listType, role: .view, preset: $0) }
                    + componentItems(hoverAreas: false).filter { $0.role == .view }
            }
        }
        if scope == .pageContent { return [] }
        var items = [PlaceItem(type: LayoutDocument.panelType, role: .view)]
            + ComponentCatalog.listPresets.filter { $0.source?.isPageContent != true }
                .map { PlaceItem(type: LayoutDocument.listType, role: .view, preset: $0) }
        if focus == nil && draft.webView == nil { items.append(.init(type: LayoutDocument.webViewType, role: .view)) }
        if draft.trafficLights == nil { items.append(.init(type: LayoutDocument.trafficLightsType, role: .view)) }
        return items + componentItems(hoverAreas: focus == nil)
    }

    /// Component files, and their presets, that can be placed at the level being edited.
    private func componentItems(hoverAreas: Bool) -> [PlaceItem] {
        var items: [PlaceItem] = []
        for definition in store.userComponents {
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

    private var componentStrip: some View {
        let items = Dictionary(grouping: placeableItems) { group(of: $0) }
        let named = Set(items.keys).subtracting(ComponentGroup.order + [ComponentGroup.other]).sorted()
        let tabs = (ComponentGroup.order + named + [ComponentGroup.other])
            .filter { items[$0] != nil }
        let active = tabs.contains(libraryTab) ? libraryTab : tabs.first ?? ComponentGroup.generic
        return VStack(alignment: .leading, spacing: 8) {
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
                if scope == .window { Text("Layers").font(.headline).padding(.bottom, 6) }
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
        let hasParts = node.isPanel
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
                    if node.holdsChildren {
                        Button(node.isList ? "Edit Items" : node.isItem ? "Edit Parts" : "Edit Contents") {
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
                    if !node.isItem && (scope == .window || isNested) {
                        Divider()
                        Button("Delete", role: .destructive) { delete(node.id) }
                    }
                }
                .help(isNested ? "In \(draft.parent(of: node.id).map(panelTitle) ?? "a panel")" : "")
            }
            if expanded {
                if node.isPanel {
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
                    let childDepth = depth + (node.isPanel ? 2 : 1)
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
        if node.isPanel { return panelTitle(node) }
        if node.isItem, let list = draft.parent(of: node.id) { return list.listSettings.source.title(of: node.itemSettings.kind) }
        if node.isSection { return node.sectionSettings.title }
        if node.isInstance, let custom = node.title?.trimmingCharacters(in: .whitespaces), !custom.isEmpty {
            return custom
        }
        let name = definition(for: node.name)?.title ?? definition(for: node.type)?.title ?? "Missing \(node.type)"
        return node.role == .hover ? "\(name) hover area" : name
    }

    private func panelTitle(_ node: LayoutNode) -> String {
        guard node.isPanel else { return title(of: node) }
        let title = node.settings.title.trimmingCharacters(in: .whitespaces)
        return title.isEmpty ? "Panel" : title
    }

    private func icon(of node: LayoutNode) -> String {
        node.role == .hover ? "cursorarrow.rays" : definition(for: node.name)?.icon ?? "questionmark.square"
    }

    // MARK: Canvas

    private var canvasArea: some View {
        VStack(spacing: 12) {
            if scope == .window || focus != nil { componentStrip }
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
            if scope == .pageContent && focus != nil {
                ScrollView(.horizontal) { breadcrumb }.scrollIndicators(.hidden)
            } else if scope == .window {
                breadcrumb
                Text(canvasHint).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
        }
    }

    /// Where the canvas is: the window, or the panels around the one being edited.
    @ViewBuilder private var breadcrumb: some View {
        if let focus {
            HStack(spacing: 4) {
                Button(scope == .pageContent ? "Page" : "Window") { zoom(to: nil); select(draft.host(of: focus)?.id) }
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
        ZStack(alignment: .topLeading) {
            windowBackground.frame(width: windowSize.width, height: windowSize.height)
            if let web = draft.webView, !hiddenLayers.contains(web.id), let rect = windowFrames.frames[web.id] {
                let radius = CGFloat(draft.props(of: LayoutDocument.webViewType)["cornerRadius"]?.number ?? 14)
                ZStack {
                    Color.white
                    if let snapshot { Image(nsImage: snapshot).resizable().scaledToFill() }
                    else { Label("WebView", systemImage: "globe").font(.title3).foregroundStyle(.secondary) }
                }
                .frame(width: rect.width, height: rect.height)
                .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
                .position(x: rect.midX, y: rect.midY)
            } else if draft.root.isEmpty {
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
            LayoutWindowView(document: draft, frames: windowFrames, size: windowSize, environment: previewEnvironment,
                             hidden: hiddenViews)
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
                    if node.isPanel {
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
                    if node.isPanel && scope == .window { panelControls(node) }
                    if scope == .pageContent && node.holdsChildren {
                        Button(node.isList ? "Edit Items" : node.isItem ? "Edit Parts" : "Edit Contents") {
                            zoom(to: node.id)
                            select(nil)
                        }
                        .controlSize(.small)
                    }
                    if scope == .pageContent && !node.isItem && !PageContentLayout.panelIDs.contains(node.id) {
                        Button("Delete", role: .destructive) { delete(node.id) }
                            .controlSize(.small)
                    }
                    if isPreviewingZoom { zoomPreviewPicker }
                    if node.triggerOwnerID != nil { triggerInspector(node) }
                    if node.isList { listInspector(node) }
                    else if node.isItem { itemInspector(node) }
                    else if node.isSection { sectionInspector(node) }
                    else if node.isItemPart { partInspector(node) }
                    else if node.role == .view && !node.isPanel { componentInspector(node) }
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

    private func choice(_ label: String, _ value: String, _ options: [String], _ set: @escaping (String) -> Void) -> some View {
        PropControl(spec: PropSpec(name: label, label: label, kind: .choice(options), defaultValue: .string(value)),
                    value: Binding(get: { .string(value) }, set: { set($0.string ?? value) }))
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

    /// How a list stacks and grows, and its rows. How it looks belongs to styling, not here.
    @ViewBuilder
    private func listInspector(_ node: LayoutNode) -> some View {
        let settings = node.listSettings
        let source = settings.source
        Text(source.summary).font(.callout).foregroundStyle(.secondary)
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
            if !settings.isRow && [.tabs, .bookmarks, .history, .profiles].contains(source) {
                Stepper(value: Binding(get: { settings.columns }, set: { value in updateList(node.id) { $0.columns = value } }),
                        in: 1...6) {
                    Text(settings.columns == 1 ? "One column" : "\(settings.columns) columns")
                }
            }
            if source.isTimeline {
                Picker("Newest", selection: Binding(get: { settings.newestFirst },
                                                     set: { first in updateList(node.id) { $0.newestFirst = first } })) {
                    Text("First").tag(true)
                    Text("Last").tag(false)
                }
                .pickerStyle(.segmented)
            }
            number("Space between", settings.spacing, in: 0...32) { value in updateList(node.id) { $0.spacing = value } }
            if source == .notices || source == .downloads || source == .suggestions || source == .history {
                number("Most at once", Double(settings.limit), in: 1...50) { value in updateList(node.id) { $0.limit = Int(value) } }
            }
            Toggle("Animate changes", isOn: Binding(
                get: { settings.animation == .slide },
                set: { on in updateList(node.id) { $0.animation = on ? .slide : .none } }))
                .toggleStyle(.checkbox)
        }
        if source == .suggestions, let ranking = definition(for: "Suggestions") {
            section("Ranking") {
                componentSettings(ranking.type)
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
            Menu("Add Section") {
                Button(settings.isRow ? "Before Items" : "Header") { addSection(SectionSettings(show: .always, position: .above), to: node.id) }
                Button(settings.isRow ? "After Items" : "Footer") { addSection(SectionSettings(show: .always, position: .below), to: node.id) }
                Button("Empty State") { addSection(SectionSettings(show: .empty, position: .below, height: 44), to: node.id) }
            }
            .controlSize(.small).fixedSize()
        }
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

    @ViewBuilder
    private func partInspector(_ node: LayoutNode) -> some View {
        if let definition = definition(for: node.type) {
            Text(definition.summary).font(.callout).foregroundStyle(.secondary)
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

    /// How a panel appears, and what opens it.
    @ViewBuilder
    private func panelControls(_ node: LayoutNode) -> some View {
        let settings = node.settings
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
                    PropControl(spec: PropSpec(name: "closeDelay", label: "Stays open after the pointer leaves (s)",
                                               kind: .number(min: 0, max: 2, step: 0.05), defaultValue: .number(0.1)),
                                value: Binding(
                                    get: { .number(settings.closeDelay ?? 0.1) },
                                    set: { value in updatePanel(node.id) { $0.closeDelay = value.number } }))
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
                Toggle("Close by itself", isOn: Binding(
                    get: { settings.closeAfter != nil },
                    set: { on in updatePanel(node.id) { $0.closeAfter = on ? 1.5 : nil } }))
                    .toggleStyle(.checkbox)
                if let closeAfter = settings.closeAfter {
                    PropControl(spec: PropSpec(name: "closeAfter", label: "After this long without the pointer over it (s)",
                                               kind: .number(min: 0.2, max: 10, step: 0.1), defaultValue: .number(1.5)),
                                value: Binding(
                                    get: { .number(closeAfter) },
                                    set: { value in updatePanel(node.id) { $0.closeAfter = value.number } }))
                        .padding(.leading, 20)
                }
            }
            Toggle("Clicks go through it", isOn: Binding(
                get: { settings.clickThrough },
                set: { on in updatePanel(node.id) { $0.clickThrough = on } }))
                .toggleStyle(.checkbox)
        }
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
            ForEach(definition.props.filter(\.isComponentSetting)) { prop in
                PropControl(spec: prop, value: Binding(
                    get: { node.props?[prop.name] ?? prop.defaultValue },
                    set: { value in
                        draft.update(node.id) { target in
                            var props = target.props ?? [:]
                            props[prop.name] = value == prop.defaultValue ? nil : value
                            // Keep props non-nil so the node stays an instance.
                            target.props = props
                        }
                    }))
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

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.subheadline.weight(.semibold))
            content()
        }
    }

    /// Whether a node can go into a panel or back out to the window.
    private func canMove(_ node: LayoutNode) -> Bool {
        scope == .window && node.role != .hover && !(node.isPanel && !node.settings.alwaysShowing) && node.type != LayoutDocument.webViewType
            && !node.isStacked && !node.isItemPart
            && (draft.parent(of: node.id) != nil || !panels(accepting: node).isEmpty)
    }

    /// Panels a node could move into: not itself, nor one inside it, nor the one it's in.
    private func panels(accepting node: LayoutNode) -> [LayoutNode] {
        let inside = Set(node.flattened.map(\.id))
        let parent = draft.parent(of: node.id)?.id
        let owners = Set(node.flattened.compactMap(\.triggerOwnerID))
        return draft.panels.filter { panel in
            !inside.contains(panel.id) && panel.id != parent && !owners.contains(panel.id)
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
        let key = EditorCache.FramesKey(draft: draft, sources: store.sources, bounds: contentBounds, hidden: hiddenViews,
                                        emptyLists: emptyListExamples, soloItems: soloItems)
        if let cached = cache.frames, cache.framesKey == key { return cached }
        let frames = WindowFrames(draft, in: contentBounds, hidden: key.hidden, emptyLists: emptyListExamples,
                                  soloItems: key.soloItems) { natural($0) }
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
        var environment = self.environment
        let draft = self.draft
        let components = store.userComponents
        environment.definition = { LayoutStore.definition(for: $0, in: draft, components: components) }
        environment.props = renderInput.props
        environment.trees = runtime.trees
        environment.local = Dictionary(uniqueKeysWithValues: renderInput.sources.keys.map { ($0, runtime.localState($0)) })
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
        let key = EditorCache.HiddenKey(draft: draft, sources: store.sources, selection: selection, focus: focus,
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
        if item.type == LayoutDocument.webViewType {
            return focus == nil ? .free(contentBounds) : nil
        }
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
                } else {
                    finish()
                }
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
                return .resizeGap(webID: web.id, side: side, start: webRect)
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
            if let preset = item.preset, item.type != LayoutDocument.listType {
                node.title = preset.title
                node.props = preset.props
            } else if item.role == .view, definition(for: item.type)?.instanced == true {
                node.props = [:]
            }
            if item.type == LayoutDocument.webViewType {
                node.layout = Placement(left: 0, top: 0, right: 0, bottom: 0)
                draft.insert(node, at: 0)
            } else {
                if node.isPanel { node.panel = PanelSettings(title: newPanelTitle()) }
                if node.isList {
                    let source = item.preset?.props["source"]?.string.flatMap(ListSource.init) ?? .notices
                    node = .list(source, id: node.id, layout: Placement())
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
            node.layout.place(rect, in: area(of: parent), pins: node.layout.attach == nil ? nil : [])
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
            } else if hit.holdsChildren {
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
        let slot = area(of: parent)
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

    /// Places a node at a window rectangle, keeping which edges of its panel or the window it's pinned to.
    private func setFrame(_ id: String, _ rect: CGRect) {
        let area = area(of: draft.parent(of: id)?.id)
        draft.update(id) { node in
            var layout = node.layout
            layout.place(rect, in: area)
            if layout != node.layout { node.layout = layout }
        }
    }

    // MARK: Editing

    private static let pasteboardType = NSPasteboard.PasteboardType("com.ryankuah.aria.layout-component")

    private func recordDraftChange() {
        guard draft != historyBase else { return }
        undoStack.append(historyBase)
        historyBase = draft
        draftStore.update(for: draftKey, draft: draft, original: original, undoStack: undoStack)
    }

    private func handleShortcut(_ key: String) -> Bool {
        guard interaction == nil else { return false }
        let board = NSPasteboard.general
        switch key {
        case "c":
            guard let selection, let layer = draft.node(selection), let size = frame(of: selection)?.size else { return false }
            let item = LayoutClipboardItem(layer: layer, document: draft, profileID: profileID, size: size)
            guard let data = try? JSONEncoder().encode(item) else { return false }
            board.clearContents()
            return board.setData(data, forType: Self.pasteboardType)
        case "v":
            guard let data = board.data(forType: Self.pasteboardType),
                  let item = try? JSONDecoder().decode(LayoutClipboardItem.self, from: data) else { return false }
            let layer = item.layer
            let needsWindow = layer.type == LayoutDocument.webViewType || layer.role == .hover
                || (layer.isPanel && !layer.settings.alwaysShowing)
            let parent = needsWindow ? nil : focus
            if scope == .pageContent && (parent == nil || layer.isPanel) {
                NSSound.beep()
                return true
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
            guard let id = item.paste(into: &draft, parent: parent, placement: placement,
                                      profileID: profileID, pageContent: scope == .pageContent) else {
                NSSound.beep()
                return true
            }
            lastPaste = (id, board.changeCount)
            reveal(id, panelGroup: layer.isPanel)
            recordDraftChange()
            return true
        case "z":
            recordDraftChange()
            guard let previous = undoStack.popLast() else { return false }
            historyBase = previous
            draft = previous
            draftStore.update(for: draftKey, draft: draft, original: original, undoStack: undoStack)
            saveConfirmation = nil
            return true
        default:
            return false
        }
    }

    private func select(_ id: String?, component: String? = nil, panelGroup: Bool = false) {
        if scope == .pageContent { showsCompactLayers = id == nil && component == nil }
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
        guard let rect = frame(of: id), var node = draft.remove(id) else { return }
        let area = area(of: parent)
        let size = CGSize(width: min(rect.width, area.width), height: min(rect.height, area.height))
        let placed = CGRect(x: min(max(area.minX, rect.minX), area.maxX - size.width),
                            y: min(max(area.minY, rect.minY), area.maxY - size.height),
                            width: size.width, height: size.height)
        node.layout = Placement()
        node.layout.place(placed, in: area)
        draft.insert(node, into: parent)
        reveal(id)
    }

    private func delete(_ id: String) {
        guard let node = draft.node(id) else { return }
        // A list has one item for each kind it shows; they can be changed, but not taken out.
        guard node.triggerOwnerID == nil, !node.isItem else { return }
        // What Aria draws over pages is always these panels.
        if scope == .pageContent && draft.parent(of: id) == nil { return }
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

    private func chooseStyle(_ style: BrowserStylePreset) throws {
        let preset = try store.layout(style)
        try store.installComponents(for: preset)
        if preset != store.document { store.backupConfigIfPresent() }
        store.reloadComponents()
        draft = preset
        resetLayerState()
        focus = nil
        select(nil)
        saveError = nil
        saveConfirmation = nil
        showsStyles = false
    }

    private func save(allowOverwriteAfterBackup: Bool = false) {
        if scope == .pageContent {
            guard store.pageContent == original else {
                saveError = "The layout changed in another window. Revert to load the latest layout."
                return
            }
            do {
                try store.savePageContent(draft)
                original = draft
                draftStore.clear(for: draftKey)
                saveError = nil
                saveConfirmation = "Saved"
                Task { @MainActor in
                    try? await Task.sleep(for: .seconds(2))
                    if saveConfirmation == "Saved" { saveConfirmation = nil }
                }
            } catch {
                saveError = error.localizedDescription
            }
            return
        }
        if draft.webView == nil {
            saveError = "Add a WebView before saving so pages and Settings remain visible."
            return
        }
        guard store.document == original else {
            saveError = "The layout changed in another window. Revert to load the latest layout."
            return
        }
        do {
            try draft.validate()
            try store.save(draft, allowOverwriteAfterBackup: allowOverwriteAfterBackup)
            original = draft
            draftStore.clear(for: profileID)
            saveError = nil
            saveConfirmation = "Saved"
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(2))
                if saveConfirmation == "Saved" { saveConfirmation = nil }
            }
        } catch {
            saveError = error.localizedDescription
        }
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
                Text("Takes over \(shadowed) while the panel is placed.").font(.caption).foregroundStyle(.secondary)
            }
        }
        .onDisappear { stop() }
    }

    /// Aria keybinds these shortcuts take over, since panels get keys first.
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
        var sources: [String: String]
        var bounds: CGRect
        var hidden: Set<String>
        var emptyLists: Set<String>
        var soloItems: [String: String]
    }

    struct HiddenKey: Equatable {
        var draft: LayoutDocument
        var sources: [String: String]
        var selection: String?
        var focus: String?
        var shown: Set<String>
        var hidden: Set<String>
        var emptyLists: Set<String>
    }

    var framesKey: FramesKey?
    var frames: WindowFrames?
    var hiddenKey: HiddenKey?
    var hidden: Set<String>?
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
                guard let self, let window = self.window, window.isKeyWindow, event.window === window,
                      !self.isHiddenOrHasHiddenAncestor, !(window.firstResponder is NSText),
                      event.modifierFlags.intersection([.command, .control, .option, .shift]) == .command,
                      let key = event.charactersIgnoringModifiers?.lowercased(), self.handle?(key) == true else { return event }
                return nil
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
