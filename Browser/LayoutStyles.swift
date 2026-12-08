import Foundation

/// A starting window layout: a template that places every feature, and which of its nodes belong to
/// each feature. Setup removes the nodes of features that weren't chosen and closes the gaps they leave.
/// Read from `PanelDefaults/Styles/styles.json`.
struct LayoutStyle: Codable, Identifiable, Equatable, Sendable {
    struct Highlight: Codable, Equatable, Sendable {
        var icon: String
        var text: String
    }

    /// Changes made when a set of features is or isn't chosen.
    struct Rule: Codable, Equatable, Sendable {
        /// Applies only when every one of these is chosen.
        var with: [String]?
        /// Applies only when none of these is chosen.
        var without: [String]?
        /// Node ids to take out.
        var remove: [String]?
        /// Edges to set, by node id. Edges left out keep their value.
        var layout: [String: Placement]?

        func applies(to features: Set<String>) -> Bool {
            (with ?? []).allSatisfy(features.contains) && !(without ?? []).contains(where: features.contains)
        }
    }

    var id: String
    var title: String
    var summary: String
    var icon: String
    /// The template's file name in `Styles/`.
    var layout: String
    var highlights: [Highlight]
    /// Feature id → ids of the template nodes that belong to it.
    var features: [String: [String]]
    var rules: [Rule]?
    /// Setup recommends this style when every one of these features is chosen.
    var recommendedWhen: [String]?

    /// The first style whose `recommendedWhen` the features satisfy, else the first style.
    static func recommended(in styles: [LayoutStyle], for features: Set<String>) -> LayoutStyle? {
        styles.first { style in
            guard let wanted = style.recommendedWhen, !wanted.isEmpty else { return false }
            return wanted.allSatisfy(features.contains)
        } ?? styles.first
    }
}

struct LayoutStyleManifest: Codable, Sendable {
    var schema: Int
    var styles: [LayoutStyle]
}

enum LayoutComposer {
    /// The template with only the chosen features' nodes. Panels that lose children have the rest
    /// moved up or across to close the gap, and dividers left next to each other are merged.
    static func compose(_ template: LayoutDocument, style: LayoutStyle, features: Set<String>) -> LayoutDocument {
        var document = template
        let rules = (style.rules ?? []).filter { $0.applies(to: features) }
        var removeIDs = style.features.filter { !features.contains($0.key) }.flatMap(\.value)
        removeIDs += rules.flatMap { $0.remove ?? [] }

        // Remember where each node was, by the panel that held it, so its gap can be closed.
        var gaps: [String: [Placement]] = [:]
        for id in removeIDs {
            guard let node = document.node(id) else { continue }
            if let parent = document.parent(of: id), parent.isPanel { gaps[parent.id, default: []].append(node.layout) }
            document.remove(id)
        }
        // A panel's buttons and hover areas go with it.
        var orphaned = document.allNodes.filter { $0.triggerOwnerID.map { document.node($0) == nil } ?? false }
        while !orphaned.isEmpty {
            for node in orphaned {
                if let parent = document.parent(of: node.id), parent.isPanel { gaps[parent.id, default: []].append(node.layout) }
                document.remove(node.id)
            }
            orphaned = document.allNodes.filter { $0.triggerOwnerID.map { document.node($0) == nil } ?? false }
        }

        for (panelID, removed) in gaps where document.node(panelID) != nil {
            document.update(panelID) { panel in
                let moved = closeGaps(in: &panel.children, removed: removed) + mergeDividers(in: &panel.children)
                // A panel with a set height (not stretched between two edges) shrinks by how far its stack moved up.
                if moved > 0, let height = panel.layout.height, panel.layout.top == nil || panel.layout.bottom == nil {
                    panel.layout.height = max(height - moved, 0)
                }
            }
        }

        for rule in rules {
            for (id, edges) in rule.layout ?? [:] {
                document.update(id) { $0.layout.merge(edges) }
            }
        }
        return document
    }

