import SwiftUI

/// The layout of what Aria shows over web pages: anchored overlay panels living directly inside
/// `WebView.children` in `ui-config.json` (by default the autofill list under sign-in fields and the
/// video speed control over videos, plus any custom page-anchored panels).
///
/// Their saved placements use a common reference coordinate space (`canvasSize`). On a live page,
/// `.field`-anchored panels hang from the focused field, `.video`-anchored panels keep their distance
/// from the video's nearest corner, and `.page`-anchored panels sit directly inside the WebView frame.
enum PageContentLayout {
    /// Legacy standalone filename imported once when migrating v14/v15 profiles to v16.
    static let legacyFileName = "page-content.json"
    static let autofillPanelID = "autofill"
    static let videoPanelID = "video"

    static func anchor(of panel: LayoutNode) -> PanelSettings.PageAnchor {
        if let anchor = panel.settings.anchor { return anchor }
        if panel.id == videoPanelID || panel.children.contains(where: { $0.isList && $0.listSettings.source == .video }) {
            return .video
        }
        if panel.id == autofillPanelID || panel.children.contains(where: { $0.isList && $0.listSettings.source == .autofill }) {
            return .field
        }
        return .page
    }

    /// Normalizes legacy or default page overlay panels to pinned top-left coordinates in `canvasSize`
    /// and ensures each panel carries an explicit `anchor`.
    static func normalizedPanels(from panels: [LayoutNode], natural: (LayoutNode) -> CGSize = { _ in CGSize(width: 260, height: 160) }) -> [LayoutNode] {
        let reference = CGRect(origin: .zero, size: canvasSize)
        return panels.map { panel in
            var panel = panel
            let rect = panel.layout.rect(in: reference, natural: natural(panel))
            panel.layout = Placement(left: rect.minX, top: rect.minY, width: rect.width, height: rect.height)
            var settings = panel.settings
            if settings.anchor == nil {
                settings.anchor = anchor(of: panel)
                panel.panel = settings
            }
            return panel
        }
    }

    // MARK: Reference geometry for saved layouts

    /// The reference page size used by saved page-overlay placements, in points.
    static let canvasSize = CGSize(width: 760, height: 440)
    /// Its sign-in field, which field-anchored panels hang from.
    static let field = CGRect(x: 48, y: 128, width: 272, height: 30)
    /// Its video, which video-anchored panels sit over.
    static let video = CGRect(x: 368, y: 56, width: 352, height: 198)

    static var defaultPanels: [LayoutNode] {
        var autofill = PanelSettings(title: "Autofill")
        autofill.cornerRadius = 11
        autofill.border = "outline"
        autofill.animation = .none
        autofill.anchor = .field
        var control = PanelSettings(title: "Video control")
        control.cornerRadius = 10
        control.animation = .none
        control.anchor = .video
        return [
            LayoutNode(id: autofillPanelID, type: LayoutDocument.panelType,
                       layout: Placement(left: field.minX, top: field.maxY + 4, width: 300, height: 166),
                       panel: autofill,
                       children: [.list(.autofill, id: "autofill-list", layout: Placement(left: 5, top: 5, right: 5, bottom: 5))]),
            LayoutNode(id: videoPanelID, type: LayoutDocument.panelType,
                       layout: Placement(left: video.minX + 10, top: video.minY + 10, width: 150, height: 38),
                       panel: control,
                       children: [.list(.video, id: "video-list", layout: Placement(left: 4, top: 4, right: 4, bottom: 4))]),
        ]
    }

    static var defaultDocument: LayoutDocument {
        LayoutDocument(root: defaultPanels)
    }

    // MARK: Placing it on a page

    /// The page content layout with one panel moved to where it goes on a page, and where that is,
    /// in window points. `page` is the web view's frame; `anchor` is the field or video, in window points.
    struct Placed {
        var document: LayoutDocument
        var frames: WindowFrames
        var panel: LayoutNode
    }

    /// The field-anchored (autofill) panel under `field`, as wide as the field when that's wider than the layout's panel,
    /// and as tall as its list needs for `rows` when the list is pinned to the panel's top and bottom.
    static func autofill(_ document: LayoutDocument, field: CGRect, page: CGRect, window: CGSize, rows: [AnyJSON],
                         natural: (LayoutNode) -> CGSize) -> Placed? {
        let design = WindowFrames(document, in: CGRect(origin: .zero, size: canvasSize), natural: natural)
        guard let panel = document.root.first(where: { $0.isPanel && anchor(of: $0) == .field }),
              let rect = design.frames[panel.id],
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

    /// The video-anchored panel over `video`, as far from the video's nearest corner as the layout has it.
    static func video(_ document: LayoutDocument, video: CGRect, page: CGRect, window: CGSize,
                      natural: (LayoutNode) -> CGSize) -> Placed? {
        let design = WindowFrames(document, in: CGRect(origin: .zero, size: canvasSize), natural: natural)
        guard let panel = document.root.first(where: { $0.isPanel && anchor(of: $0) == .video }),
              let rect = design.frames[panel.id],
              rect.width + 8 <= video.width, rect.height + 8 <= video.height else { return nil }
        let placed = videoFrame(rect, from: Self.video, in: video)
        // Keep it on the page while the video is partly scrolled away.
        guard page.insetBy(dx: -1, dy: -1).contains(placed) else { return nil }
        return place(panel, in: document, at: placed, window: window, natural: natural)
    }

    /// Custom panels anchored directly to the web page (`.page`), positioned inside `page`.
    static func pageOverlays(_ document: LayoutDocument, page: CGRect, window: CGSize,
                             natural: (LayoutNode) -> CGSize) -> [Placed] {
        guard page.width > 40, page.height > 40 else { return [] }
        return document.root.compactMap { panel in
            guard panel.isPanel && anchor(of: panel) == .page else { return nil }
            var rect = panel.layout.rect(in: page, natural: natural(panel))
            rect.origin.x = min(max(rect.origin.x, page.minX), max(page.minX, page.maxX - rect.width))
            rect.origin.y = min(max(rect.origin.y, page.minY), max(page.minY, page.maxY - rect.height))
            return place(panel, in: document, at: rect, window: window, natural: natural)
        }
    }

    /// Map a control between a sample and a live video, preserving its inset from the nearest corner.
    static func videoFrame(_ rect: CGRect, from source: CGRect, in target: CGRect) -> CGRect {
        let x = rect.midX < source.midX ? target.minX + rect.minX - source.minX
            : target.maxX - (source.maxX - rect.maxX) - rect.width
        let y = rect.midY < source.midY ? target.minY + rect.minY - source.minY
            : target.maxY - (source.maxY - rect.maxY) - rect.height
        return CGRect(x: max(target.minX, min(x, target.maxX - rect.width)),
                      y: max(target.minY, min(y, target.maxY - rect.height)),
                      width: rect.width, height: rect.height)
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
