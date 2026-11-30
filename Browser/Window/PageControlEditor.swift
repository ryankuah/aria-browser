import SwiftUI

/// Edits one template at a time. The preview uses the same item view and placements as a live page.
struct PageControlEditor: View {
    @ObservedObject var store: LayoutStore
    let source: ListSource
    let environment: LayoutEnvironment
    @State private var kind: String
    @State private var error: String?
    /// This control's earlier layouts, newest last. The other editor's changes aren't part of them.
    @State private var history: [LayoutNode] = []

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
                Button("Undo", action: undo)
                    .disabled(history.isEmpty)
                Button("Reset", action: reset)
                    .disabled(panel == defaultPanel)
                    .help("Go back to the standard " + source.title.lowercased() + " layout")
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
            if let item, let list, let listRect = frames.frames[list.id], let panelRect = frames.frames[panelID] {
                PageControlPreview(item: item, source: source, panel: panelRect, list: listRect, environment: environment,
                                   movePart: { id, placement in
                    edit { document in document.update(id) { $0.layout = placement } }
                }, moveVideo: { rect in
                    edit { document in document.update(panelID) { node in
                        node.layout.place(rect, in: CGRect(origin: .zero, size: PageContentLayout.canvasSize))
                    } }
                })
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
        .onChange(of: store.directory) { _, _ in error = nil; kind = source.fallbackKind; history = [] }
    }

    private var defaultPanel: LayoutNode? { PageContentLayout.defaultDocument.node(panelID) }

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
            if source == .video, let listRect = frames.frames[list.id], let panelRect = frames.frames[panelID] {
                let area = CGRect(x: 0, y: 0, width: listRect.width, height: item.itemSettings.height)
                let others = item.children.filter { $0.type != type }
                let used = others.map { $0.layout.rect(in: area, natural: store.natural($0)) }
                let usedMaxX = used.map(\.maxX).max() ?? 0
                var widthChange: CGFloat = 0
                if enabled {
                    let proposed = placement.rect(in: area, natural: natural)
                    if defaultPart == nil || used.contains(where: { $0.intersects(proposed) }) {
                        placement = Placement(left: usedMaxX + 2, width: natural.width, height: min(natural.height, area.height))
                    }
                    let maxX = placement.rect(in: area, natural: natural).maxX
                    if maxX > area.width { widthChange = maxX - area.width + 2 }
                } else if let removed = item.children.first(where: { $0.type == type }), !used.isEmpty,
                          // Parts pinned to the right or centred would move as the control narrows.
                          others.allSatisfy({ $0.layout.left != nil && $0.layout.right == nil }) {
                    widthChange = min(0, usedMaxX - removed.layout.rect(in: area, natural: store.natural(removed)).maxX)
                }
                if widthChange != 0 {
                    document.update(panelID) {
                        resizeVideo(&$0, rect: panelRect, width: panelRect.width + widthChange, height: panelRect.height)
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
        let before = panel
        var document = store.pageContent
        change(&document)
        guard save(document), let before, before != panel else { return }
        history = history.suffix(49) + [before]
    }

    private func undo() {
        guard let previous = history.last else { return }
        var document = store.pageContent
        document.update(panelID) { $0 = previous }
        if save(document) { history.removeLast() }
    }

    private func reset() {
        guard let defaultPanel else { return }
        edit { document in document.update(panelID) { $0 = defaultPanel } }
    }

    private func save(_ document: LayoutDocument) -> Bool {
        do {
            try store.savePageContent(document)
            error = nil
            return true
        } catch {
            self.error = error.localizedDescription
            return false
        }
    }
}

private struct PageControlPreview: View {
    let item: LayoutNode
    let source: ListSource
    let panel: CGRect
    let list: CGRect
    let environment: LayoutEnvironment
    let movePart: (String, Placement) -> Void
    let moveVideo: (CGRect) -> Void
    @GestureState private var draggingVideo: CGRect?
    private static let videoSpace = "video-placement"

    private var rowSize: CGSize { CGSize(width: max(1, list.width), height: max(1, item.itemSettings.height)) }
    private var row: some View {
        EditablePageControlRow(item: item, source: source, size: rowSize, environment: environment, onMove: movePart)
    }
    private var rowView: some View {
        PageControlRowView(item: item, source: source, size: rowSize, environment: environment)
    }

    var body: some View {
        if source == .autofill {
            autofillPreview
        } else {
            videoPreview
            Text("Drag the control, or click on the video, to place it.")
                .font(.caption).foregroundStyle(.secondary)
            fitted(rowSize, height: min(120, max(52, rowSize.height * 1.5 + 16)), maxScale: 1.5) { row }
                .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 9))
            Text("Drag a button here to move it within the control.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private var autofillPreview: some View {
        let field = PageContentLayout.field
        let above = panel.maxY <= field.minY
        let gap = max(0, above ? field.minY - panel.maxY : panel.minY - field.maxY)
        let offset = list.minX - field.minX
        let x = max(0, -offset)
        let fieldY = above ? rowSize.height + gap : 0
        let rowY = above ? 0 : field.height + gap
        let size = CGSize(width: max(x + field.width, x + offset + rowSize.width),
                          height: field.height + gap + rowSize.height)
        return fitted(size, height: min(190, max(104, size.height * 1.3 + 16)), maxScale: 1.35) {
            ZStack(alignment: .topLeading) {
                TextField("Email or username", text: .constant(""))
                    .textFieldStyle(.plain)
                    .padding(.horizontal, 9)
                    .frame(width: field.width, height: field.height)
                    .background(.background, in: RoundedRectangle(cornerRadius: 5))
                    .overlay { RoundedRectangle(cornerRadius: 5).strokeBorder(Color.accentColor.opacity(0.7)) }
                    .allowsHitTesting(false)
                    .focusable(false)
                    .accessibilityLabel("Example sign-in field")
                    .offset(x: x, y: fieldY)
                row.offset(x: x + offset, y: rowY)
            }
        }
        .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 9))
    }

