import Foundation
import WebKit

/// A workspace describes how to present existing pages. No script receives a WKWebView.
/// Coordinates are fractions of the content rectangle, independently of the window chrome.
struct WorkspacePlan: Decodable, Equatable, Sendable {
    struct Pane: Decodable, Equatable, Identifiable, Sendable {
        let id: UUID
        let x, y, width, height: Double
        var movable: Bool?

        func frame(in area: CGRect) -> CGRect {
            CGRect(x: area.minX + x * area.width, y: area.minY + y * area.height,
                   width: width * area.width, height: height * area.height)
        }
    }

    let panes: [Pane]
    let links: [String: LinkDestination]?
    var adjacent: UUID?

    static func single(_ id: UUID) -> Self {
        Self(panes: [Pane(id: id, x: 0, y: 0, width: 1, height: 1)], links: nil)
    }

    // Reject stale plans as a unit. A focused page must always have a visible pane.
    func validated(focused: UUID, available: Set<UUID>) -> Self? {
        let ids = Set(panes.map(\.id))
        guard adjacent.map({ ids.contains($0) }) ?? true, ids.count == panes.count, ids.contains(focused), ids.isSubset(of: available),
              panes.allSatisfy({ p in
                  p.x >= 0 && p.y >= 0 && p.width > 0 && p.height > 0
                      && p.x + p.width <= 1.000001 && p.y + p.height <= 1.000001
              }) else { return nil }
        return self
    }
}

enum LinkDestination: String, Decodable, Sendable {
    case source, background, foreground, adjacent
}

/// Page state has no dependencies on a tab list, shell, bookmarks, or add-on lifecycle.
/// Internal destinations can be selected but cannot be mounted as external web content.
@MainActor
struct PageRegistry {
    var open: [BrowserPage] = []
    var focusHistory: [UUID] = []
    var focused: UUID? {
        didSet {
            guard let focused, focused != oldValue else { return }
            focusHistory.removeAll { $0 == focused }
            focusHistory.append(focused)
        }
    }
    var visible: [UUID] = []
    var focusedHost: String?
    var workspace: String?
    var links: [String: LinkDestination] = [:]
    var adjacent: UUID?
    var metadata: [String: [String: AnyJSON]] = [:]
    var parents: [UUID: UUID] = [:]
    /// Per-window presentation is separate from navigation/session providers, so swapping
    /// a provider never requires that provider to serialize another add-on's state.
    var snapshot: AnyJSON {
        let edges = Dictionary(uniqueKeysWithValues: parents.map { ($0.key.uuidString, AnyJSON($0.value.uuidString)) })
        return ["workspace": AnyJSON(workspace), "parents": .object(edges),
                "metadata": .object(metadata.mapValues(AnyJSON.object))]
    }

    mutating func restore(_ snapshot: AnyJSON) {
        let ids = Set(open.map(\.id))
        let keys = Set(ids.map(\.uuidString))
        workspace = snapshot["workspace"]?.string
        parents = [:]
        for (childKey, value) in snapshot["parents"]?.object ?? [:] {
            guard let child = UUID(uuidString: childKey), ids.contains(child),
                  let raw = value.string, let parent = UUID(uuidString: raw),
                  parent != child, ids.contains(parent) else { continue }
            parents[child] = parent
        }
        metadata = (snapshot["metadata"]?.object ?? [:]).compactMapValues { group in
            guard let values = group.object?.filter({ keys.contains($0.key) }), !values.isEmpty else { return nil }
            return values
        }
    }

    mutating func annotate(_ value: AnyJSON, page: String, owner: String) {
        guard webPages.contains(where: { $0.id.uuidString == page }),
              let bytes = try? JSONEncoder().encode(value), bytes.count <= 16_384 else { return }
        var group = metadata[owner] ?? [:]
        if value == .null { group.removeValue(forKey: page) }
        else { group[page] = value }
        guard let total = try? JSONEncoder().encode(group), total.count <= 262_144 else { return }
        metadata[owner] = group.isEmpty ? nil : group
    }

    var webPages: [BrowserPage] { open.filter { !BrowserNavigation.isInternalPageURL($0.url) } }

