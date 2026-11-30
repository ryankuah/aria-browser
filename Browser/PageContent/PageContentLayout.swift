import SwiftUI

/// The layout of what Aria shows over web pages: the autofill list under a sign-in field, and the speed
/// control over a video. It's a layout document of its own, kept beside the window layout as
/// `page-content.json` and edited in Settings › Page Content with the layout editor.
///
/// Its root holds exactly two panels. Each is laid out on a made-up page in the editor; on a real page,
/// the autofill panel hangs under the field being typed in, growing to fit its list, and the video panel
/// keeps the distance from the video's nearest corner it has in the editor.
enum PageContentLayout {
    static let fileName = "page-content.json"
    static let autofillPanelID = "autofill"
    static let videoPanelID = "video"
    static let panelIDs = [autofillPanelID, videoPanelID]

    /// The window and its page overlays share a component runtime. Give components placed on
    /// the page their own render names so their saved properties also apply on a live site.
    static func forRendering(_ document: LayoutDocument) -> LayoutDocument {
        func scoped(_ node: LayoutNode) -> LayoutNode {
            var node = node
            if node.role == .view && !LayoutDocument.builtInTypes.contains(node.type) && node.props == nil {
                node.props = document.props(of: node.type)
            }
            node.children = node.children.map(scoped)
            return node
        }
        var result = document
        result.root = document.root.map(scoped)
        return result
    }

    static func panelID(for source: ListSource) -> String? {
        switch source {
        case .autofill: autofillPanelID
        case .video: videoPanelID
        default: nil
        }
    }

    // MARK: The editor's page

    /// The made-up page the editor lays the panels out on, in points.
    static let canvasSize = CGSize(width: 760, height: 440)
    /// Its sign-in field, which the autofill panel hangs under.
    static let field = CGRect(x: 48, y: 128, width: 272, height: 30)
    /// Its video, which the video panel sits over.
    static let video = CGRect(x: 368, y: 56, width: 352, height: 198)

    static var defaultDocument: LayoutDocument {
        var autofill = PanelSettings(title: "Autofill")
        autofill.cornerRadius = 11
        autofill.border = "outline"
        autofill.animation = .none
        var control = PanelSettings(title: "Video control")
        control.cornerRadius = 10
        control.animation = .none
        return LayoutDocument(root: [
            LayoutNode(id: autofillPanelID, type: LayoutDocument.panelType,
                       layout: Placement(left: field.minX, top: field.maxY + 4, width: 300, height: 166),
                       panel: autofill,
                       children: [.list(.autofill, id: "autofill-list", layout: Placement(left: 5, top: 5, right: 5, bottom: 5))]),
            LayoutNode(id: videoPanelID, type: LayoutDocument.panelType,
                       layout: Placement(left: video.minX + 10, top: video.minY + 10, width: 150, height: 38),
                       panel: control,
                       children: [.list(.video, id: "video-list", layout: Placement(left: 4, top: 4, right: 4, bottom: 4))]),
        ])
    }

    // MARK: Placing it on a page

    /// The page content layout with one panel moved to where it goes on a page, and where that is,
    /// in window points. `page` is the web view's frame; `anchor` is the field or video, in window points.
    struct Placed {
        var document: LayoutDocument
        var frames: WindowFrames
        var panel: LayoutNode
    }

    /// The autofill panel under `field`, as wide as the field when that's wider than the layout's panel,
    /// and as tall as its list needs for `rows` when the list is pinned to the panel's top and bottom.
    static func autofill(_ document: LayoutDocument, field: CGRect, page: CGRect, window: CGSize, rows: [AnyJSON],
                         natural: (LayoutNode) -> CGSize) -> Placed? {
        let design = WindowFrames(document, in: CGRect(origin: .zero, size: canvasSize), natural: natural)
        guard let panel = document.node(autofillPanelID), let rect = design.frames[panel.id],
              page.width > 40, page.height > 40 else { return nil }
        var size = rect.size
        size.width = min(max(size.width, field.width), page.width - 16)
        if let list = panel.children.first(where: { $0.isList }), list.layout.top != nil, list.layout.bottom != nil,
           let listRect = design.frames[list.id] {
            let listWidth = list.layout.rect(in: CGRect(origin: .zero, size: size), natural: natural(list)).width
            size.height = max(0, size.height - listRect.height) + contentHeight(of: list, rows: rows, width: listWidth)
        }
        size.height = min(size.height, page.height - 8)
        let above = rect.maxY <= Self.field.minY
        let gap = above ? Self.field.minY - rect.maxY : rect.minY - Self.field.maxY
        var y = above ? field.minY - gap - size.height : field.maxY + gap
        if y < page.minY + 4 || y + size.height > page.maxY - 4 {
            let other = above ? field.maxY + max(4, gap) : field.minY - max(4, gap) - size.height
            if other >= page.minY + 4 && other + size.height <= page.maxY - 4 { y = other }
        }
        y = min(max(y, page.minY + 4), page.maxY - size.height - 4)
        let x = min(max(field.minX + rect.minX - Self.field.minX, page.minX + 8), page.maxX - size.width - 8)
        return place(panel, in: document, at: CGRect(x: x, y: y, width: size.width, height: size.height), window: window,
                     natural: natural)
    }

