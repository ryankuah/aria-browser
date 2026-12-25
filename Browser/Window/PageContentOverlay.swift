import SwiftUI

/// The autofill list and the video control, drawn over the page with the page content layout
/// (edited inside the WebView in the layout editor). Pages only say where the field or video is; Aria draws the rest.
struct PageContentOverlayLayer: View {
    let document: LayoutDocument
    let autofill: AutofillOverlay?
    let video: VideoOverlay?
    let targets: [String: PageTargetOverlay]
    /// The tab showing in the window. Overlays from other tabs stay hidden.
    let pageID: BrowserPage.ID?
    /// The web view's frame in the window.
    let webRect: CGRect
    /// How much the page is zoomed: CSS pixels to points.
    let zoom: CGFloat
    let size: CGSize
    let environment: LayoutEnvironment
    let natural: (LayoutNode) -> CGSize
    let onHover: (_ anchor: PanelSettings.PageAnchor, _ isHovered: Bool) -> Void

    var body: some View {
        let videoPlaced = videoPlacement
        let autofillPlaced = autofillPlacement
        let targetPlaced = targetPlacements(skipField: autofillPlaced != nil, skipVideo: videoPlaced != nil)
        ZStack(alignment: .topLeading) {
            Color.clear.allowsHitTesting(false)
            ForEach(pageOverlayPlacements, id: \.panel.id) { placed in
                panel(placed)
            }
            ForEach(targetPlaced, id: \.panel.id) { placed in
                panel(placed)
                    .transition(.opacity)
            }
            if let placed = autofillPlaced {
                panel(placed)
            }
            if let placed = videoPlaced {
                panel(placed)
                    .transition(.opacity)
            }
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .coordinateSpace(name: LayoutSpace.name)
        .overlayPreferenceValue(PieceDropdownKey.self) { dropdowns in
            PieceDropdownLayer(dropdowns: dropdowns, environment: environment)
        }
        .animation(.easeOut(duration: 0.14), value: videoPlaced != nil)
        .animation(.easeOut(duration: 0.14), value: targetPlaced.map(\.panel.id))
    }

    private func targetPlacements(skipField: Bool, skipVideo: Bool) -> [PageContentLayout.Placed] {
        guard let pageID else { return [] }
        return targets.keys.sorted().compactMap { anchorID in
            if skipField && anchorID == PanelSettings.PageAnchor.field.rawValue { return nil }
            if skipVideo && anchorID == PanelSettings.PageAnchor.video.rawValue { return nil }
            guard let target = targets[anchorID], target.pageID == pageID else { return nil }
            let rect = window(target.rect)
            guard rect.intersects(webRect) else { return nil }
            return PageContentLayout.target(document, anchor: PanelSettings.PageAnchor(rawValue: anchorID),
                                            target: rect, placement: target.placement, page: webRect,
                                            window: size, natural: natural)
        }
    }

    private var pageOverlayPlacements: [PageContentLayout.Placed] {
        guard pageID != nil else { return [] }
        return PageContentLayout.pageOverlays(document, page: webRect, window: size, natural: natural)
    }

    private var autofillPlacement: PageContentLayout.Placed? {
        guard let autofill, autofill.pageID == pageID else { return nil }
        let field = window(autofill.rect)
        guard field.intersects(webRect) else { return nil }
        return PageContentLayout.autofill(document, field: field, page: webRect, window: size,
                                          rows: environment.listItems[.autofill] ?? [], natural: natural)
    }

    private var videoPlacement: PageContentLayout.Placed? {
        guard let video, video.pageID == pageID else { return nil }
        return PageContentLayout.video(document, video: window(video.rect), page: webRect, window: size, natural: natural)
    }

    /// A rectangle in the page's CSS pixels, in window points.
    private func window(_ rect: CGRect) -> CGRect {
        CGRect(x: webRect.minX + rect.minX * zoom, y: webRect.minY + rect.minY * zoom,
               width: rect.width * zoom, height: rect.height * zoom)
    }

    private func panel(_ placed: PageContentLayout.Placed) -> some View {
        let rect = placed.frames.frames[placed.panel.id] ?? .zero
        let anchor = PageContentLayout.anchor(of: placed.panel)
        var environment = self.environment
        environment.panelsDragWindow = false
        return PlacedNodeView(node: placed.panel, rect: CGRect(origin: .zero, size: rect.size), frames: placed.frames,
                              hidden: [], host: placed.panel.name, environment: environment, occludes: true)
            .frame(width: rect.width, height: rect.height)
            .contentShape(Rectangle())
            .onHover { onHover(anchor, $0) }
            .offset(x: rect.minX, y: rect.minY)
    }
}