    mutating func forget(_ id: UUID) -> UUID? {
        focusHistory.removeAll { $0 == id }
        visible.removeAll { $0 == id }
        for namespace in Array(metadata.keys) {
            metadata[namespace]?[id.uuidString] = nil
            if metadata[namespace]?.isEmpty == true { metadata[namespace] = nil }
        }
        let parent = parents.removeValue(forKey: id)
        for child in parents.filter({ $0.value == id }).keys { parents[child] = parent }
        return parent
    }

    func presentation(_ plan: WorkspacePlan?, single: Bool) -> WorkspacePlan? {
        guard let focused, open.contains(where: { $0.id == focused }) else { return nil }
        if !single, workspace != nil, let valid = plan?.validated(focused: focused, available: Set(webPages.map(\.id))) {
            return valid
        }
        return .single(focused)
    }
}

extension BrowserState {
    var openWebPages: [BrowserPage] { pages.webPages }

    var pageState: AnyJSON {
        let focused = focusedPageID
        let graph = LayoutStore.shared.behavior
        let items: [AnyJSON] = pages.open.map { page in
            let parent = parentPage(of: page.id)
            return ["id": AnyJSON(page.id.uuidString), "title": AnyJSON(page.displayTitle),
                    "internal": AnyJSON(BrowserNavigation.isInternalPageURL(page.url)), "subtitle": AnyJSON(page.displaySubtitle),
                    "url": AnyJSON(page.addressText), "host": AnyJSON(page.url?.host),
                    "isLoading": AnyJSON(page.isLoading), "isAudible": AnyJSON(page.isPlayingAudio),
                    "isMuted": AnyJSON(page.isMuted), "focused": AnyJSON(focused == page.id),
                    "parentId": AnyJSON(parent?.uuidString), "visible": AnyJSON(pages.visible.contains(page.id)),
                    "favicon": AnyJSON("tab:\(page.id.uuidString)")]
        }
        let channels = graph.channels.mapValues { owner in AnyJSON.object(pages.metadata[owner] ?? [:]) }
        return ["all": .array(items), "focused": AnyJSON(focused?.uuidString),
                "visible": .array(pages.visible.map { AnyJSON($0.uuidString) }),
                "channels": .object(channels), "workspace": AnyJSON(pages.workspace),
                "annotations": .object(pages.metadata.mapValues(AnyJSON.object))]
    }
}

struct ContributionPolicy: Decodable, Equatable, Sendable {
    var ranked: Bool?
    var sharedKeys: Bool?
    var bestKeys: [String]?
}

/// Each provider runs in its own job, with its own state slice and actions. The source of a
/// row is assigned here, never by a provider's JavaScript.
enum Contributions {
    static func sources(for host: ComponentDefinition, in components: [ComponentDefinition]) -> [ComponentDefinition] {
        guard let channel = host.accepts else { return [host] }
        return [host] + components.filter {
            $0.contributes == channel && $0.provider != nil && $0.type != host.type
        }.sorted { $0.type < $1.type }
    }

    static func kind(_ kind: String, from source: ComponentDefinition, host: ComponentDefinition) -> String {
        source.type == host.type ? kind : "\(source.type)__\(kind)"
    }

    /// Build the inspector's union of editable row kinds without sharing executable callbacks.
    static func compose(_ definitions: [ComponentDefinition]) -> [ComponentDefinition] {
        definitions.map { host in
            guard host.accepts != nil, var spec = host.provider else { return host }
            var result = host
            for source in sources(for: host, in: definitions).dropFirst() {
                guard let extra = source.provider else { continue }
                for entry in extra.kinds {
                    let id = kind(entry.id, from: source, host: host)
                    guard !spec.kinds.contains(where: { $0.id == id }) else { continue }
                    spec.kinds.append(.init(id: id, title: entry.title))
                    spec.samples[id] = extra.sample(kind: entry.id)
                }
                for field in extra.fields where !spec.fields.contains(where: { $0.name == field.name }) {
                    spec.fields.append(field)
                }
                for part in extra.extraParts where !spec.extraParts.contains(part) { spec.extraParts.append(part) }
            }
            result.provider = spec
            return result
        }
    }

