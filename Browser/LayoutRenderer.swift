import SwiftUI
import WebKit

/// The coordinate space placed components report their frames in.
/// Its origin is the window's top-left corner, also inside the editor's scaled preview.
enum LayoutSpace {
    static let name = "AriaLayoutWindow"
}

/// Everything the renderer needs from the browser.
struct LayoutEnvironment {
    var definition: (String) -> ComponentDefinition?
    /// Components' props, defaults filled in, by name.
    var props: [String: [String: JSONValue]]
    /// Components' rendered pieces, once their files have run, by name. Plain values,
    /// so SwiftUI redraws when a render changes.
    var trees: [String: Piece]
    var errors: [String: String]
    var isPreview = false
    var panelsDragWindow = true
    /// Draws something only Aria can draw, by type: the traffic lights.
    var builtIn: (String) -> AnyView
    /// Draws a component background: "glass" or "solid", with a corner radius and which corners are rounded.
    var background: (String, CGFloat, String) -> AnyView
    /// Runs an action. Takes the component it belongs to, the enclosing host component in the window,
    /// how it was triggered, and what happened, like the text typed or what was dropped.
    var perform: (PieceAction, String, String, ActionOrigin, AnyJSON?) -> Void = { _, _, _, _, _ in }
    /// Whether a button's action has its component open, so the button shows as pressed.
    var isActive: (PieceAction) -> Bool = { _ in false }
    /// Keeps a component placed in the window open while a button inside it shows a popover.
    /// Takes the button's id and the component's name, or nil when the popover closes.
    var hold: (String, String?) -> Void = { _, _ in }
    /// Whether a component is open.
    var isOpen: (String) -> Bool = { _ in true }
    /// Components' own state, by name.
    var local: [String: [String: AnyJSON]] = [:]
    /// Sets one key of a component's own state.
    var setLocal: (String, String, AnyJSON?) -> Void = { _, _, _ in }
    /// The image for a favicon token from the state, like a tab's `favicon`.
    var favicon: (String) -> NSImage? = { _ in nil }
    /// Renders an embedded WebView primitive (`webview({ tab })`) keyed by stable tab ID.
    var webView: ((String?, CGFloat) -> AnyView)? = nil
    var surface: ((LayoutNode) -> AnyView)? = nil
    var arrangements: Arrangements = [:]
    var accent: Color = .accentColor
    /// What each kind of list shows, newest first where that matters, as `ListRows` makes them.
    var listItems: [ListSource: [AnyJSON]] = [:]
    /// What each provided list shows, by the list's id: its provider's rows, the highlighted one `selected`.
    var providedItems: [String: [AnyJSON]] = [:]
    /// The editor's download items show a finished download, rather than one in progress.
    var showsFinishedDownload = false
}

extension PanelEdge {
    var swiftUIEdge: Edge {
        switch self { case .left: .leading; case .right: .trailing; case .top: .top; case .bottom: .bottom }
    }

    /// How far something of `size` moves to sit just past this edge of where it is.
    func offset(by size: CGSize) -> CGSize {
        switch self {
        case .left: CGSize(width: -size.width, height: 0)
        case .right: CGSize(width: size.width, height: 0)
        case .top: CGSize(width: 0, height: -size.height)
        case .bottom: CGSize(width: 0, height: size.height)
        }
    }
}

/// How a component appears and disappears.
enum ComponentMotion {
    /// With `reveal`, the frame it's placed at in its parent's coordinates, a slide moves it in from one
    /// edge of that frame and shows it only inside the frame, so it appears in place rather than travelling
    /// across whatever sits next to it.
    static func transition(_ definition: ComponentDefinition?, edge: PanelEdge, reveal frame: CGRect? = nil) -> AnyTransition {
        switch definition?.transition ?? .fade {
        case .none: .identity
        case .fade: .opacity
        case .scale: .opacity.combined(with: .scale(scale: 0.96))
        case .slide:
            if let frame {
                reveal(from: edge, in: frame)
            } else {
                .move(edge: edge.swiftUIEdge)
            }
        }
    }

    /// Slides in from `edge`, visible only inside `frame` (in the parent's coordinates).
    static func reveal(from edge: PanelEdge, in frame: CGRect) -> AnyTransition {
        .modifier(active: SlideReveal(offset: edge.offset(by: frame.size), frame: frame),
                  identity: SlideReveal(offset: .zero, frame: frame))
    }

    private struct SlideReveal: ViewModifier {
        let offset: CGSize
        let frame: CGRect
        func body(content: Content) -> some View {
            // The mask stays put while the content moves, so only the part inside the frame shows.
            content
                .offset(offset)
                .mask {
                    Rectangle()
                        .frame(width: frame.width, height: frame.height)
                        .position(x: frame.midX, y: frame.midY)
                }
        }
    }

    /// The edge a placed component slides in from: the one its file names, its hover edge,
    /// or the window edge it sits nearest.
    static func edge(_ definition: ComponentDefinition?, rect: CGRect, in size: CGSize) -> PanelEdge {
        if let edge = definition?.slideFrom ?? definition?.activator(.hover)?.edge { return edge }
        let distances: [(PanelEdge, CGFloat)] = [(.left, rect.minX), (.right, size.width - rect.maxX),
                                                 (.top, rect.minY), (.bottom, size.height - rect.maxY)]
        return distances.min { $0.1 < $1.1 }?.0 ?? .left
    }
}

/// Which corners of a component are rounded: "all", or the two on one side.
struct ComponentShape: Shape {
    var radius: CGFloat
    var corners: String

    func path(in rect: CGRect) -> Path {
        let r = radius
        let radii: RectangleCornerRadii = switch corners {
        case "left": .init(topLeading: r, bottomLeading: r, bottomTrailing: 0, topTrailing: 0)
        case "right": .init(topLeading: 0, bottomLeading: 0, bottomTrailing: r, topTrailing: r)
        case "top": .init(topLeading: r, bottomLeading: 0, bottomTrailing: 0, topTrailing: r)
        case "bottom": .init(topLeading: 0, bottomLeading: r, bottomTrailing: r, topTrailing: 0)
        default: .init(topLeading: r, bottomLeading: r, bottomTrailing: r, topTrailing: r)
        }
        return UnevenRoundedRectangle(cornerRadii: radii, style: .continuous).path(in: rect)
    }
}

/// Colours a component file names: "primary", "secondary", "accent", "red" and so on,
/// or "#RRGGBB". Add "/0.2" for opacity, like "primary/0.08".
enum PieceColor {
    static func parse(_ text: String?, accent: Color) -> Color? {
        guard let text, !text.isEmpty else { return nil }
        let parts = text.split(separator: "/", maxSplits: 1).map(String.init)
        guard let first = parts.first else { return nil }
        let opacity = parts.count > 1 ? Double(parts[1]) : nil
        let name = first.trimmingCharacters(in: .whitespaces).lowercased()
        let base: Color?
        switch name {
        case "primary": base = .primary
        case "secondary": base = .secondary
        case "tertiary": base = Color.secondary.opacity(0.6)
        case "accent": base = accent
        case "clear": base = .clear
        case "red": base = .red
        case "orange": base = .orange
        case "yellow": base = .yellow
        case "green": base = .green
        case "blue": base = .blue
        case "purple": base = .purple
        case "pink": base = .pink
        case "gray", "grey": base = .gray
        case "white": base = .white
        case "black": base = .black
        default: base = hex(name)
        }
        guard let base else { return nil }
        return opacity.map { base.opacity($0) } ?? base
    }

    private static func hex(_ text: String) -> Color? {
        var value = text
        if value.hasPrefix("#") { value.removeFirst() }
        guard value.count == 6 || value.count == 8, let number = UInt64(value, radix: 16) else { return nil }
        let hasAlpha = value.count == 8
        let shift: UInt64 = hasAlpha ? 8 : 0
        return Color(.sRGB,
                     red: Double((number >> (16 + shift)) & 0xFF) / 255,
                     green: Double((number >> (8 + shift)) & 0xFF) / 255,
                     blue: Double((number >> shift) & 0xFF) / 255,
                     opacity: hasAlpha ? Double(number & 0xFF) / 255 : 1)
    }
}

/// What is placed in the window, apart from the WebView: open components and panels,
/// and inside each panel, what it holds. Hover areas are invisible.
struct LayoutWindowView: View {
    let document: LayoutDocument
    let frames: WindowFrames
    let size: CGSize
    let environment: LayoutEnvironment
    /// Components and panels that are closed, wherever they are placed.
    var hidden: Set<String> = []
    var occludesWebView = false

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.clear.allowsHitTesting(false)
            ForEach(document.root.filter {
                ($0.type != LayoutDocument.webViewType || environment.surface != nil) && $0.role != .hover && !hidden.contains($0.id)
            }) { node in
                if let rect = frames.frames[node.id], rect.width > 0, rect.height > 0 {
                    let definition = environment.definition(node.name)
                    PlacedNodeView(node: node, rect: rect, frames: frames, hidden: hidden, host: node.name,
                                   environment: environment, occludes: occludesWebView)
                        .zIndex(node.flattened.contains { $0.type == LayoutDocument.webViewType } ? 0 : 1)
                        .transition(ComponentMotion.transition(definition, edge: ComponentMotion.edge(definition, rect: rect, in: size),
                                                               reveal: rect))
                }
            }
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .coordinateSpace(name: LayoutSpace.name)
        .animation(environment.isPreview ? nil : .easeInOut(duration: 0.16), value: hidden)
        .overlayPreferenceValue(PieceDropdownKey.self) { dropdowns in
            PieceDropdownLayer(dropdowns: dropdowns, environment: environment)
        }
    }
}

/// One thing placed in the window or in a panel, at its frame in its parent's coordinates.
struct PlacedNodeView: View {
    let node: LayoutNode
    let rect: CGRect
    let frames: WindowFrames
    let hidden: Set<String>
    /// The name of what is placed directly in the window and holds this, or this.
    let host: String
    let environment: LayoutEnvironment
    var occludes = false

    var body: some View {
        let definition = environment.definition(node.name)
        // A component whose file gives no height fits its content, up to the frame it is placed
        // in, against the edge it is pinned to. Popups like quick settings grow from their button.
        let fitsHeight = !node.isPanel && definition?.isBuiltIn == false && definition?.height == nil
        let fromBottom = node.layout.bottom != nil && node.layout.top == nil
        content(clickThrough: definition?.clickThrough == true, fitsHeight: fitsHeight)
            .frame(width: rect.width, height: rect.height, alignment: fitsHeight && fromBottom ? .bottom : .top)
            .allowsHitTesting(definition?.clickThrough != true)
            .position(x: rect.midX, y: rect.midY)
    }

    private var definitionIcon: String { environment.definition(node.type)?.icon ?? "rectangle.dashed" }