    /// The video panel over `video`, as far from the video's nearest corner as the layout has it.
    static func video(_ document: LayoutDocument, video: CGRect, page: CGRect, window: CGSize,
                      natural: (LayoutNode) -> CGSize) -> Placed? {
        let design = WindowFrames(document, in: CGRect(origin: .zero, size: canvasSize), natural: natural)
        guard let panel = document.node(videoPanelID), let rect = design.frames[panel.id],
              rect.width + 8 <= video.width, rect.height + 8 <= video.height else { return nil }
        let mock = Self.video
        let left = rect.midX < mock.midX, top = rect.midY < mock.midY
        let dx = left ? rect.minX - mock.minX : mock.maxX - rect.maxX
        let dy = top ? rect.minY - mock.minY : mock.maxY - rect.maxY
        var x = left ? video.minX + dx : video.maxX - dx - rect.width
        var y = top ? video.minY + dy : video.maxY - dy - rect.height
        x = min(max(x, video.minX), video.maxX - rect.width)
        y = min(max(y, video.minY), video.maxY - rect.height)
        let placed = CGRect(x: x, y: y, width: rect.width, height: rect.height)
        // Keep it on the page while the video is partly scrolled away.
        guard page.insetBy(dx: -1, dy: -1).contains(placed) else { return nil }
        return place(panel, in: document, at: placed, window: window, natural: natural)
    }

    private static func place(_ panel: LayoutNode, in document: LayoutDocument, at rect: CGRect, window: CGSize,
                              natural: (LayoutNode) -> CGSize) -> Placed {
        var document = document
        document.update(panel.id) { $0.layout = Placement(left: rect.minX, top: rect.minY, width: rect.width, height: rect.height) }
        let frames = WindowFrames(document, in: CGRect(origin: .zero, size: window), natural: natural)
        return Placed(document: document, frames: frames, panel: document.node(panel.id) ?? panel)
    }

    /// How tall a list is with `rows` in it, sections included.
    private static func contentHeight(of list: LayoutNode, rows: [AnyJSON], width: CGFloat) -> CGFloat {
        let settings = list.listSettings
        let shown = Array(rows.prefix(max(0, settings.limit)))
        let sections = list.children.filter { $0.isSection && $0.sectionSettings.shows(hasItems: !shown.isEmpty) }
        let above = sections.filter { $0.sectionSettings.position == .above }.map(WindowFrames.rowLength)
        let below = sections.filter { $0.sectionSettings.position == .below }.map(WindowFrames.rowLength)
        let items = shown.compactMap { list.item(for: $0).map(WindowFrames.rowLength) }
        return ListGeometry(above: above, items: items, below: below, settings: settings,
                            in: CGSize(width: width, height: 4000)).size.height
    }
}

/// The made-up page the editor lays out the autofill and video panels on: a sign-in form and a video.
struct PageContentCanvas: View {
    var body: some View {
        let field = PageContentLayout.field
        let video = PageContentLayout.video
        ZStack(alignment: .topLeading) {
            Color(nsColor: .textBackgroundColor)
            // The site's header.
            Rectangle().fill(Color.primary.opacity(0.05))
                .frame(width: PageContentLayout.canvasSize.width, height: 36)
            HStack(spacing: 8) {
                Circle().fill(Color.accentColor.opacity(0.7)).frame(width: 14, height: 14)
                RoundedRectangle(cornerRadius: 3).fill(Color.primary.opacity(0.25)).frame(width: 70, height: 8)
            }
            .offset(x: 18, y: 11)
            Text("Sign in")
                .font(.system(size: 20, weight: .bold))
                .offset(x: field.minX, y: field.minY - 66)
            Text("Email")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
                .offset(x: field.minX, y: field.minY - 18)
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .strokeBorder(Color.accentColor, lineWidth: 1.5)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color(nsColor: .textBackgroundColor)))
                .overlay(alignment: .leading) {
                    Rectangle().fill(Color.primary).frame(width: 1, height: 15).padding(.leading, 9)
                }
                .frame(width: field.width, height: field.height)
                .offset(x: field.minX, y: field.minY)
            Text("Password")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
                .offset(x: field.minX, y: field.maxY + 16)
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.18), lineWidth: 1)
                .frame(width: field.width, height: field.height)
                .offset(x: field.minX, y: field.maxY + 34)
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(Color.accentColor.opacity(0.85))
                .frame(width: field.width, height: field.height)
                .overlay { Text("Sign In").font(.system(size: 12, weight: .semibold)).foregroundStyle(.white) }
                .offset(x: field.minX, y: field.maxY + 78)
            ZStack {
                LinearGradient(colors: [Color(red: 0.14, green: 0.2, blue: 0.3), Color(red: 0.36, green: 0.28, blue: 0.46),
                                        Color(red: 0.72, green: 0.45, blue: 0.35)],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
                Image(systemName: "play.fill")
                    .font(.system(size: 22))
                    .foregroundStyle(.white.opacity(0.9))
                    .frame(width: 52, height: 52)
                    .background(.white.opacity(0.2), in: Circle())
                VStack {
                    Spacer()
                    Capsule().fill(.white.opacity(0.3)).frame(height: 3)
                        .overlay(alignment: .leading) { Capsule().fill(.white.opacity(0.9)).frame(width: video.width * 0.35, height: 3) }
                        .padding(14)
                }
            }
            .frame(width: video.width, height: video.height)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .offset(x: video.minX, y: video.minY)
            ForEach(0..<3) { line in
                RoundedRectangle(cornerRadius: 3).fill(Color.primary.opacity(0.12))
                    .frame(width: line == 2 ? video.width * 0.6 : video.width, height: 8)
                    .offset(x: video.minX, y: video.maxY + 22 + CGFloat(line) * 18)
            }
        }
        .frame(width: PageContentLayout.canvasSize.width, height: PageContentLayout.canvasSize.height, alignment: .topLeading)
    }
}