    static func rows(list: LayoutNode, host: ComponentDefinition, components: [ComponentDefinition],
                     items: [String: [AnyJSON]]) -> [AnyJSON] {
        var results: [AnyJSON] = []
        var seen = Set<String>()
        for source in sources(for: host, in: components) where !list.listSettings.disabledProviders.contains(source.type) {
            let name = LayoutDocument.instanceName(source.type, list.id)
            for item in items[name] ?? [] {
                guard var row = item.object, let key = row["id"]?.string else { continue }
                let rawKind = row["kind"]?.string ?? list.listSettings.source.fallbackKind
                if source.type != host.type {
                    guard !key.isEmpty, source.provider?.kinds.contains(where: { $0.id == rawKind }) == true else { continue }
                } else if host.accepts != nil && rawKind.contains("__") { continue }
                let identity = host.accepts == nil ? key : "\(source.type):\(key)"
                guard seen.insert(identity).inserted else { continue }
                row["id"] = AnyJSON(identity)
                row["kind"] = AnyJSON(kind(rawKind, from: source, host: host))
                row["_source"] = AnyJSON(source.type)
                row["_originalID"] = AnyJSON(key)
                row["_originalKind"] = AnyJSON(rawKind)
                results.append(.object(row))
            }
        }
        if host.accepts != nil {
            if host.merge?.ranked == true {
                func score(_ row: AnyJSON) -> Double { min(1000, max(-1000, row["score"]?.number ?? 0)) }
                results.sort { score($0) > score($1) }
            }
            var keys = Set<String>()
            results.removeAll { row in
                if row["fallback"]?.bool == true { return false }
                guard let key = row["deduplicate"]?.string else { return false }
                let scope = host.merge?.sharedKeys == true ? "" : (row["_source"]?.string ?? "") + ":"
                return !keys.insert(scope + key).inserted
            }
            if results.contains(where: { $0["fallback"]?.bool != true }) {
                results.removeAll { $0["fallback"]?.bool == true }
            }
        }
        return Array(results.prefix(max(0, list.listSettings.limit)))
    }

    static func payload(_ data: AnyJSON) -> AnyJSON {
        guard var row = data.object else { return data }
        row["selected"] = nil
        row["_source"] = nil
        if let id = row.removeValue(forKey: "_originalID") { row["id"] = id }
        if let kind = row.removeValue(forKey: "_originalKind") { row["kind"] = kind }
        return .object(row)
    }
}

/// A reusable hierarchy, instantiated as normal editor nodes. Local bindings beginning
/// with "$" are scoped to the new instance. References to external inputs stay shared.
extension LayoutNode {
    func instantiated(as rootID: String, keepingSlots: Bool = false) -> LayoutNode {
        let ids = Dictionary(uniqueKeysWithValues: flattened.map { ($0.id, id == $0.id ? rootID : "\(rootID)-\($0.id)") })
        func copy(_ original: LayoutNode) -> LayoutNode {
            var node = original
            if !keepingSlots { node.slot = nil }
            node.id = ids[original.id]!
            if let old = node.triggerOwnerID, let new = ids[old] { node.type = LayoutDocument.panelName(new) }
            if let link = node.props?["linked"]?.string, let target = ids[link] { node.props?["linked"] = .string(target) }
            if let input = node.props?["input"]?.string, input.hasPrefix("$") { node.props?["input"] = .string(rootID + input) }
            if var list = node.list {
                list.inputs = list.inputs.mapValues { $0.hasPrefix("$") ? rootID + $0 : $0 }
                node.list = list
            }
            node.children = original.children.map(copy)
            return node
        }
        return copy(self)
    }
}

struct ShellDefinition: Decodable, Equatable, Sendable {
    var id: String
    var root: [LayoutNode]
    var props: [String: [String: JSONValue]]?
    var features: [String: [String]]?
    var rules: [LayoutStyle.Rule]?
    var document: LayoutDocument { LayoutDocument(root: root, props: props ?? [:]) }
}

struct SlotPlacement: Decodable, Equatable, Sendable {
    var slot: String
    var contract: String?
    var node: LayoutNode
    var order: Int?
    var styles: [String]?
}

extension LayoutDocument {
    /// The recovery UI has no installed dependencies or feature-specific bindings.
    static var recovery: Self {
        Self(root: [
            LayoutNode(id: "viewport", type: webViewType, layout: Placement(left: 0, top: 38, right: 0, bottom: 0)),
            LayoutNode(id: "location", type: "Field", layout: Placement(left: 8, top: 0, right: 8, height: 32),
                       props: ["content": "address", "style": "bar", "showIcon": true]),
        ])
    }