    @ViewBuilder
    private func content(clickThrough: Bool, fitsHeight: Bool) -> some View {
        if node.role == .button {
            Button {
                environment.perform(PieceAction(kind: .toggle, target: node.type), node.type, node.type, .userAction, nil)
            } label: {
                Image(systemName: definitionIcon)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .help(environment.definition(node.type)?.title ?? "Panel")
            .accessibilityLabel(environment.definition(node.type)?.title ?? "Panel")
            .modifier(OcclusionModifier(enabled: occludes))
        } else if node.type == LayoutDocument.webViewType {
            environment.surface?(node)
        } else if node.isPanel {
            PanelView(node: node, frames: frames, hidden: hidden, host: host, environment: environment,
                      occludes: occludes && !clickThrough)
        } else if node.isList {
            ItemListView(node: node, frames: frames, host: host, environment: environment, hidden: hidden, occludes: occludes)
        } else if node.type == LayoutDocument.trafficLightsType {
            environment.builtIn(node.type)
                .modifier(OcclusionModifier(enabled: occludes))
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        } else {
            ComponentView(node: node, host: host, axis: rect.height > rect.width ? .vertical : .horizontal,
                          fills: true, fitsHeight: fitsHeight, environment: environment,
                          occludes: occludes && !clickThrough)
        }
    }
}

/// A panel: its background, and the things it holds, each where the layout places it.
struct PanelView: View {
    let node: LayoutNode
    let frames: WindowFrames
    let hidden: Set<String>
    let host: String
    let environment: LayoutEnvironment
    var occludes = false