    /// Moves what sat past each removed node back by the space it took. Returns how far the stack below
    /// the removed nodes moved up.
    @discardableResult
    static func closeGaps(in children: inout [LayoutNode], removed: [Placement]) -> Double {
        // Across first, while rows still line up by their original tops.
        for gap in removed.filter({ $0.right != nil && $0.left == nil }).sorted(by: { $0.right! > $1.right! }) {
            shift(&children, edge: \.right, from: gap.right!, matching: { sameRow($0, gap) })
        }
        for gap in removed.filter({ $0.left != nil && $0.right == nil }).sorted(by: { $0.left! > $1.left! }) {
            shift(&children, edge: \.left, from: gap.left!, matching: { sameRow($0, gap) })
        }
        // Down: only when nothing left shares the removed node's band, so a bar keeps its row intact.
        var moved = 0.0
        for gap in removed.filter({ $0.top != nil }).sorted(by: { $0.top! > $1.top! }) {
            // Hover areas often span the whole panel, so they don't count.
            guard !children.contains(where: { $0.role == .view && overlapsVertically($0.layout, gap) }) else { continue }
            moved += shift(&children, edge: \.top, from: gap.top!, matching: { _ in true })
        }
        return moved
    }

    /// Whether two top-pinned placements cover any of the same height. One with no height and a bottom
    /// edge stretches to the bottom.
    private static func overlapsVertically(_ a: Placement, _ b: Placement) -> Bool {
        func span(_ p: Placement) -> ClosedRange<Double>? {
            guard let top = p.top else { return nil }
            if let height = p.height { return top...(top + max(height, 0)) }
            return p.bottom != nil ? top...Double.greatestFiniteMagnitude : top...top
        }
        guard let first = span(a), let second = span(b) else { return false }
        return first.overlaps(second)
    }

    /// Pulls the nodes pinned beyond `start` along `edge` back to it, unless something still sits at `start`.
    @discardableResult
    private static func shift(_ children: inout [LayoutNode], edge: WritableKeyPath<Placement, Double?>, from start: Double,
                              matching: (Placement) -> Bool) -> Double {
        let candidates = children.indices.filter { matching(children[$0].layout) }
        guard !candidates.contains(where: { children[$0].layout[keyPath: edge] == start }),
              let next = candidates.compactMap({ children[$0].layout[keyPath: edge] }).filter({ $0 > start }).min() else { return 0 }
        let delta = next - start
        for index in candidates {
            if let value = children[index].layout[keyPath: edge], value > start {
                children[index].layout[keyPath: edge] = value - delta
            }
        }
        return delta
    }

    private static func sameRow(_ a: Placement, _ b: Placement) -> Bool {
        if let at = a.top, let bt = b.top { return at == bt }
        if a.top == nil, b.top == nil, let ab = a.bottom, let bb = b.bottom { return ab == bb }
        return false
    }

    /// Removes a row of dividers that ends up first, last, or straight after another divider row.
    /// Returns how far that moved the rows below it up.
    @discardableResult
    static func mergeDividers(in children: inout [LayoutNode]) -> Double {
        var moved = 0.0
        while true {
            let tops = Set(children.compactMap(\.layout.top)).sorted()
            let rows = tops.map { top in children.filter { $0.layout.top == top } }
            let isDivider = rows.map { row in row.allSatisfy { $0.type == "Divider" } }
            guard let index = isDivider.indices.first(where: { i in
                isDivider[i] && (i == 0 || i == rows.count - 1 || isDivider[i - 1])
            }) else { return moved }
            let removed = rows[index].map(\.layout)
            let ids = Set(rows[index].map(\.id))
            children.removeAll { ids.contains($0.id) }
            moved += closeGaps(in: &children, removed: removed)
        }
    }
}

extension Placement {
    /// Sets each edge `other` has a value for.
    mutating func merge(_ other: Placement) {
        if let value = other.left { left = value }
        if let value = other.top { top = value }
        if let value = other.right { right = value }
        if let value = other.bottom { bottom = value }
        if let value = other.width { width = value }
        if let value = other.height { height = value }
        if let value = other.attach { attach = value }
    }
}