    /// A shell is an initial document. Other packages only know named slots, never the
    /// owner's node ids. Resolve nested slots to a fixed point, rejecting cycles and
    /// collisions independently. The editor owns the resulting tree after setup.
    mutating func place(_ definitions: [ComponentDefinition], style: String) -> [String] {
        var pending = definitions.sorted { $0.type < $1.type }.flatMap { definition in
            definition.placements.filter { $0.styles?.contains(style) ?? true }.map { (definition.type, $0) }
        }.sorted { ($0.1.order ?? 0) < ($1.1.order ?? 0) }
        var rejected: [String] = []
        while !pending.isEmpty {
            let count = pending.count
            pending.removeAll { (owner, placement) in
                let key = owner + ":" + placement.node.id
                guard placements[key] == nil else { return true }
                let ids = placement.node.flattened.map(\.id)
                guard Set(ids).count == ids.count else { rejected.append(key); return true }
                let added = placement.node.instantiated(as: owner + "-" + placement.node.id, keepingSlots: true)
                var candidate = self
                candidate.placements[key] = added.id
                if placement.slot == "window" {
                    candidate.root.append(added)
                } else {
                    let hosts = allNodes.filter { host in
                        guard host.slot == placement.slot && (host.isPanel || host.type == Self.webViewType) else { return false }
                        if let required = host.panel?.accepts, required != placement.contract { return false }
                        return true
                    }
                    guard let host = hosts.first else { return false }
                    guard hosts.count == 1 else { rejected.append(owner); return true }
                    candidate.update(host.id) { $0.children.append(added) }
                }
                if (try? candidate.validate()) != nil { self = candidate }
                else { rejected.append(owner + " / " + placement.node.id) }
                return true
            }
            // A slot not exposed by this shell is optional. The component remains placeable.
            if pending.count == count { break }
        }
        return rejected
    }

    /// Preserve edits, moves and deletions when the feature selection changes on the same shell.
    mutating func reconcile(from previous: LayoutDocument, to next: LayoutDocument) {
        let old = Set(previous.allNodes.map(\.id))
        let new = Set(next.allNodes.map(\.id))
        for node in previous.allNodes where !new.contains(node.id) {
            remove(node.id)
        }
        for node in next.allNodes {
            if !old.contains(node.id) {
                let parent = next.parent(of: node.id)?.id
                guard self.node(node.id) == nil, parent == nil || self.node(parent!) != nil else { continue }
                if let parent { update(parent) { $0.children.append(node) } }
                else { root.append(node) }
            } else if let before = previous.node(node.id), before.layout != node.layout {
                update(node.id) { if $0.layout == before.layout { $0.layout = node.layout } }
            }
        }
        placements = next.placements
    }

    mutating func removePlacements(ownedBy owners: Set<String>) {
        let keys = placements.filter { pair in owners.contains(String(pair.key.prefix { $0 != ":" })) }
        for (key, rootID) in keys {
            remove(rootID)
            placements[key] = nil
        }
    }

    mutating func installTemplates(_ components: [ComponentDefinition]) {
        for (node, host) in LayoutStore.providedLists(in: self, components: components) {
            var list = node
            list.installTemplates(for: host, components: components)
            guard node != list else { continue }
            var candidate = self
            candidate.update(node.id) { $0 = list }
            if (try? candidate.validate()) != nil { self = candidate }
        }
    }
}

extension PanelSettings {
    enum Flow: String, Codable, CaseIterable, Sendable {
        case free, horizontal, vertical, grid, overlay, split
    }

