import SwiftUI

/// Edits one template at a time. The preview uses the same item view and placements as a live page.
struct PageControlEditor: View {
    @ObservedObject var store: LayoutStore
    let source: ListSource
    let environment: LayoutEnvironment
    @State private var kind: String
    @State private var error: String?

    init(store: LayoutStore, source: ListSource, environment: LayoutEnvironment) {
        self.store = store
        self.source = source
        self.environment = environment
        _kind = State(initialValue: source.fallbackKind)
    }

    private var panelID: String { source == .autofill ? PageContentLayout.autofillPanelID : PageContentLayout.videoPanelID }
    private var panel: LayoutNode? { store.pageContent.node(panelID) }
    private var list: LayoutNode? { panel?.children.first { $0.isList && $0.listSettings.source == source } }
    private var item: LayoutNode? { list?.children.first { $0.isItem && $0.itemSettings.kind == kind } }
    private var frames: WindowFrames {
        WindowFrames(store.pageContent, in: CGRect(origin: .zero, size: PageContentLayout.canvasSize), natural: store.natural)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                if source == .autofill {
                    Picker("Suggestion", selection: $kind) {
                        ForEach(source.kinds, id: \.self) { Text(source.title(of: $0)).tag($0) }
                    }
                    .fixedSize()
                }
                Spacer(minLength: 4)
                if let item, let list {
                    Menu("Parts") {
                        ForEach(source.parts(for: kind), id: \.self) { type in
                            let present = item.children.contains { $0.type == type }
                            Toggle(ComponentCatalog.itemParts[type]?.title ?? type, isOn: Binding(
                                get: { present }, set: { toggle(type, enabled: $0, in: item, list: list) }
                            ))
                        }
                    }
                    .fixedSize()
                }
            }
            if let item, let list, let rect = frames.frames[list.id] {
                PageControlRowPreview(item: item, source: source, width: rect.width, environment: environment) { id, placement in
                    edit { document in document.update(id) { $0.layout = placement } }
                }
                .id(item.id)
            } else {
                Button("Restore " + source.title) { restoreTemplate() }
            }
            if let rect = frames.frames[panelID] {
                HStack {
                    Picker("Position", selection: Binding(
                        get: { anchor(of: rect) }, set: { setAnchor($0, rect: rect) }
                    )) {
                        ForEach(positions, id: \.self) { Text($0).tag($0) }
                    }
                    .fixedSize()
                    Spacer(minLength: 8)
                    if let item {
                        Stepper("Height \(Int(item.itemSettings.height))", value: Binding(
                            get: { Int(item.itemSettings.height) },
                            set: { height in edit { document in
                                document.update(item.id) { node in
                                    var settings = node.itemSettings
                                    settings.height = Double(height)
                                    node.item = settings
                                }
                                if source == .video {
                                    document.update(panelID) { node in
                                        resizeVideo(&node, rect: rect, width: rect.width,
                                                    height: max(16, rect.height + Double(height) - item.itemSettings.height))
                                    }
                                }
                            } }
                        ), in: 16...160)
                        .fixedSize()
                    }
                }
                .controlSize(.small)
            }
            if let error { Text(error).font(.caption).foregroundStyle(.red) }
        }
        .onChange(of: store.directory) { _, _ in error = nil; kind = source.fallbackKind }
    }

    private var positions: [String] {
        source == .autofill ? ["Below field", "Above field"] : ["Top left", "Top right", "Bottom left", "Bottom right"]
    }

    private func anchor(of rect: CGRect) -> String {
        if source == .autofill { return rect.maxY <= PageContentLayout.field.minY ? positions[1] : positions[0] }
        let video = PageContentLayout.video
        return positions[(rect.midY < video.midY ? 0 : 2) + (rect.midX < video.midX ? 0 : 1)]
    }

    private func position(_ node: inout LayoutNode, rect: CGRect, at anchor: String) {
        let reference = source == .autofill ? PageContentLayout.field : PageContentLayout.video
        var target = rect
        if source == .autofill {
            target.origin.y = anchor == "Above field" ? reference.minY - 4 - rect.height : reference.maxY + 4
        } else {
            target.origin.x = anchor.hasSuffix("left") ? reference.minX + 10 : reference.maxX - rect.width - 10
            target.origin.y = anchor.hasPrefix("Top") ? reference.minY + 10 : reference.maxY - rect.height - 10
        }
        node.layout = Placement(left: target.minX, top: target.minY, width: target.width, height: target.height)
    }

    /// A size edit keeps the saved inset from the nearest video corner.
    private func resizeVideo(_ node: inout LayoutNode, rect: CGRect, width: CGFloat, height: CGFloat) {
        let video = PageContentLayout.video
        let x = rect.midX < video.midX ? rect.minX : rect.maxX - width
        let y = rect.midY < video.midY ? rect.minY : rect.maxY - height
        let frame = CGRect(x: x, y: y, width: width, height: height)
        node.layout.place(frame, in: CGRect(origin: .zero, size: PageContentLayout.canvasSize))
    }

    private func setAnchor(_ anchor: String, rect: CGRect) {
        edit { document in document.update(panelID) { position(&$0, rect: rect, at: anchor) } }
    }

    private func toggle(_ type: String, enabled: Bool, in item: LayoutNode, list: LayoutNode) {
        guard source.parts(for: kind).contains(type) else { return }
        let template = LayoutNode.item(kind: kind, source: source)
        let defaultPart = template.children.first { $0.type == type }
        let natural = ComponentCatalog.itemParts[type]?.naturalSize ?? CGSize(width: 26, height: 26)
        edit { document in
            var placement = defaultPart?.layout ?? Placement(left: 0, width: natural.width, height: natural.height)
            if enabled, source == .video, let listRect = frames.frames[list.id], let panelRect = frames.frames[panelID] {
                let area = CGRect(x: 0, y: 0, width: listRect.width, height: item.itemSettings.height)
                let proposed = placement.rect(in: area, natural: natural)
                let used = item.children.map { $0.layout.rect(in: area, natural: store.natural($0)) }
                if defaultPart == nil || used.contains(where: { $0.intersects(proposed) }) {
                    let x = (used.map(\.maxX).max() ?? 0) + 2
                    placement = Placement(left: x, width: natural.width, height: min(natural.height, area.height))
                    if x + natural.width > area.width {
                        let width = panelRect.width + x + natural.width - area.width + 2
                        document.update(panelID) { resizeVideo(&$0, rect: panelRect, width: width, height: panelRect.height) }
                    }
                }
            }
            document.update(item.id) { row in
                if enabled {
                    if !row.children.contains(where: { $0.type == type }) {
                        row.children.append(LayoutNode(type: type, layout: placement))
                    }
                } else {
                    row.children.removeAll { $0.type == type }
                }
            }
        }
    }

    private func restoreTemplate() {
        edit { document in
            if let list {
                document.update(list.id) { $0.children.append(.item(kind: kind, source: source)) }
            } else {
                document.update(panelID) {
                    $0.children.append(.list(source, layout: Placement(left: 4, top: 4, right: 4, bottom: 4)))
                }
            }
        }
    }

    private func edit(_ change: (inout LayoutDocument) -> Void) {
        var document = store.pageContent
        change(&document)
        do {
            try store.savePageContent(document)
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }
}