    private var videoPreview: some View {
        let reference = PageContentLayout.video
        let size = CGSize(width: max(reference.width, panel.width + 8), height: max(reference.height, panel.height + 8))
        let bounds = CGRect(origin: .zero, size: size)
        let saved = PageContentLayout.videoFrame(panel, from: reference, in: bounds)
        let rect = draggingVideo ?? saved
        return fitted(size, height: 196, maxScale: 1.3) {
            ZStack(alignment: .topLeading) {
                sampleVideo
                    .frame(width: size.width, height: size.height)
                RoundedRectangle(cornerRadius: 8)
                    .fill(.background)
                    .frame(width: rect.width, height: rect.height)
                    .offset(x: rect.minX, y: rect.minY)
                rowView.offset(x: rect.minX + list.minX - panel.minX, y: rect.minY + list.minY - panel.minY)
            }
            .frame(width: size.width, height: size.height, alignment: .topLeading)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named(Self.videoSpace))
                .updating($draggingVideo) { value, state, _ in state = control(for: value, from: saved, in: bounds) }
                .onEnded { value in
                    let moved = control(for: value, from: saved, in: bounds)
                    if moved != saved { moveVideo(PageContentLayout.videoFrame(moved, from: bounds, in: reference)) }
                })
            .coordinateSpace(name: Self.videoSpace)
            .clipShape(RoundedRectangle(cornerRadius: 9))
        }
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
        .accessibilityLabel("Sample video")
    }

    /// Where a drag leaves the control. One that starts on it carries it along; one that starts elsewhere brings it there.
    private func control(for drag: DragGesture.Value, from saved: CGRect, in bounds: CGRect) -> CGRect {
        let origin = saved.contains(drag.startLocation)
            ? CGPoint(x: saved.minX + drag.translation.width, y: saved.minY + drag.translation.height)
            : CGPoint(x: drag.location.x - panel.width / 2, y: drag.location.y - panel.height / 2)
        return CGRect(x: min(max(0, origin.x), bounds.width - panel.width),
                      y: min(max(0, origin.y), bounds.height - panel.height),
                      width: panel.width, height: panel.height)
    }

    /// Keep the reference coordinates used by the gestures independent of the Settings window size.
    private func fitted(_ size: CGSize, height: CGFloat, maxScale: CGFloat, @ViewBuilder content: () -> some View) -> some View {
        let scene = content()
        return GeometryReader { proxy in
            let scale = max(0.01, min(maxScale, (proxy.size.width - 12) / size.width, (proxy.size.height - 10) / size.height))
            scene.frame(width: size.width, height: size.height, alignment: .topLeading)
                .scaleEffect(scale)
                .position(x: proxy.size.width / 2, y: proxy.size.height / 2)
        }
        .frame(height: height)
    }
}

private struct PageControlRowView: View {
    let item: LayoutNode
    let source: ListSource
    let size: CGSize
    let environment: LayoutEnvironment

    var body: some View {
        ItemView(node: item, source: source, data: ListSamples.item(source, kind: item.itemSettings.kind),
                 size: size, host: item.id, environment: environment)
            .allowsHitTesting(false)
            .background(.background, in: RoundedRectangle(cornerRadius: 7))
    }
}

private struct EditablePageControlRow: View {
    let item: LayoutNode
    let source: ListSource
    let size: CGSize
    let environment: LayoutEnvironment
    let onMove: (String, Placement) -> Void
    @GestureState private var moving: (id: String, placement: Placement)?

    var body: some View {
        let bounds = CGRect(origin: .zero, size: size)
        var example = item
        if let moving, let index = example.children.firstIndex(where: { $0.id == moving.id }) {
            example.children[index].layout = moving.placement
        }
        return ZStack(alignment: .topLeading) {
            PageControlRowView(item: example, source: source, size: size, environment: environment)
            ForEach(item.children.filter(\.isItemPart)) { part in
                let definition = ComponentCatalog.itemParts[part.type]
                let rect = part.layout.rect(in: bounds, natural: definition?.naturalSize ?? .zero)
                Color.clear.contentShape(Rectangle())
                    .frame(width: rect.width, height: rect.height)
                    .gesture(DragGesture(minimumDistance: 2, coordinateSpace: .named("page-control-row"))
                        .updating($moving) { value, state, _ in
                            state = (part.id, moved(part, rect: rect, translation: value.translation, bounds: bounds))
                        }
                        .onEnded { value in
                            onMove(part.id, moved(part, rect: rect, translation: value.translation, bounds: bounds))
                        })
                    .help("Drag " + (definition?.title ?? part.type) + " to move it")
                    .accessibilityLabel(definition?.title ?? part.type)
                    .offset(x: rect.minX, y: rect.minY)
            }
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .coordinateSpace(name: "page-control-row")
    }

    private func moved(_ part: LayoutNode, rect: CGRect, translation: CGSize, bounds: CGRect) -> Placement {
        var moved = rect
        moved.origin.x = min(max(0, rect.minX + translation.width), max(0, bounds.width - rect.width))
        moved.origin.y = min(max(0, rect.minY + translation.height), max(0, bounds.height - rect.height))
        var placement = part.layout
        placement.place(moved, in: bounds)
        return placement
    }
}