    /// Explicit lengths reserve space, flexible children share the remainder.
    func positions(_ children: [LayoutNode], in area: CGRect) -> [String: CGRect] {
        let nodes = children.filter { $0.role != .hover }
        guard flow != .free, !nodes.isEmpty else { return [:] }
        let horizontal = flow == .horizontal || flow == .split
        let axis = horizontal ? area.width : area.height
        let gap = min(max(0, spacing), axis / CGFloat(nodes.count))
        let available = max(0, axis - gap * CGFloat(nodes.count - 1))
        let lengths = nodes.map { horizontal ? $0.layout.width : $0.layout.height }
        let requested = lengths.compactMap { $0 }.reduce(0) { $0 + max(0, $1) }
        let scale = requested > available ? available / requested : 1
        let fill = max(0, available - requested) / CGFloat(max(1, lengths.filter { $0 == nil }.count))
        var offset: CGFloat = 0
        var result: [String: CGRect] = [:]
        for (index, child) in nodes.enumerated() {
            switch flow {
            case .free: break
            case .overlay: result[child.id] = area
            case .grid:
                let columns = min(max(1, columnCount), nodes.count)
                let rows = (nodes.count + columns - 1) / columns
                let g = min(gap, area.width / CGFloat(columns))
                let w = max(0, (area.width + g) / CGFloat(columns) - g)
                let h = max(0, (area.height + g) / CGFloat(rows) - g)
                result[child.id] = CGRect(x: area.minX + CGFloat(index % columns) * (w + g),
                                         y: area.minY + CGFloat(index / columns) * (h + g), width: w, height: h)
            case .horizontal, .vertical, .split:
                let length = flow == .split && nodes.count == 2
                    ? available * (index == 0 ? splitRatio : 1 - splitRatio)
                    : (lengths[index].map { max(0, $0) * scale } ?? fill)
                result[child.id] = horizontal
                    ? CGRect(x: area.minX + offset, y: area.minY, width: length, height: area.height)
                    : CGRect(x: area.minX, y: area.minY + offset, width: area.width, height: length)
                offset += length + gap
            }
        }
        return result
    }
}

extension LayoutNode {
    /// Remember which kinds the editor has seen. Deleting a row is an edit, even after a restart.
    mutating func installTemplates(for host: ComponentDefinition, components: [ComponentDefinition]) {
        guard let spec = host.provider else { return }
        var settings = listSettings
        var known = settings.knownKinds.union(children.filter(\.isItem).map(\.itemSettings.kind))
        let sources = Contributions.sources(for: host, in: components)
        for kind in spec.kinds where known.insert(kind.id).inserted {
            let source = sources.first(where: { kind.id.hasPrefix($0.type + "__") }) ?? host
            let raw = source.type == host.type ? kind.id : String(kind.id.dropFirst(source.type.count + 2))
            // An older single-provider layout may have an edited template under its original name.
            let legacy = spec.kinds.contains { $0.id == raw } ? nil : children.first { $0.isItem && $0.itemSettings.kind == raw }
            let fallback = LayoutNode.item(kind: kind.id, source: .component, provider: source.provider, idPrefix: id)
            var row = (legacy ?? source.templates[raw])?.instantiated(as: id + "-" + kind.id) ?? fallback
            var item = row.itemSettings
            item.kind = kind.id
            row.item = item
            let occupied = Set(flattened.map(\.id))
            if !occupied.isDisjoint(with: row.flattened.map(\.id)) { row = row.instantiated(as: LayoutNode.newID()) }
            children.append(row)
        }
        settings.knownKinds = known
        list = settings
    }
}

/// Resolve all declared surfaces together. A page gets exactly one native mount.
/// A second explicit reference is a preview. Automatic surfaces keep their
/// page when focus moves within a visible group.
@MainActor
struct WindowSurfaces {
    var hosts: [String: WorkspacePlan] = [:]
    var previews: [String: UUID] = [:]
    var visible: [UUID] = []
    var focusedFrame: CGRect = .zero
    var focusedHost: String?
    var adjacent: UUID?
    var links: [String: LinkDestination] = [:]
    var standalone: WorkspacePlan?