private struct PageControlRowPreview: View {
    let item: LayoutNode
    let source: ListSource
    let width: CGFloat
    let environment: LayoutEnvironment
    let onMove: (String, Placement) -> Void
    @GestureState private var moving: (id: String, placement: Placement)?

    var body: some View {
        let size = CGSize(width: max(1, width), height: max(1, item.itemSettings.height))
        let bounds = CGRect(origin: .zero, size: size)
        var example = item
        if let moving, let index = example.children.firstIndex(where: { $0.id == moving.id }) {
            example.children[index].layout = moving.placement
        }
        return GeometryReader { geometry in
            let scale = max(0.1, min(1.5, (geometry.size.width - 20) / size.width, (geometry.size.height - 12) / size.height))
            ZStack(alignment: .topLeading) {
                ItemView(node: example, source: source, data: ListSamples.item(source, kind: item.itemSettings.kind),
                         size: size, host: item.id, environment: environment)
                    .allowsHitTesting(false)
                    .background(.background, in: RoundedRectangle(cornerRadius: 7))
                    .scaleEffect(scale, anchor: .topLeading)
                ForEach(item.children.filter(\.isItemPart)) { part in
                    let definition = ComponentCatalog.itemParts[part.type]
                    let rect = part.layout.rect(in: bounds, natural: definition?.naturalSize ?? .zero)
                    Color.clear.contentShape(Rectangle())
                        .frame(width: rect.width * scale, height: rect.height * scale)
                        .gesture(DragGesture(minimumDistance: 2, coordinateSpace: .named("page-control-row"))
                            .updating($moving) { value, state, _ in
                                state = (part.id, moved(part, rect: rect, translation: value.translation, scale: scale, bounds: bounds))
                            }
                            .onEnded { value in
                                onMove(part.id, moved(part, rect: rect, translation: value.translation, scale: scale, bounds: bounds))
                            })
                        .help("Drag " + (definition?.title ?? part.type) + " to move it")
                        .offset(x: rect.minX * scale, y: rect.minY * scale)
                }
            }
            .frame(width: size.width * scale, height: size.height * scale, alignment: .topLeading)
            .position(x: geometry.size.width / 2, y: geometry.size.height / 2)
        }
        .coordinateSpace(name: "page-control-row")
        .frame(height: min(max(size.height * 1.5 + 20, 72), 160))
        .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 9))
        .accessibilityLabel(source.title + " preview")
    }

    private func moved(_ part: LayoutNode, rect: CGRect, translation: CGSize, scale: CGFloat, bounds: CGRect) -> Placement {
        var moved = rect
        moved.origin.x = min(max(0, rect.minX + translation.width / scale), max(0, bounds.width - rect.width))
        moved.origin.y = min(max(0, rect.minY + translation.height / scale), max(0, bounds.height - rect.height))
        var placement = part.layout
        placement.place(moved, in: bounds)
        return placement
    }
}