    var body: some View {
        let settings = node.settings
        let containsPage = node.flattened.contains { $0.type == LayoutDocument.webViewType }
        let frame = frames.frames[node.id] ?? .zero
        let style = settings.background
        let radius = CGFloat(settings.cornerRadius)
        let shape = ComponentShape(radius: style == "none" && settings.border != "outline" ? 0 : radius,
                                   corners: settings.corners)
        ZStack(alignment: .topLeading) {
            // Its empty space moves the window, like a title bar. A clear panel lets clicks through instead.
            if style != "none" && !environment.isPreview && environment.panelsDragWindow {
                WindowDragHandle()
            } else {
                Color.clear.allowsHitTesting(false)
            }
            ForEach(node.children.filter { $0.role != .hover && !hidden.contains($0.id) }) { child in
                if let rect = frames.frames[child.id], rect.width > 0, rect.height > 0 {
                    let local = rect.offsetBy(dx: -frame.minX, dy: -frame.minY)
                    let definition = environment.definition(child.name)
                    PlacedNodeView(node: child, rect: local, frames: frames, hidden: hidden, host: host,
                                   environment: environment, occludes: occludes && (style == "none" || containsPage))
                        .zIndex(child.flattened.contains { $0.type == LayoutDocument.webViewType } ? 0 : 1)
                        .transition(ComponentMotion.transition(
                            definition, edge: ComponentMotion.edge(definition, rect: local, in: frame.size), reveal: local))
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background {
            if style != "none" { environment.background(style, radius, settings.corners).allowsHitTesting(false) }
        }
        .clipShape(shape)
        .overlay { ComponentBorder(edge: settings.border, shape: shape).allowsHitTesting(false) }
        .modifier(OcclusionModifier(enabled: occludes && style != "none" && !containsPage))
    }
}

// MARK: Lists and items

/// A list Aria fills, each row drawn as the item for its kind, between the sections that show. It takes
/// only the room its rows need, up to its frame, from the edge that stays put; past that its items scroll.
/// In the editor it shows one of each item, where the layout stacks them.
struct ItemListView: View {
    let node: LayoutNode
    let frames: WindowFrames
    let host: String
    let environment: LayoutEnvironment
    /// Rows and parts the editor leaves out. The window stacks real items itself, so it ignores this.
    var hidden: Set<String> = []
    var occludes = false
    @State private var dropTarget: ListDropTarget?

    private struct Row: Identifiable {
        let id: String
        let data: AnyJSON
        let item: LayoutNode
    }

    private var settings: ListSettings { node.listSettings }

    /// What it needs to tell its items: for a provided list, what its provider declares.
    private var context: ItemListContext {
        ItemListContext(source: settings.source, listID: node.id,
                        provider: settings.provider.flatMap { environment.definition($0)?.provider })
    }

    var body: some View {
        let frame = frames.frames[node.id] ?? .zero
        if environment.isPreview { preview(in: frame) } else { live(in: frame) }
    }

    private var style: String { settings.background }
    private var shape: ComponentShape { ComponentShape(radius: CGFloat(settings.cornerRadius), corners: "all") }

    /// What it shows, in order, each with the item that draws it. Duplicate row IDs from untrusted providers are dropped.
    private var rows: [Row] {
        let all = settings.source == .component ? environment.providedItems[node.id] : environment.listItems[settings.source]
        let shown = Array((all ?? []).prefix(max(0, settings.limit)))
        let isTimeline = settings.source.isTimeline || context.provider?.timeline == true
        let ordered = isTimeline && !settings.newestFirst ? shown.reversed() : shown
        var seen = Set<String>()
        return ordered.compactMap { data in
            guard let id = data["id"]?.string, seen.insert(id).inserted, let item = node.item(for: data) else { return nil }
            return Row(id: id, data: data, item: item)
        }
    }

    private func live(in frame: CGRect) -> some View {
        let rows = self.rows
        let hasItems = !rows.isEmpty
        let sections = node.children.filter { $0.isSection && $0.sectionSettings.shows(hasItems: hasItems) }
        let above = sections.filter { $0.sectionSettings.position == .above }
        let below = sections.filter { $0.sectionSettings.position == .below }
        let geometry = ListGeometry(above: above.map(WindowFrames.rowLength), items: rows.map { WindowFrames.rowLength($0.item) },
                                    below: below.map(WindowFrames.rowLength), settings: settings, in: frame.size)
        let shows = geometry.size.width > 0 && geometry.size.height > 0
        let edge = settings.slideFrom ?? settings.anchor
        let animates = settings.animation == .slide
        let drop = settings.provider.flatMap { environment.definition($0)?.onListDrop }
        // A grid accepts drops over its vacant cells too. Empty lists only render
        // their sections, so their drop target must live outside the item block.
        // Keep the target inside scrolling content for accurate insertion offsets.
        let dropOnFrame = !hasItems || (settings.perLine > 1 && !geometry.scrolls)
        let canDrop = drop != nil && !environment.isPreview
        let owner = LayoutStore.providerName(of: node)
        let rowIDs = rows.map { $0.data["_originalID"]?.string }
        let targets = Set(rows.indices.filter { rows[$0].data["acceptsDrop"]?.bool == true })
        let blockOrigin = geometry.origin(in: CGRect(origin: .zero, size: frame.size))
        let frameRects = dropOnFrame ? geometry.items.map {
            $0.offsetBy(dx: blockOrigin.x + geometry.block.minX, dy: blockOrigin.y + geometry.block.minY)
        } : []
        let items = ZStack(alignment: .topLeading) {
            Color.clear
            ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                let rect = index < geometry.items.count ? geometry.items[index] : .zero
                ItemView(node: row.item, source: settings.source, data: row.data, size: rect.size, host: host,
                         environment: environment, occludes: occludes && style == "none", list: context)
                    .frame(width: rect.width, height: rect.height)
                    .overlay {
                        if dropTarget == .row(index) {
                            RoundedRectangle(cornerRadius: 7)
                                .fill(environment.accent.opacity(0.15))
                                .strokeBorder(environment.accent, lineWidth: 2)
                                .allowsHitTesting(false)
                        }
                    }
                    .id(row.id)
                    .position(x: rect.midX, y: rect.midY)
                    .transition(animates
                        ? .asymmetric(insertion: ComponentMotion.reveal(from: edge, in: rect).combined(with: .opacity),
                                      removal: .opacity.combined(with: .scale(scale: 0.96)))
                        : .identity)
            }
            if !dropOnFrame, case let .gap(gap) = dropTarget {
                insertionLine(at: gap, in: Array(geometry.items.prefix(rows.count)), content: geometry.content)
            }
        }
        .frame(width: geometry.content.width, height: geometry.content.height)
        .modifier(ListDrop(enabled: canDrop && !dropOnFrame, ids: rowIDs, targets: targets, action: drop, owner: owner,
                           rects: geometry.items, horizontal: settings.isRow, target: $dropTarget, environment: environment))
        let selectedID = rows.first { $0.data["selected"]?.bool == true }?.id
        let content = ZStack(alignment: .topLeading) {
            Color.clear
            ForEach(Array(above.enumerated()), id: \.element.id) { index, section in
                sectionView(section, in: geometry.above[index])
            }
            if hasItems {
                Group {
                    if geometry.scrolls {
                        ScrollViewReader { proxy in
                            ScrollView(settings.isRow ? .horizontal : .vertical) { items }
                                .scrollIndicators(.automatic)
                                .onChange(of: selectedID, initial: true) { _, id in
                                    if let id { proxy.scrollTo(id) }
                                }
                        }
                    } else {
                        items
                    }
                }
                .frame(width: geometry.block.width, height: geometry.block.height)
                .position(x: geometry.block.midX, y: geometry.block.midY)
            }
            ForEach(Array(below.enumerated()), id: \.element.id) { index, section in
                sectionView(section, in: geometry.below[index])
            }
        }
        .frame(width: geometry.size.width, height: geometry.size.height)
        .background {
            if style != "none" && shows { environment.background(style, CGFloat(settings.cornerRadius), "all").allowsHitTesting(false) }
        }
        .clipShape(shape)
        .overlay { if shows { ComponentBorder(edge: settings.border, shape: shape).allowsHitTesting(false) } }
        .modifier(SolidIf(enabled: style != "none" && shows))
        .modifier(OcclusionModifier(enabled: occludes && style != "none" && shows))
        .frame(width: frame.width, height: frame.height, alignment: settings.grow == .up ? .bottom : .topLeading)
        return content
        .modifier(ListDrop(enabled: canDrop && dropOnFrame, ids: rowIDs, targets: targets, action: drop, owner: owner,
                           rects: frameRects, horizontal: settings.isRow, target: $dropTarget, environment: environment))
        .overlay {
            if dropOnFrame, case .gap = dropTarget {
                shape.stroke(environment.accent, lineWidth: 2).allowsHitTesting(false)
            }
        }
        .animation(animates ? .spring(duration: 0.35, bounce: 0.12) : nil, value: rows.map(\.id))
        .onAppear {
            // History lists, and providers that rank history, need it fetched while they show.
            let ranksHistory = settings.provider.flatMap { environment.definition($0)?.uses.contains("history") } == true
            if ranksHistory {
                let limit = max(200, settings.limit * 4)
                environment.perform(PieceAction(kind: .command, target: "refreshHistory", arg: AnyJSON(limit)), "", host, .lifecycle, nil)
            }
        }
    }

    /// A line between rows where a dragged tab would land.
    private func insertionLine(at gap: Int, in rects: [CGRect], content: CGSize) -> some View {
        let horizontal = settings.isRow
        let position: CGFloat
        if rects.isEmpty {
            position = 1
        } else if gap <= 0 {
            position = horizontal ? rects[0].minX : rects[0].minY
        } else if gap >= rects.count {
            position = horizontal ? rects[rects.count - 1].maxX : rects[rects.count - 1].maxY
        } else {
            position = horizontal ? (rects[gap - 1].maxX + rects[gap].minX) / 2 : (rects[gap - 1].maxY + rects[gap].minY) / 2
        }
        let along = rects.first ?? CGRect(origin: .zero, size: content)
        let limit = horizontal ? content.width : content.height
        let at = min(max(position, 1), max(limit - 1, 1))
        return Capsule()
            .fill(Color.primary.opacity(0.6))
            .frame(width: horizontal ? 2 : max(along.width - 8, 0), height: horizontal ? max(along.height - 8, 0) : 2)
            .position(x: horizontal ? at : along.midX, y: horizontal ? along.midY : at)
            .allowsHitTesting(false)
    }

    private func sectionView(_ section: LayoutNode, in rect: CGRect) -> some View {
        ItemView(node: section, source: settings.source, data: nil, size: rect.size, host: host,
                 environment: environment, occludes: occludes && style == "none", list: context)
            .position(x: rect.midX, y: rect.midY)
    }

    /// The editor's list: where it can grow to, outlined, and its rows where the layout stacks them, with examples.
    private func preview(in frame: CGRect) -> some View {
        let outline = RoundedRectangle(cornerRadius: 12)
        let content = (frames.listContent[node.id] ?? .zero).offsetBy(dx: -frame.minX, dy: -frame.minY)
        let context = self.context
        let definition = environment.definition(settings.name)
        return ZStack(alignment: .topLeading) {
            outline.fill(Color.accentColor.opacity(0.05))
            if style != "none" && content.height > 0 && content.width > 0 {
                environment.background(style, CGFloat(settings.cornerRadius), "all")
                    .clipShape(shape)
                    .overlay { ComponentBorder(edge: settings.border, shape: shape) }
                    .frame(width: content.width, height: content.height)
                    .offset(x: content.minX, y: content.minY)
            }
            ForEach(node.children.filter { $0.isStacked && !hidden.contains($0.id) }) { row in
                if let rect = frames.frames[row.id] {
                    let local = rect.offsetBy(dx: -frame.minX, dy: -frame.minY)
                    ItemView(node: row, source: settings.source,
                             data: row.isItem ? ListSamples.item(settings.source, kind: row.itemSettings.kind,
                                                                 finished: environment.showsFinishedDownload,
                                                                 provider: context.provider) : nil,
                             size: local.size, host: host, environment: environment, hidden: hidden, list: context)
                        .position(x: local.midX, y: local.midY)
                }
            }
        }
        .frame(width: frame.width, height: frame.height)
        .clipShape(outline)
        .overlay(alignment: settings.grow == .up ? .topLeading : .bottomLeading) {
            if content.height < frame.height - 24 && !settings.isRow {
                Label(definition?.title ?? (settings.source == .component ? "Missing \(settings.provider ?? "provider")" : settings.source.title),
                      systemImage: definition?.icon ?? settings.source.icon)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(Color.accentColor)
                    .padding(8)
            }
        }
        .overlay { outline.strokeBorder(Color.accentColor.opacity(0.5), style: StrokeStyle(lineWidth: 1.5, dash: [7, 5])) }
    }
}

/// An action a list row carries, like what clicking it does: `{ command, arg }`.
enum ListRowAction {
    static func decode(_ json: AnyJSON?) -> PieceAction? {
        guard let command = json?["command"]?.string, !command.isEmpty else { return nil }
        let arg = json?["arg"].flatMap { $0 == .null ? nil : $0 }
        if command == "navigate" { return PieceAction(kind: .navigate, target: arg?.string ?? "") }
        return PieceAction(kind: .command, target: command, arg: arg)
    }
}

/// What an item needs to know about the list it's in.
struct ItemListContext {
    var source: ListSource
    /// The list's id, which a provided list's rows are picked by.
    var listID = ""
    /// For a provided list, what its provider declares.
    var provider: ProviderSpec?

    /// Rows from the browser carry their own actions. A provider's rows only carry data: clicking one goes
    /// back to the provider's `select`, through Aria.
    var trusted: Bool { source != .component }
    /// Cards, downloads and card-style providers use bolder titles than tabs and bookmarks.
    var isCard: Bool { source.isCard || provider?.card == true }
    /// Autofill and card-style providers show their symbol on a soft square.
    var badgesIcon: Bool { source.badgesIcon || provider?.card == true }
}

/// One row of a list: an item drawn for what it shows, or a section. Its parts and components sit where
/// the layout places them inside it. Components inside an item draw once per row, each showing its row.
struct ItemView: View {
    let node: LayoutNode
    let source: ListSource
    /// What an item shows. Nil for a section.
    let data: AnyJSON?
    let size: CGSize
    let host: String
    let environment: LayoutEnvironment
    /// Parts the editor leaves out.
    var hidden: Set<String> = []
    var occludes = false
    /// The list it's in, when that's more than its source.
    var list: ItemListContext?

    @State private var isHovered = false

    private var context: ItemListContext { list ?? ItemListContext(source: source) }
    private var trusted: Bool { context.trusted }

    /// What clicking the row does: its own action, or for a provider's row, picking it.
    private var tap: PieceAction? {
        guard let data, !environment.isPreview else { return nil }
        if trusted { return ListRowAction.decode(data["tap"]) }
        guard let id = data["id"]?.string else { return nil }
        return PieceAction(kind: .command, target: "chooseRow", arg: ["list": AnyJSON(context.listID), "id": AnyJSON(id)])
    }

    var body: some View {
        let look = node.isItem ? node.itemSettings : nil
        let background = look?.background ?? "none"
        let radius = CGFloat(look?.cornerRadius ?? 0)
        let shape = ComponentShape(radius: radius, corners: "all")
        let fillShape = RoundedRectangle(cornerRadius: max(radius, 8), style: .continuous)
        let bounds = CGRect(origin: .zero, size: size)
        let selected = data?["selected"]?.bool == true
        let active = data?["active"]?.bool == true
        let tap = self.tap
        let row = data?["id"]?.string
        ZStack(alignment: .topLeading) {
            Color.clear
            ForEach(node.children.filter { !hidden.contains($0.id) }) { child in
                let natural = (child.isItemPart ? ComponentCatalog.itemParts[child.type] : environment.definition(child.name))?
                    .naturalSize ?? CGSize(width: 100, height: 16)
                let rect = child.layout.rect(in: bounds, natural: natural)
                Group {
                    if child.isItemPart {
                        ItemPartView(type: child.type, source: source, item: data ?? .null, size: rect.size,
                                     isHovered: isHovered, environment: environment,
                                     field: ItemPartField.field(of: child), list: context)
                    } else {
                        ComponentView(node: child.drawn(for: row), host: host,
                                      axis: rect.height > rect.width ? .vertical : .horizontal,
                                      fills: true, environment: environment, occludes: occludes && background == "none")
                    }
                }
                .frame(width: rect.width, height: rect.height)
                .position(x: rect.midX, y: rect.midY)
            }
        }
        .frame(width: size.width, height: size.height)
        .background {
            if selected {
                fillShape.fill(environment.accent.opacity(0.24))
            } else if active {
                fillShape.fill(Color.primary.opacity(isHovered ? 0.16 : 0.12))
            } else if tap != nil && isHovered {
                fillShape.fill(Color.primary.opacity(background == "subtle" ? 0.1 : 0.06))
            } else if background == "subtle" {
                fillShape.fill(Color.primary.opacity(0.06))
            }
        }
        .background {
            if background == "glass" || background == "solid" {
                environment.background(background, radius, "all").allowsHitTesting(false)
            }
        }
        .clipShape(shape)
        .overlay { if let look { ComponentBorder(edge: look.border, shape: shape).allowsHitTesting(false) } }
        .opacity(data?["dim"]?.bool == true && !active ? 0.78 : 1)
        // A whole item takes clicks, so one that misses a button doesn't reach the page.
        .modifier(SolidIf(enabled: node.isItem))
        .onHover { hovering in if node.isItem && !environment.isPreview { isHovered = hovering } }
        .onTapGestureIf(tap != nil) { if let tap { environment.perform(tap, "", host, .userAction, nil) } }
        .cursor(tap != nil ? .pointingHand : .arrow)
        .help(data?["help"]?.string ?? "")
        .modifier(DragIf(payload: !environment.isPreview ? data?["drag"]?.string : nil))
        .modifier(RowMenu(entries: !environment.isPreview ? data?["menu"]?.array ?? [] : [],
                          list: context, id: row, environment: environment))
        .modifier(OcclusionModifier(enabled: occludes && node.isItem))
    }
}

extension LayoutNode {
    /// A component inside a list item, as drawn for one row: named for the row, so it shows that row.
    func drawn(for row: String?) -> LayoutNode {
        guard let row else { return self }
        var copy = self
        copy.row = row
        return copy
    }
}

/// A row's right-click menu: `{ label, icon, command, arg, destructive, enabled }` entries, or `{ divider: true }`.
private struct RowMenu: ViewModifier {
    let entries: [AnyJSON]
    let list: ItemListContext
    let id: String?
    let environment: LayoutEnvironment

    private func action(_ entry: AnyJSON) -> PieceAction? {
        if list.trusted { return ListRowAction.decode(entry) }
        guard let id, let choice = entry["id"]?.string else { return nil }
        return PieceAction(kind: .command, target: "chooseRow",
            arg: ["list": AnyJSON(list.listID), "id": AnyJSON(id), "action": AnyJSON(choice)])
    }

    func body(content: Content) -> some View {
        if entries.isEmpty {
            content
        } else {
            content.contextMenu {
                ForEach(Array(entries.enumerated()), id: \.offset) { _, entry in
                    if entry["divider"]?.bool == true {
                        Divider()
                    } else if let label = entry["label"]?.string, let action = action(entry) {
                        Button(role: entry["destructive"]?.bool == true ? .destructive : nil) {
                            environment.perform(action, "", "", .userAction, nil)
                        } label: {
                            if let icon = entry["icon"]?.string { Label(label, systemImage: icon) } else { Text(label) }
                        }
                        .disabled(entry["enabled"]?.bool == false)
                    }
                }
            }
        }
    }
}

/// Only opted-in rows capture a center drop. Their outer quarters still reorder.
enum ListDropTarget: Equatable {
    case gap(Int), row(Int)

    static func resolve(_ point: CGPoint, rects: [CGRect], horizontal: Bool, targets: Set<Int>) -> Self {
        for index in targets where rects.indices.contains(index) {
            let rect = rects[index]
            let center = rect.insetBy(dx: horizontal ? rect.width / 4 : 0, dy: horizontal ? 0 : rect.height / 4)
            if center.contains(point) { return .row(index) }
        }
        return .gap(rects.filter { horizontal ? $0.midX < point.x : $0.midY < point.y }.count)
    }
}

/// One target spans all rows. The provider decides how to interpret the text.
private struct ListDrop: ViewModifier {
    let enabled: Bool
    let ids: [String?]
    let targets: Set<Int>
    let action: PieceAction?
    let owner: String
    /// Each row's frame, in the coordinates of the view this is on.
    let rects: [CGRect]
    let horizontal: Bool
    @Binding var target: ListDropTarget?
    let environment: LayoutEnvironment

    func body(content: Content) -> some View {
        if enabled {
            content.contentShape(Rectangle()).onDrop(of: [.plainText], delegate: Delegate(modifier: self))
        } else {
            content
        }
    }

    fileprivate func destination(at location: CGPoint) -> ListDropTarget {
        .resolve(location, rects: rects, horizontal: horizontal, targets: targets)
    }

    @MainActor
    fileprivate func drop(_ text: String, at destination: ListDropTarget) {
        guard let action else { return }
        var event: [String: AnyJSON] = ["text": AnyJSON(text), "before": .null]
        switch destination {
        case let .gap(index):
            if ids.indices.contains(index), let id = ids[index] { event["before"] = AnyJSON(id) }
        case let .row(index):
            guard ids.indices.contains(index), let id = ids[index] else { return }
            event["onto"] = AnyJSON(id)
        }
        environment.perform(action, owner, owner, .userAction, .object(event))
    }

    private struct Delegate: DropDelegate {
        let modifier: ListDrop

        func validateDrop(info: DropInfo) -> Bool { info.hasItemsConforming(to: [.plainText]) }

        func dropEntered(info: DropInfo) { modifier.target = modifier.destination(at: info.location) }

        func dropUpdated(info: DropInfo) -> DropProposal? {
            let next = modifier.destination(at: info.location)
            if modifier.target != next { modifier.target = next }
            return DropProposal(operation: .copy)
        }

        func dropExited(info: DropInfo) { modifier.target = nil }

        func performDrop(info: DropInfo) -> Bool {
            let destination = modifier.destination(at: info.location)
            modifier.target = nil
            guard let provider = info.itemProviders(for: [.plainText]).first else { return false }
            let modifier = modifier
            _ = provider.loadObject(ofClass: NSString.self) { value, _ in
                guard let text = value as? String else { return }
                DispatchQueue.main.async { modifier.drop(text, at: destination) }
            }
            return true
        }
    }
}

/// One part of an item, showing one thing about what the item is for. In the editor, a part with
/// nothing to show for the example still outlines where it is, so it can be found and moved.
struct ItemPartView: View {
    let type: String
    let source: ListSource
    let item: AnyJSON
    let size: CGSize
    var isHovered = false
    let environment: LayoutEnvironment
    /// The row's field it shows, for a part that shows one. Nil uses the one it's named for.
    var field: String?
    var list: ItemListContext?

    private static let statusColor: [String: Color] = ["info": .blue, "pending": .blue, "success": .green, "failure": .red]

    private var context: ItemListContext { list ?? ItemListContext(source: source) }
    private var id: String { item["id"]?.string ?? "" }
    private var status: String? { item["status"]?.string }
    private var trusted: Bool { context.trusted }
    private var isActive: Bool { item["active"]?.bool == true }
    private var isCard: Bool { context.isCard }
    private var badgesIcon: Bool { context.badgesIcon }
    /// The text, symbol or image it shows: the field it's bound to.
    private var value: String? {
        guard let name = field ?? ItemPartField.binding(of: type)?.field else { return nil }
        switch item[name] {
        case .string(let text): return text
        case .number(let number): return number.rounded() == number ? String(Int(number)) : String(number)
        default: return nil
        }
    }
    private var isDownloading: Bool { item["kind"]?.string == "download" && status == "pending" }
    /// A download in a notification card shows its progress, then its buttons, in one spot.
    private var swapsProgressAndButtons: Bool { item["kind"]?.string == "download" && source == .notices }

    struct Choice: Identifiable {
        let id: String
        let label: String
        let primary: Bool
        let destructive: Bool
        let action: PieceAction
    }

    /// Its buttons: each one's own command (for trusted sources), its notice response, or for a JS provider,
    /// a safe `chooseRow` callback carrying the button's `action` id back to `select`.
    private var choices: [Choice] {
        (item["actions"]?.array ?? []).compactMap { action in
            guard let actionID = action["id"]?.string, let label = action["label"]?.string else { return nil }
            let run: PieceAction?
            if trusted {
                run = ListRowAction.decode(action)
                    ?? (source == .notices
                        ? PieceAction(kind: .command, target: "respondNotice", arg: ["id": AnyJSON(id), "actionId": AnyJSON(actionID)])
                        : nil)
            } else if !id.isEmpty {
                run = PieceAction(kind: .command, target: "chooseRow",
                                  arg: ["list": AnyJSON(context.listID), "id": AnyJSON(id), "action": AnyJSON(actionID)])
            } else {
                run = nil
            }
            guard let run else { return nil }
            return Choice(id: actionID, label: label, primary: action["primary"]?.bool ?? false,
                          destructive: action["destructive"]?.bool ?? false, action: run)
        }
    }

    private var iconAction: PieceAction? {
        if trusted { return ListRowAction.decode(item["iconTap"]) }
        guard let action = item["iconAction"]?.string, !id.isEmpty else { return nil }
        return PieceAction(kind: .command, target: "chooseRow",
            arg: ["list": AnyJSON(context.listID), "id": AnyJSON(id), "action": AnyJSON(action)])
    }

    private var close: PieceAction? {
        if trusted { return ListRowAction.decode(item["close"]) }
        guard item["dismissible"]?.bool == true, !id.isEmpty else { return nil }
        return PieceAction(kind: .command, target: "chooseRow",
                           arg: ["list": AnyJSON(context.listID), "id": AnyJSON(id), "action": "dismiss"])
    }

    private var hasContent: Bool {
        switch type {
        case "ItemIcon", "ItemSource", "ItemTitle", "ItemMessage", "ItemBadge": value?.isEmpty == false
        // A card-style provider's row with no image still shows a globe, so its rows line up.
        case "ItemFavicon": value != nil || (context.provider?.card == true && item != .null)
        case "ItemProgress": trusted ? isDownloading : (item["progress"]?.number != nil)
        case "ItemActions": !choices.isEmpty
        case "ItemDismiss": close != nil
        case "ItemField": !(item["fields"]?.array ?? []).isEmpty
        case "ItemPictureInPicture": item["canPictureInPicture"]?.bool == true
        default: true
        }
    }

    /// A tab's close button waits for the pointer, unless it's the active tab.
    private var isWaitingForHover: Bool {
        type == "ItemDismiss" && item["closeOnHover"]?.bool == true && !isHovered && !isActive && !environment.isPreview
    }

    @ViewBuilder
    var body: some View {
        let swaps = swapsProgressAndButtons && (type == "ItemProgress" || type == "ItemActions")
        if hasContent {
            if !isWaitingForHover { content(size) }
        } else if environment.isPreview && !swaps {
            RoundedRectangle(cornerRadius: 4)
                .strokeBorder(Color.secondary.opacity(0.45), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                .overlay {
                    Text(ComponentCatalog.itemParts[type]?.title ?? type)
                        .font(.system(size: min(10, max(6, size.height * 0.6))))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
        }
    }

    private func perform(_ action: PieceAction) {
        guard !environment.isPreview else { return }
        environment.perform(action, "", "", .userAction, nil)
    }

    /// A symbol on a soft square, as suggestions show them.
    private func badge<Content: View>(_ size: CGSize, @ViewBuilder content: () -> Content) -> some View {
        let side = min(size.width, size.height)
        return content()
            .frame(width: side, height: side)
            .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: max(4, side / 5), style: .continuous))
            .frame(width: size.width, height: size.height)
    }

    @ViewBuilder
    private func content(_ size: CGSize) -> some View {
        let lines = { (lineHeight: CGFloat) in max(1, Int(size.height / lineHeight)) }
        let side = min(size.width, size.height)
        switch type {
        case "ItemIcon":
            let symbol = Image(systemName: value ?? "bell")
            if badgesIcon {
                badge(size) {
                    symbol.font(.system(size: max(8, side * 0.46), weight: .medium)).foregroundStyle(.secondary)
                }
            } else {
                let tint: Color = status.flatMap { Self.statusColor[$0] } ?? (isActive ? environment.accent : .secondary)
                let glyph = symbol
                    .font(.system(size: max(8, side * 0.7)))
                    .foregroundStyle(tint)
                    .frame(width: size.width, height: size.height)
                if let iconTap = iconAction {
                    Button { perform(iconTap) } label: { glyph.contentShape(Rectangle()) }.buttonStyle(.plain)
                } else {
                    glyph
                }
            }
        case "ItemFavicon":
            let image = environment.favicon(value ?? "")
            if badgesIcon {
                badge(size) { favicon(image, side: side * 0.56) }
            } else {
                favicon(image, side: side).frame(width: size.width, height: size.height)
            }
        case "ItemSource":
            Text(value ?? "")
                .font(.system(size: max(8, min(13, size.height * 0.84)), weight: .semibold)).foregroundStyle(.tertiary)
                .lineLimit(lines(12))
                .frame(width: size.width, height: size.height, alignment: .topLeading)
        case "ItemTitle":
            let points = isCard ? max(10, min(17, size.height * 0.76)) : max(10, min(17, size.height * 0.8))
            Text(value ?? "")
                .font(.system(size: points, weight: isCard ? .semibold : isActive ? .medium : .regular))
                .lineLimit(lines(points * 1.25))
                .frame(width: size.width, height: size.height, alignment: isCard ? .topLeading : .leading)
        case "ItemMessage":
            let points = max(9, min(14, size.height * 0.8))
            Text(value ?? "")
                .font(.system(size: points)).foregroundStyle(.secondary)
                .lineLimit(lines(points * 1.2)).truncationMode(.middle)
                .frame(width: size.width, height: size.height, alignment: isCard ? .topLeading : .leading)
        case "ItemBadge":
            Text(value ?? "")
                .font(.system(size: max(9, min(13, size.height * 0.7)), weight: isCard ? .semibold : .regular))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .frame(width: size.width, height: size.height, alignment: .trailing)
        case "ItemProgress":
            ProgressView(value: min(1, max(0, item["progress"]?.number ?? 0)))
                .progressViewStyle(.linear)
                .tint(.blue)
                .controlSize(.small)
                .frame(width: size.width, height: size.height)
        case "ItemActions":
            HStack(spacing: 6) {
                Spacer(minLength: 0)
                ForEach(choices) { choice in
                    Button { perform(choice.action) } label: {
                        Text(choice.label)
                            .font(.system(size: 11, weight: choice.primary ? .semibold : .medium))
                            .foregroundStyle(choice.primary ? Color.white : choice.destructive ? Color.red : Color.primary)
                            .padding(.horizontal, 10)
                            .frame(maxHeight: .infinity)
                            .background(choice.primary ? Color.blue : choice.destructive ? Color.red.opacity(0.14)
                                        : Color.primary.opacity(0.09), in: Capsule())
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
            .frame(width: size.width, height: size.height)
        case "ItemDismiss":
            Button { if let close { perform(close) } } label: {
                Image(systemName: "xmark")
                    .font(.system(size: max(7, side * 0.55), weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: size.width, height: size.height)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(item["dismissLabel"]?.string ?? "Dismiss")
        case "ItemField":
            NoticeFieldsView(item: item, size: size, environment: environment) {
                if let primary = choices.first(where: \.primary) { perform(primary.action) }
            }
        case _ where LayoutDocument.videoPartTypes.contains(type):
            VideoPartButton(type: type, item: item, size: size, perform: perform)
        default:
            EmptyView()
        }
    }

    @ViewBuilder
    private func favicon(_ image: NSImage?, side: CGFloat) -> some View {
        if let image {
            Image(nsImage: image).resizable().interpolation(.high).scaledToFit()
                .frame(width: side, height: side)
                .clipShape(RoundedRectangle(cornerRadius: max(2, side / 6), style: .continuous))
        } else {
            Image(systemName: "globe").font(.system(size: max(8, side * 0.82), weight: .medium)).foregroundStyle(.secondary)
        }
    }
}

/// One of a video control's buttons, or its speed, which switches between 1× and the last speed.
private struct VideoPartButton: View {
    let type: String
    let item: AnyJSON
    let size: CGSize
    let perform: (PieceAction) -> Void

    @State private var isHovered = false

    /// The row's command each part runs.
    private var key: String {
        switch type {
        case "ItemSlower": "slower"
        case "ItemFaster": "faster"
        case "ItemSpeed": "toggle"
        case "ItemPictureInPicture": "pip"
        case "ItemSkipBack": "back"
        default: "forward"
        }
    }

    var body: some View {
        let side = min(size.width, size.height)
        let action = ListRowAction.decode(item[key])
        Button { if let action { perform(action) } } label: {
            Group {
                if type == "ItemSpeed" {
                    Text(item["speed"]?.string ?? "1.00×")
                        .font(.system(size: max(9, min(16, size.height * 0.5)), weight: .semibold).monospacedDigit())
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                } else {
                    Image(systemName: ComponentCatalog.itemParts[type]?.icon ?? "circle")
                        .font(.system(size: max(8, side * 0.5), weight: .semibold))
                }
            }
            .frame(width: size.width, height: size.height)
            .background(Color.primary.opacity(isHovered && action != nil ? 0.14 : 0),
                        in: RoundedRectangle(cornerRadius: max(3, min(7, side / 3)), style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .help(ComponentCatalog.itemParts[type]?.title ?? "")
        .accessibilityLabel(type == "ItemSpeed" ? "Speed \(item["speed"]?.string ?? "")" : ComponentCatalog.itemParts[type]?.title ?? "")
    }
}

/// What a dialog card asks for, one field under another. What's typed goes to the card as it's typed,
/// and Return picks its main button.
private struct NoticeFieldsView: View {
    let item: AnyJSON
    let size: CGSize
    let environment: LayoutEnvironment
    let submit: () -> Void

    @State private var values: [String: String] = [:]

    private var fields: [AnyJSON] { item["fields"]?.array ?? [] }

    var body: some View {
        let count = CGFloat(max(1, fields.count))
        let height = max(18, (size.height - 8 * (count - 1)) / count)
        VStack(spacing: 8) {
            ForEach(Array(fields.enumerated()), id: \.offset) { index, field in
                let fieldID = field["id"]?.string ?? String(index)
                let binding = Binding(
                    get: { values[fieldID] ?? field["value"]?.string ?? "" },
                    set: { text in
                        values[fieldID] = text
                        guard !environment.isPreview else { return }
                        environment.perform(PieceAction(kind: .command, target: "setNoticeField",
                                                        arg: ["id": item["id"] ?? .null, "field": AnyJSON(fieldID), "value": AnyJSON(text)]),
                                            "", "", .userAction, nil)
                    })
                let placeholder = field["placeholder"]?.string ?? ""
                Group {
                    if field["secure"]?.bool == true {
                        SecureField(placeholder, text: binding)
                    } else {
                        TextField(placeholder, text: binding)
                    }
                }
                .textFieldStyle(.plain)
                .font(.system(size: 12))
                .padding(.horizontal, 8)
                .frame(height: height)
                .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                .onSubmit(submit)
                .disabled(environment.isPreview)
            }
        }
        .frame(width: size.width, height: size.height, alignment: .top)
    }
}

/// What the editor shows in each kind of item.
enum ListSamples {
    static func item(_ source: ListSource, kind: String, finished: Bool = false, provider: ProviderSpec? = nil) -> AnyJSON {
        switch source {
        case .notices: notice(kind: kind, finished: finished)
        case .component: provider?.sample(kind: kind) ?? ["id": AnyJSON("preview-\(kind)"), "kind": AnyJSON(kind)]
        case .autofill:
            switch kind {
            case "passkey":
                ["id": "preview-passkey", "kind": "passkey", "icon": "person.badge.key.fill", "title": "alice@example.com",
                 "message": "Passkey for example.com"]
            case "generate":
                ["id": "preview-generate", "kind": "generate", "icon": "key.fill", "title": "Use Strong Password",
                 "message": "Kd4fRw-bX9mQp-2vNcLh"]
            case "manage":
                ["id": "preview-manage", "kind": "manage", "icon": "ellipsis.circle", "title": "Passwords…"]
            default:
                ["id": "preview-login", "kind": "login", "icon": "key.fill", "title": "alice@example.com",
                 "message": "example.com", "selected": true]
            }
        case .video:
            ["id": "preview-video", "kind": "video", "speed": "1.50×", "canPictureInPicture": true]
        }
    }

    private static func downloadActions(_ finished: Bool) -> AnyJSON {
        finished
            ? [["id": "reveal", "label": "Reveal"], ["id": "open", "label": "Open", "primary": true]]
            : [["id": "cancel", "label": "Cancel"]]
    }

    private static func download(finished: Bool) -> AnyJSON {
        finished
            ? ["id": "preview-download", "kind": "download", "icon": "checkmark.circle.fill", "title": "report.pdf",
               "message": "4 MB · Finished", "status": "success", "progress": 1, "downloadId": "preview",
               "actions": downloadActions(true)]
            : ["id": "preview-download", "kind": "download", "icon": "arrow.down.circle", "title": "report.pdf",
               "message": "2.4 MB of 4 MB · 1.2 MB/s", "status": "pending", "progress": 0.6, "downloadId": "preview",
               "actions": downloadActions(false)]
    }

    private static func notice(kind: String, finished: Bool) -> AnyJSON {
        let close: AnyJSON = ["command": "dismissNotice"]
        switch kind {
        case "download":
            return finished
                ? ["id": "preview-download", "kind": "download", "icon": "checkmark.circle", "source": "Downloads",
                   "title": "report.pdf", "message": "4 MB · Finished", "status": "success", "progress": 1,
                   "downloadId": "preview", "actions": downloadActions(true), "close": close]
                : ["id": "preview-download", "kind": "download", "icon": "arrow.down.circle", "source": "Downloads",
                   "title": "Downloading report.pdf", "message": "2.4 MB of 4 MB", "status": "pending", "progress": 0.6,
                   "downloadId": "preview", "actions": downloadActions(false), "close": close]
        case "permission":
            return ["id": "preview-permission", "kind": "permission", "icon": "mic", "source": "example.com",
                    "title": "Allow microphone access?", "message": "This site wants to use your microphone.",
                    "status": "pending", "close": close, "actions": [
                        ["id": "deny", "label": "Deny"], ["id": "allow", "label": "Allow", "primary": true]]]
        case "dialog":
            return ["id": "preview-dialog", "kind": "dialog", "icon": "text.bubble", "source": "example.com",
                    "title": "example.com asks", "message": "What should this list be called?",
                    "status": "pending", "close": close,
                    "fields": [["id": "text", "placeholder": "", "value": "Weekend reading"]],
                    "actions": [["id": "cancel", "label": "Cancel"], ["id": "ok", "label": "OK", "primary": true]]]
        case "login":
            return ["id": "preview-login", "kind": "login", "icon": "person.badge.key", "source": "intranet.example.com",
                    "title": "Sign in to intranet.example.com", "message": "This site needs a username and password.",
                    "status": "pending", "close": close,
                    "fields": [["id": "username", "placeholder": "Username", "value": "ryan"],
                               ["id": "password", "placeholder": "Password", "secure": true]],
                    "actions": [["id": "cancel", "label": "Cancel"], ["id": "signIn", "label": "Sign In", "primary": true]]]
        default:
            return ["id": "preview-custom", "kind": "custom", "icon": "bell.fill", "source": "Reading List",
                    "title": "Saved for later", "message": "“How browsers paint” was added to your list.",
                    "status": "success", "close": close, "actions": [["id": "open", "label": "Open", "primary": true]]]
        }
    }
}

/// A dropdown a piece asked for. It is drawn at window level so the component's clipping
/// and the components placed after it can't cover it.
struct PieceDropdown: Identifiable {
    let id: String
    let anchor: Anchor<CGRect>
    let content: Piece
    let node: LayoutNode
    let host: String
    let path: String
}

struct PieceDropdownKey: PreferenceKey {
    static let defaultValue: [PieceDropdown] = []

    static func reduce(value: inout [PieceDropdown], nextValue: () -> [PieceDropdown]) {
        value.append(contentsOf: nextValue())
    }
}

/// Whether the pointer is over an open dropdown. A text field that loses focus to a click in its
/// own dropdown waits for that click to finish, so the click still lands.
@MainActor
enum PieceDropdownPointer {
    static var isInside = false
}

private struct DropdownAnchor: ViewModifier {
    let piece: Piece
    let node: LayoutNode
    let host: String
    let path: String
    let enabled: Bool

    private static let leafKindsWithoutDropdown: Set<String> = ["text", "icon", "favicon", "spacer", "divider"]

    @ViewBuilder
    func body(content: Content) -> some View {
        if Self.leafKindsWithoutDropdown.contains(piece.kind) {
            content
        } else {
            // One shape whether or not the dropdown is open: branching here would rebuild the piece
            // when suggestions appear, taking focus from a text field inside it mid-typing.
            let dropdown = enabled ? piece.dropdown.first : nil
            content.transformAnchorPreference(key: PieceDropdownKey.self, value: .bounds) { [node, host, path] value, anchor in
                guard let dropdown else { return }
                value.append(PieceDropdown(id: "\(node.key)/\(path)", anchor: anchor, content: dropdown,
                                          node: node, host: host, path: path))
            }
        }
    }
}

/// Draws each open dropdown just under the piece that owns it, as wide as that piece.
struct PieceDropdownLayer: View {
    let dropdowns: [PieceDropdown]
    let environment: LayoutEnvironment

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .topLeading) {
                ForEach(dropdowns) { dropdown in
                    let rect = proxy[dropdown.anchor]
                    PieceView(piece: dropdown.content, path: "\(dropdown.path).dropdown", node: dropdown.node,
                              host: dropdown.host, axis: .vertical, environment: environment)
                        .frame(width: rect.width, alignment: .topLeading)
                        .fixedSize(horizontal: false, vertical: true)
                        .shadow(color: .black.opacity(0.25), radius: 16, y: 8)
                        .webViewOcclusionRegion()
                        .onHover { PieceDropdownPointer.isInside = $0 }
                        .onDisappear { PieceDropdownPointer.isInside = false }
                        .offset(x: rect.minX, y: rect.maxY + 4)
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
        }
    }
}

struct OcclusionModifier: ViewModifier {
    let enabled: Bool
    func body(content: Content) -> some View {
        if enabled { content.webViewOcclusionRegion() } else { content }
    }
}

/// A placed component: what its file renders, with the background it asks for.
struct ComponentView: View {
    let node: LayoutNode
    /// The component placed in the window that this one sits in, or this one.
    let host: String
    let axis: Axis
    /// Fill the frame the layout gives it, rather than taking its own size.
    let fills: Bool
    /// Fill only the frame's width, and take the content's height.
    var fitsHeight = false
    let environment: LayoutEnvironment
    /// Keep the page from taking clicks under it. A component that draws no background
    /// only covers what it draws, so the page stays usable around it.
    var occludes = false

    var body: some View {
        let props = environment.props[node.name] ?? [:]
        let transparent = (props["background"]?.string ?? "none") == "none" && (props["border"]?.string ?? "none") == "none"
        let style = props["background"]?.string ?? "none"
        let radius = CGFloat(props["cornerRadius"]?.number ?? 14)
        let corners = props["corners"]?.string ?? "all"
        let border = props["border"]?.string ?? "none"
        let shape = ComponentShape(radius: style == "none" && border != "outline" ? 0 : radius, corners: corners)
        Group {
            if let definition = environment.definition(node.name), let app = definition.application, let owner = definition.identity {
                if environment.isPreview {
                    Label(definition.title, systemImage: definition.icon).frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    InstalledApplication(surface: ApplicationSurface(document: app, owner: owner,
                        export: definition.baseType ?? definition.type, range: definition.services[app.contract] ?? ""))
                }
            } else if let tree = environment.trees[node.name] {
                PieceView(piece: tree, path: "0", node: node, host: host, axis: axis, environment: environment)
            } else if environment.isPreview {
                let error = environment.errors[node.name]
                Label(error ?? (environment.definition(node.name) == nil ? "Missing \(node.type)" : "Rendering…"),
                      systemImage: error == nil ? "hourglass" : "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(error == nil ? Color.secondary : Color.orange)
                    .padding(6)
            }
        }
        .padding(.horizontal, CGFloat(props["paddingX"]?.number ?? 0))
        .padding(.vertical, CGFloat(props["paddingY"]?.number ?? 0))
        .modifier(OcclusionModifier(enabled: occludes && transparent))
        .frame(maxWidth: fills ? .infinity : nil, maxHeight: fills && !fitsHeight ? .infinity : nil, alignment: .topLeading)
        .background {
            if style != "none" { environment.background(style, radius, corners).allowsHitTesting(false) }
        }
        .clipShape(shape)
        .overlay { ComponentBorder(edge: border, shape: shape).allowsHitTesting(false) }
        .modifier(SolidIf(enabled: !transparent))
        .modifier(OcclusionModifier(enabled: occludes && !transparent))
    }
}

/// Takes clicks across the whole frame, not only where something is drawn.
private struct SolidIf: ViewModifier {
    let enabled: Bool
    func body(content: Content) -> some View {
        if enabled { content.contentShape(Rectangle()) } else { content }
    }
}

/// A hairline along one edge of a component, or around it.
private struct ComponentBorder: View {
    let edge: String
    let shape: ComponentShape

    var body: some View {
        switch edge {
        case "outline":
            shape.stroke(Color.primary.opacity(0.14), lineWidth: 1)
        case "left", "right", "top", "bottom":
            let vertical = edge == "left" || edge == "right"
            let alignment: Alignment = switch edge { case "left": .leading; case "right": .trailing; case "top": .top; default: .bottom }
            Rectangle().fill(Color.white.opacity(0.18))
                .frame(width: vertical ? 1 : nil, height: vertical ? nil : 1)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: alignment)
        default:
            EmptyView()
        }
    }
}

private struct GroupHoveredKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// Whether the pointer is over the nearest piece marked `hoverGroup`.
    var ariaGroupHovered: Bool {
        get { self[GroupHoveredKey.self] }
        set { self[GroupHoveredKey.self] = newValue }
    }
}

/// One piece and everything inside it.
struct PieceView: View {
    let piece: Piece
    /// Its position in the tree, which identifies its buttons.
    let path: String
    /// The placed component this piece belongs to.
    let node: LayoutNode
    let host: String
    /// The direction its parent lays it out in.
    let axis: Axis
    let environment: LayoutEnvironment

    var body: some View {
        content
            .padding(.horizontal, CGFloat(piece.padding?.first ?? 0))
            .padding(.vertical, CGFloat(piece.padding?.last ?? 0))
            .frame(width: piece.width.map { CGFloat($0) }, height: piece.height.map { CGFloat($0) })
            .frame(minWidth: piece.minWidth.map { CGFloat($0) }, maxWidth: piece.maxWidth.map { CGFloat($0) },
                   minHeight: piece.minHeight.map { CGFloat($0) }, maxHeight: piece.maxHeight.map { CGFloat($0) })
            .frame(maxWidth: piece.grow && axis == .horizontal ? .infinity : nil,
                   maxHeight: piece.grow && axis == .vertical ? .infinity : nil,
                   alignment: piece.kind == "text" ? .leading : .center)
            .modifier(PieceDecoration(piece: piece, id: "\(node.key)/\(path)", component: node.name, host: host, environment: environment))
            .modifier(DropdownAnchor(piece: piece, node: node, host: host, path: path, enabled: !environment.isPreview))
    }

    private var color: Color? { PieceColor.parse(piece.color, accent: environment.accent) }

    @ViewBuilder private var content: some View {
        switch piece.kind {
        case "row", "column":
            let vertical = piece.kind == "column"
            stack(vertical: vertical) { children(vertical: vertical) }
        case "layers":
            ZStack(alignment: Alignment(horizontal: horizontalAlignment, vertical: verticalAlignment)) {
                ForEach(Array(piece.children.enumerated()), id: \.offset) { index, child in
                    PieceView(piece: child, path: "\(path).\(index)", node: node, host: host, axis: axis, environment: environment)
                }
            }
        case "scroll":
            let vertical = piece.direction != "row"
            ScrollViewReader { proxy in
                let end = "\(node.key)/\(path)/end"
                ScrollView(vertical ? .vertical : .horizontal) {
                    if vertical {
                        LazyVStack(alignment: horizontalAlignment, spacing: CGFloat(piece.spacing ?? 8)) {
                            children(vertical: true)
                            if piece.followEnd != nil { Color.clear.frame(height: 0).id(end) }
                        }
                    } else {
                        LazyHStack(alignment: verticalAlignment, spacing: CGFloat(piece.spacing ?? 8)) {
                            children(vertical: false)
                            if piece.followEnd != nil { Color.clear.frame(width: 0).id(end) }
                        }
                    }
                }
                .scrollIndicators(piece.indicators ? .automatic : .hidden)
                .onChange(of: piece.followEnd, initial: true) { _, value in
                    if value != nil { proxy.scrollTo(end, anchor: vertical ? .bottom : .trailing) }
                }
            }
        case "spacer":
            Spacer(minLength: 0)
        case "divider":
            Divider()
        case "text":
            Text(piece.text ?? "")
                .font(font)
                .monospacedDigit()
                .foregroundStyle(color ?? (piece.style == "secondary" || piece.style == "caption" ? .secondary : .primary))
                .lineLimit(piece.lineLimit.map { Int(min(10000, max(1, $0))) } ?? (piece.style == "title" ? 1 : nil))
                .truncationMode(piece.truncate == "middle" ? .middle : piece.truncate == "head" ? .head : .tail)
        case "icon":
            Image(systemName: piece.icon ?? "questionmark")
                .font(.system(size: CGFloat(piece.size ?? 13), weight: Self.weight(piece.weight) ?? .semibold))
                .foregroundStyle(color ?? .primary)
        case "favicon":
            let size = CGFloat(piece.size ?? 16)
            if let image = environment.favicon(piece.src ?? "") {
                Image(nsImage: image).resizable().interpolation(.high).scaledToFit()
                    .frame(width: size, height: size)
                    .clipShape(RoundedRectangle(cornerRadius: max(2, size / 5), style: .continuous))
            } else {
                Image(systemName: piece.icon ?? "globe")
                    .font(.system(size: size * 0.8, weight: .medium))
                    .foregroundStyle(color ?? .secondary)
                    .frame(width: size, height: size)
            }
        case "progress":
            Group {
                if let value = piece.value { ProgressView(value: min(max(value, 0), 1)) } else { ProgressView() }
            }
            .progressViewStyle(.linear)
            .controlSize(.small)
            .tint(color ?? environment.accent)
        case "switch":
            Toggle(isOn: Binding(get: { piece.on }, set: { value in
                if let action = piece.action { environment.perform(action, node.name, host, currentControlOrigin(), .bool(value)) }
            })) {
                if let label = piece.label { Text(label).font(.system(size: CGFloat(piece.size ?? 12))) }
            }
            .toggleStyle(.switch)
            .controlSize(.mini)
            .disabled(!piece.enabled)
        case "textField":
            PieceTextField(piece: piece, id: "\(node.key)/\(path)", component: node.name, host: host, environment: environment)
        case "dragRegion":
            WindowDragHandle().frame(maxWidth: .infinity, maxHeight: .infinity)
        case "webview":
            let radius = CGFloat(piece.cornerRadius ?? 0)
            if environment.isPreview || environment.webView == nil {
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(Color.primary.opacity(0.05))
                    .overlay {
                        VStack(spacing: 4) {
                            Image(systemName: "globe")
                                .font(.system(size: 16, weight: .medium))
                                .foregroundStyle(.secondary)
                            Text(piece.tab ?? "Active WebView")
                                .font(.system(size: 10.5, design: .monospaced))
                                .foregroundStyle(.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let renderWebView = environment.webView {
                renderWebView(piece.tab, radius)
                    .id("piece-webview-\(piece.tab ?? "active")")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .simultaneousGesture(TapGesture().onEnded {
                        if let onFocus = piece.onFocus {
                            environment.perform(onFocus, node.name, host, .userAction, piece.tab.map(AnyJSON.string))
                        }
                    })
            }
        case "button":
            PieceButton(piece: piece, path: path, node: node, host: host, environment: environment)
        default:
            if environment.isPreview {
                Label("Unknown piece \(piece.kind)", systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(.orange)
            }
        }
    }

    private func children(vertical: Bool) -> some View {
        ForEach(Array(piece.children.enumerated()), id: \.offset) { index, child in
            if child.kind == "spacer" {
                Spacer(minLength: 0).layoutPriority(-1)
            } else {
                let view = PieceView(piece: child, path: "\(path).\(index)", node: node, host: host,
                                     axis: vertical ? .vertical : .horizontal, environment: environment)
                // Down a column, pieces take the full width unless they are spacers.
                if vertical {
                    view.frame(maxWidth: .infinity, alignment: Alignment(horizontal: horizontalAlignment, vertical: .center))
                } else {
                    view
                }
            }
        }
    }

    private func stack<Content: View>(vertical: Bool, @ViewBuilder content: () -> Content) -> some View {
        let spacing = CGFloat(piece.spacing ?? 8)
        let layout = vertical
            ? AnyLayout(VStackLayout(alignment: horizontalAlignment, spacing: spacing))
            : AnyLayout(HStackLayout(alignment: verticalAlignment, spacing: spacing))
        return layout { content() }
    }

    private var horizontalAlignment: HorizontalAlignment {
        switch piece.align { case "center": .center; case "trailing": .trailing; default: .leading }
    }

    private var verticalAlignment: VerticalAlignment {
        switch piece.align { case "top": .top; case "bottom": .bottom; default: .center }
    }

    static func weight(_ name: String?) -> Font.Weight? {
        switch name {
        case "light": .light
        case "regular": .regular
        case "medium": .medium
        case "semibold": .semibold
        case "bold": .bold
        case "heavy": .heavy
        default: nil
        }
    }

    private var font: Font {
        if let size = piece.size {
            return .system(size: CGFloat(size), weight: Self.weight(piece.weight) ?? .regular,
                           design: piece.monospaced ? .monospaced : .default)
        }
        let base: Font = switch piece.style {
        case "title": .headline
        case "caption": .caption
        case "secondary": .callout
        default: .body
        }
        let weighted = base.weight(Self.weight(piece.weight) ?? (piece.style == "title" ? .semibold : .regular))
        return piece.monospaced ? weighted.monospacedDigit() : weighted
    }
}

/// The options any piece takes: colours, borders, a tap action, a menu, dragging and dropping, hover.
private struct PieceDecoration: ViewModifier {
    let piece: Piece
    let id: String
    let component: String
    let host: String
    let environment: LayoutEnvironment

    @Environment(\.ariaGroupHovered) private var groupHovered
    @State private var isHovered = false
    @State private var isTargeted = false

    private var tracksHover: Bool { piece.hoverGroup || piece.hoverBackground != nil }
    /// Buttons, switches and text fields run their own actions.
    private var tappable: Bool { piece.action != nil && !["button", "switch", "textField"].contains(piece.kind) }

    func body(content: Content) -> some View {
        let radius = CGFloat(piece.cornerRadius ?? 7)
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        let fill = (isHovered ? PieceColor.parse(piece.hoverBackground, accent: environment.accent) : nil)
            ?? PieceColor.parse(piece.background, accent: environment.accent)
        content
            .background {
                if piece.background == "glass" {
                    environment.background("glass", radius, "all").allowsHitTesting(false)
                } else if let fill {
                    shape.fill(fill)
                }
            }
            .overlay {
                if let border = PieceColor.parse(piece.border, accent: environment.accent) {
                    shape.strokeBorder(border, lineWidth: 1).allowsHitTesting(false)
                }
                if isTargeted {
                    shape.fill(environment.accent.opacity(0.14))
                        .overlay { shape.strokeBorder(environment.accent.opacity(0.8), lineWidth: 1) }
                        .allowsHitTesting(false)
                }
            }
            .modifier(ShapeIf(enabled: tappable || piece.drag != nil || piece.onDrop != nil || !piece.menu.isEmpty || tracksHover, shape: shape))
            .onTapGestureIf(tappable && !environment.isPreview) {
                if let action = piece.action { environment.perform(action, component, host, .userAction, nil) }
            }
            .modifier(HelpIf(text: piece.kind == "button" ? nil : piece.help))
            .modifier(MenuIf(items: piece.menu, run: { action in environment.perform(action, component, host, currentControlOrigin(), nil) }))
            .modifier(DragIf(payload: environment.isPreview ? nil : piece.drag))
            .modifier(DropIf(enabled: piece.onDrop != nil && !environment.isPreview, isTargeted: $isTargeted) { text in
                if let action = piece.onDrop { environment.perform(action, component, host, .userAction, .string(text)) }
            })
            .modifier(HoverIf(enabled: tracksHover, isHovered: $isHovered))
            .environment(\.ariaGroupHovered, piece.hoverGroup ? isHovered : groupHovered)
            .opacity(piece.opacity ?? 1)
            .opacity(piece.showOnHover && !groupHovered && !environment.isPreview ? 0 : 1)
            .allowsHitTesting(!(piece.showOnHover && !groupHovered && !environment.isPreview))
            .cursor(tappable ? .pointingHand : .arrow)
    }
}

private struct ShapeIf: ViewModifier {
    let enabled: Bool
    let shape: RoundedRectangle
    func body(content: Content) -> some View {
        if enabled { content.contentShape(shape) } else { content }
    }
}

private struct HelpIf: ViewModifier {
    let text: String?
    func body(content: Content) -> some View {
        if let text { content.help(text) } else { content }
    }
}

private struct HoverIf: ViewModifier {
    let enabled: Bool
    @Binding var isHovered: Bool
    func body(content: Content) -> some View {
        if enabled { content.onHover { isHovered = $0 } } else { content }
    }
}

private struct MenuIf: ViewModifier {
    let items: [MenuItem]
    let run: (PieceAction) -> Void
    func body(content: Content) -> some View {
        if items.isEmpty {
            content
        } else {
            content.contextMenu {
                ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                    if item.divider {
                        Divider()
                    } else {
                        Button(role: item.destructive ? .destructive : nil) {
                            if let action = item.action { run(action) }
                        } label: {
                            if let icon = item.icon { Label(item.label ?? "", systemImage: icon) } else { Text(item.label ?? "") }
                        }
                        .disabled(!item.enabled)
                    }
                }
            }
        }
    }
}

private struct DragIf: ViewModifier {
    let payload: String?
    func body(content: Content) -> some View {
        if let payload { content.onDrag { NSItemProvider(object: payload as NSString) } } else { content }
    }
}

/// Accepts dropped text or links, and hands what was dropped to the piece's function.
private struct DropIf: ViewModifier {
    let enabled: Bool
    @Binding var isTargeted: Bool
    let received: (String) -> Void

    func body(content: Content) -> some View {
        if enabled {
            content.onDrop(of: [.plainText, .url], isTargeted: $isTargeted) { providers in
                guard let provider = providers.first else { return false }
                if provider.canLoadObject(ofClass: NSString.self) {
                    _ = provider.loadObject(ofClass: NSString.self) { value, _ in
                        guard let text = value as? String else { return }
                        DispatchQueue.main.async { received(text) }
                    }
                } else {
                    _ = provider.loadObject(ofClass: NSURL.self) { value, _ in
                        guard let url = value as? URL else { return }
                        DispatchQueue.main.async { received(url.absoluteString) }
                    }
                }
                return true
            }
        } else {
            content
        }
    }
}

private extension View {
    @ViewBuilder func onTapGestureIf(_ enabled: Bool, perform: @escaping () -> Void) -> some View {
        if enabled { onTapGesture(perform: perform) } else { self }
    }
}

/// Keys typed between a command that asks a field for the keyboard (⌘T, ⌘L, ⌘F) and the field
/// taking it. The field only appears once its component renders and its panel opens, which takes a
/// moment; without this, the first keys would go to the page. They're replayed into the field once it
/// has focus, or sent on where they were going if no field takes it.
@MainActor
enum FocusKeyBuffer {
    private static var monitor: Any?
    private static weak var window: NSWindow?
    private static var held: [NSEvent] = []
    private static var expiry: Task<Void, Never>?

    /// Starts holding keys typed into `window`, unless a text field there already has the keyboard.
    static func start(in window: NSWindow?) {
        guard let window, !(window.firstResponder is NSTextView) else { return }
        stop()
        self.window = window
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            nonisolated(unsafe) let event = event
            return MainActor.assumeIsolated { hold(event) } ? nil : event
        }
        expiry = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            if !Task.isCancelled { flush() }
        }
    }

    /// Replays the held keys once a text field in `window` has the keyboard, checking again for a
    /// moment while it's on its way.
    static func release(in window: NSWindow?, attempts: Int = 30) {
        guard monitor != nil, let window, window === self.window else { return }
        if window.firstResponder is NSTextView { flush(); return }
        guard attempts > 0 else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.02) { release(in: window, attempts: attempts - 1) }
    }

    /// Drops the held keys, as when Esc stops typing the address.
    static func cancel() { stop() }

    /// Whether `event` is held back, to be replayed later.
    private static func hold(_ event: NSEvent) -> Bool {
        guard let window, event.window === window else { return false }
        if event.keyCode == 53 { cancel(); return false }
        let modifiers = event.modifierFlags.intersection([.command, .control])
        let isPaste = modifiers == [.command] && event.charactersIgnoringModifiers?.lowercased() == "v"
        guard modifiers.isEmpty || isPaste else { return false }
        held.append(event)
        // The field took the keyboard without asking for these: send them now, in order.
        if window.firstResponder is NSTextView { flush() }
        return true
    }

    private static func flush() {
        let events = held
        stop()
        for event in events { NSApp.postEvent(event, atStart: false) }
    }

    private static func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        held = []
        expiry?.cancel()
        expiry = nil
        window = nil
    }
}

/// A text field bound to a key of its component's own state, or showing the `text` it's given, like
/// the address being typed, which it reports with onChange. It can run actions on keys.
struct PieceTextField: View {
    let piece: Piece
    let id: String
    let component: String
    let host: String
    let environment: LayoutEnvironment

    @FocusState private var isFocused: Bool
    @State private var wasFocused = false
    /// What was typed into a field given its `text`, until the render shows it back.
    @State private var typed: String?
    /// Values reported with onChange that a render may still show on the way to `typed`.
    @State private var reported: [String] = []
    @State private var monitor: Any?
    /// The latest piece and environment, for the key monitor, which outlives a render.
    @State private var latest = Latest()

    final class Latest {
        weak var window: NSWindow?
        var piece: Piece?
        var environment: LayoutEnvironment?
        /// The text as last rendered or typed. Return and focus changes write it back unchanged.
        var text: String?
        /// Typed into since the field took focus or its text was last set from outside. A focus request
        /// that arrives late, like one from a panel that finishes opening, mustn't select what's typed.
        var typedSinceFocus = false
    }

    private var key: String { piece.bind ?? "text" }

    private var text: Binding<String> {
        Binding(get: {
            if let given = piece.text { return typed ?? given }
            return environment.local[component]?[key]?.string ?? ""
        }, set: { change($0) })
    }

    var body: some View {
        let _ = latest.piece = piece
        let _ = latest.environment = environment
        let _ = latest.text = text.wrappedValue
        Group {
            if piece.secure {
                SecureField(piece.placeholder ?? "", text: text)
            } else {
                TextField(piece.placeholder ?? "", text: text)
            }
        }
            .textFieldStyle(.plain)
            .font(.system(size: CGFloat(piece.size ?? 13), weight: PieceView.weight(piece.weight) ?? .regular))
            .foregroundStyle(PieceColor.parse(piece.color, accent: environment.accent) ?? .primary)
            .focused($isFocused)
            .background(WindowAccessor { latest.window = $0 })
            .disabled(!piece.enabled || environment.isPreview)
            .onSubmit {
                if let action = piece.onSubmit { environment.perform(action, component, host, .userKey, .string(latest.text ?? text.wrappedValue)) }
            }
            .onAppear {
                guard piece.autofocus, !environment.isPreview else { return }
                takeFocus()
            }
            .onChange(of: piece.focusKey) { _, key in
                guard key != nil, !environment.isPreview else { return }
                takeFocus()
            }
            .onChange(of: piece.text) { _, given in
                guard let given else { typed = nil; reported = []; return }
                // Set from outside, like ⌘L showing the address again: selecting it is fine again.
                if given != typed && !reported.contains(given) { latest.typedSinceFocus = false }
                // A render that caught up with what was typed, or something else changing the text.
                if given == typed || !reported.contains(given) {
                    typed = nil
                    reported = []
                }
            }
            .onChange(of: isFocused) { _, focused in
                latest.typedSinceFocus = false
                if focused {
                    installMonitor()
                    wasFocused = true
                    // After takeFocus's select-all has had its turn, so replayed keys aren't selected.
                    let window = latest.window
                    DispatchQueue.main.async { DispatchQueue.main.async { FocusKeyBuffer.release(in: window) } }
                    if let action = piece.onFocus { environment.perform(action, component, host, .inputChange, .string(text.wrappedValue)) }
                } else {
                    removeMonitor()
                    wasFocused = false
                    blur()
                }
            }
            .onDisappear {
                removeMonitor()
                guard wasFocused else { return }
                // Removed while focused, for example by Return or Escape: hand the keyboard back to the page.
                wasFocused = false
                blur()
                Self.focusPage(in: latest.window)
            }
    }

    private func takeFocus() {
        let latest = latest
        DispatchQueue.main.async {
            // Already typing here: a repeated request (the field appearing and its focus key changing,
            // or a render that lands after the panel animates open) keeps the caret where it is.
            if isFocused && latest.typedSinceFocus { return }
            isFocused = true
            let selects = piece.selectAll
            DispatchQueue.main.async {
                // Keys typed while focus was arriving stay unselected, so the next key doesn't replace them.
                if selects && !latest.typedSinceFocus {
                    (latest.window?.firstResponder as? NSTextView)?.selectAll(nil)
                }
                FocusKeyBuffer.release(in: latest.window)
            }
        }
    }

    /// Runs onBlur. When the field lost focus to a click in its own dropdown, waits for the click
    /// to finish so the dropdown's action runs before onBlur can hide it.
    private func blur() {
        guard let action = latest.piece?.onBlur, let environment = latest.environment else { return }
        let component = component, host = host, latest = latest
        let run: @MainActor () -> Void = {
            environment.perform(action, component, host, .inputChange, .string(latest.text ?? ""))
        }
        guard PieceDropdownPointer.isInside, NSEvent.pressedMouseButtons & 1 != 0 else {
            run()
            return
        }
        whenMouseUp { Task { @MainActor in run() } }
    }

    /// Gives keyboard focus to the visible page, unless something else already took it.
    private static func focusPage(in window: NSWindow?) {
        DispatchQueue.main.async {
            guard let window, window.isKeyWindow else { return }
            // Another text field, or the page itself, already has the keyboard.
            if window.firstResponder is NSTextView { return }
            if let view = window.firstResponder as? NSView,
               sequence(first: view, next: \.superview).contains(where: { $0 is WKWebView }) {
                return
            }
            @MainActor func firstWebView(in view: NSView) -> WKWebView? {
                if let web = view as? BrowserWebView, web.isFocusedPane, !web.isHidden, web.window != nil, web.bounds.width > 1 { return web }
                for subview in view.subviews {
                    if let found = firstWebView(in: subview) { return found }
                }
                return nil
            }
            if let contentView = window.contentView, let web = firstWebView(in: contentView) {
                window.makeFirstResponder(web)
            }
        }
    }

    private func change(_ value: String) {
        // Only real edits: an unchanged write-back would run onChange, which often resets selection.
        guard value != latest.text else { return }
        latest.text = value
        latest.typedSinceFocus = true
        if piece.text != nil {
            typed = value
            reported = Array((reported + [value]).suffix(40))
        } else {
            environment.setLocal(component, key, .string(value))
        }
        if let action = piece.onChange { environment.perform(action, component, host, .inputChange, .string(value)) }
    }

    /// Arrow keys, Tab and Escape, which the field would otherwise keep for itself.
    private func installMonitor() {
        guard monitor == nil else { return }
        let latest = latest
        let component = component, host = host
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard latest.window?.isKeyWindow == true, let piece = latest.piece, let environment = latest.environment,
                  event.modifierFlags.intersection([.command, .option, .control]).isEmpty else { return event }
            let shift = event.modifierFlags.contains(.shift)
            let name: String? = switch event.keyCode {
            case 126: "up"
            case 125: "down"
            case 53: "escape"
            case 48: shift ? "shift+tab" : "tab"
            case 36, 76: shift ? "shift+enter" : nil
            default: nil
            }
            guard let name, let action = piece.onKey[name] else { return event }
            environment.perform(action, component, host, .userKey, .string(latest.text ?? ""))
            return nil
        }
    }

    private func removeMonitor() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }
}

/// A button from a component file. Clicking runs its action and shows its popover.
struct PieceButton: View {
    let piece: Piece
    let path: String
    let node: LayoutNode
    let host: String
    let environment: LayoutEnvironment

    @State private var isHovered = false
    @State private var isPopoverShown = false

    private var id: String { "\(node.key)/\(path)" }

    var body: some View {
        let active = piece.active || isPopoverShown || piece.action.map(environment.isActive) == true
        let color = PieceColor.parse(piece.color, accent: environment.accent)
        Button {
            if let action = piece.action { environment.perform(action, node.name, host, currentControlOrigin(), nil) }
            if !piece.popover.isEmpty { isPopoverShown.toggle() }
        } label: {
            HStack(spacing: 6) {
                if let icon = piece.icon {
                    Image(systemName: icon).font(.system(size: CGFloat(piece.size ?? 12), weight: .semibold))
                }
                if let label = piece.label {
                    // A button keeps its whole label; the row around it gives way instead.
                    Text(label).font(.system(size: 13, weight: PieceView.weight(piece.weight) ?? .regular)).lineLimit(1)
                        .fixedSize()
                }
                ForEach(Array(piece.children.enumerated()), id: \.offset) { index, child in
                    PieceView(piece: child, path: "\(path).\(index)", node: node, host: host, axis: .horizontal,
                              environment: environment)
                }
            }
            .padding(.horizontal, piece.label == nil && piece.children.isEmpty ? 0 : 8)
            .frame(minWidth: 28, minHeight: 28)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(color ?? .primary)
        .background {
            if piece.background == nil {
                RoundedRectangle(cornerRadius: CGFloat(piece.cornerRadius ?? 7), style: .continuous)
                    .fill(active || isHovered ? Color.primary.opacity(active ? 0.1 : 0.06) : Color.clear)
            }
        }
        .overlay(alignment: .topTrailing) {
            if let badge = piece.badge, badge > 0 {
                Text(badge.formatted())
                    .font(.system(size: 9, weight: .bold)).monospacedDigit()
                    .frame(minWidth: 14, minHeight: 14)
                    .background { Capsule().fill(environment.accent.opacity(0.28)) }
                    .offset(x: 5, y: -5)
            }
        }
        .disabled(!piece.enabled)
        .opacity(piece.enabled ? 1 : 0.4)
        .onHover { isHovered = $0 }
        .cursor(.pointingHand)
        .help(piece.help ?? piece.label ?? "")
        .accessibilityLabel(piece.help ?? piece.label ?? piece.icon ?? "Button")
        .popover(isPresented: $isPopoverShown) {
            if let content = piece.popover.first {
                PieceView(piece: content, path: "\(path).popover", node: node, host: host, axis: .vertical,
                          environment: environment)
                    .padding(8)
            }
        }
        .onChange(of: isPopoverShown) { _, shown in environment.hold(id, shown ? host : nil) }
        .onDisappear { if isPopoverShown { environment.hold(id, nil) } }
    }
}

/// Distinguishes pointer clicks from keyboard activation of focused SwiftUI buttons, toggles, and menus.
@MainActor
private func currentControlOrigin() -> ActionOrigin {
    switch NSApp.currentEvent?.type {
    case .keyDown, .keyUp:
        return .userKey
    default:
        return .userAction
    }
}