    init(document: LayoutDocument, frames: WindowFrames, hidden: Set<String>, bounds: CGRect,
         pages: PageRegistry, workspace: WorkspacePlan?, fullscreen: Bool, internalPage: Bool) {
        guard let focused = pages.focused else { return }
        let available = document.webViews.filter { node in
            !hidden.contains(node.id) && !document.ancestors(of: node.id).contains(where: { hidden.contains($0.id) })
                && frames.frames[node.id]?.isEmpty == false
        }
        if fullscreen || (internalPage && available.isEmpty) {
            standalone = .single(focused)
            visible = [focused]
            focusedFrame = bounds
            return
        }
        let ids = pages.webPages.map(\.id)
        let owner = available.first { $0.props?["binding"]?.string == "workspace" }
            ?? available.first { $0.props?["binding"]?.string == nil }
        let usePlan = workspace != nil && pages.workspace != nil && !internalPage
        var claimed = Set<UUID>()
        func assign(_ plan: WorkspacePlan, to node: LayoutNode) {
            hosts[node.id] = plan
            claimed.formUnion(plan.panes.map(\.id))
            if let pane = plan.panes.first(where: { $0.id == focused }), let frame = frames.frames[node.id] {
                focusedFrame = pane.frame(in: frame)
                focusedHost = node.id
            }
        }
        // Persistent UUID bindings keep their live native views as focus moves.
        for node in available {
            guard let ref = node.props?["binding"]?.string, let id = UUID(uuidString: ref), ids.contains(id) else { continue }
            if claimed.contains(id) { previews[node.id] = id }
            else { assign(.single(id), to: node) }
        }
        if internalPage, let first = owner ?? available.first {
            if let old = hosts[first.id] { claimed.subtract(old.panes.map(\.id)) }
            previews[first.id] = nil
            assign(.single(focused), to: first)
        } else if usePlan, let owner, let plan = workspace?.validated(focused: focused, available: Set(ids)) {
            let remaining = plan.panes.filter { !claimed.contains($0.id) }
            if !remaining.isEmpty {
                assign(WorkspacePlan(panes: remaining, links: plan.links, adjacent: plan.adjacent), to: owner)
                adjacent = plan.adjacent
                links = plan.links ?? [:]
            }
        }
        for node in available where node.props?["binding"]?.string == "focused" && hosts[node.id] == nil {
            if claimed.contains(focused) { previews[node.id] = focused }
            else { assign(.single(focused), to: node) }
        }
        let free = available.filter {
            hosts[$0.id] == nil && previews[$0.id] == nil &&
                ["auto", "workspace"].contains($0.props?["binding"]?.string ?? "auto")
        }
        if !free.isEmpty {
            var rest = ids.filter { !claimed.contains($0) }
            let count = free.count
            let start = (rest.firstIndex(of: focused) ?? 0) / count * count
            rest = Array(rest.dropFirst(start).prefix(count))
            for (node, id) in zip(free, rest) { assign(.single(id), to: node) }
        }
        if !claimed.contains(focused), let fallback = available.first(where: { hosts[$0.id] == nil }) ?? available.last {
            previews[fallback.id] = nil
            assign(.single(focused), to: fallback)
        }
        visible = available.flatMap { hosts[$0.id]?.panes.map(\.id) ?? [] }
    }
}

/// An add-on can return normalized child frames for any container. Invalid or
/// incomplete replies fall back to that container's built-in flow as a unit.
struct ChildFrame: Codable, Equatable, Sendable {
    var id: String
    var x, y, width, height: Double
    func rect(in area: CGRect) -> CGRect? {
        guard x >= 0, y >= 0, width > 0, height > 0,
              x + width <= 1.000001, y + height <= 1.000001 else { return nil }
        return CGRect(x: area.minX + x * area.width, y: area.minY + y * area.height,
                      width: width * area.width, height: height * area.height)
    }
}

typealias Arrangements = [String: [ChildFrame]]

extension PanelSettings {
    func arrange(_ children: [LayoutNode], in area: CGRect, custom: [ChildFrame]?) -> [String: CGRect] {
        let normal = children.filter { $0.role != .hover }
        if layoutProvider != nil, let custom, custom.count == normal.count,
           Set(custom.map(\.id)) == Set(normal.map(\.id)) {
            var result: [String: CGRect] = [:]
            for spec in custom {
                guard let rect = spec.rect(in: area) else { return positions(children, in: area) }
                result[spec.id] = rect
            }
            return result
        }
        return positions(children, in: area)
    }
}

extension LayoutDocument {
    /// Prefer an explicit node ID. A link by provider name resolves in the closest
    /// containing scope so duplicating a compound view keeps its wiring local.
    func linkedList(for field: LayoutNode) -> LayoutNode? {
        guard let link = field.props?["linked"]?.string, !link.isEmpty else { return nil }
        if let exact = node(link), exact.isList { return exact }
        for scope in ancestors(of: field.id).reversed() {
            if let list = scope.flattened.first(where: { $0.isList && $0.name == link }) { return list }
        }
        return allNodes.first { $0.isList && $0.name == link }
    }
}
