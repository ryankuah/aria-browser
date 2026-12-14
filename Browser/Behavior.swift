import Foundation

/// Synchronous decisions for WebKit, focus and persistence. Rules are data, so
/// a slow or crashed worker can never block a close or a navigation delegate.
struct BehaviorRule: Codable, Sendable, Equatable {
    var hook: String
    var value: String
    var host: String?
    var gesture: String?
    var crossOrigin: Bool?
    var workspace: String?
    var tag: String?
    var focused: Bool?

    static let options: [String: [String]] = [
        "link.route": ["source", "background", "foreground", "adjacent"],
        "page.insert": ["afterSource", "beforeSource", "first", "last"],
        "page.afterClose": ["opener", "previous", "next", "first", "last", "lastFocused"],
        "page.remember": ["allow", "skip"],
        "session.capture": ["allow", "skip"],
        "session.restore": ["allow", "skip"],
        "session.focus": ["saved", "first", "last"],
        "history.record": ["allow", "skip"],
    ]

    func matches(url: URL?, context: String?, tags: Set<String>, active: Bool, chord: String?, external: Bool?) -> Bool {
        if let gesture, gesture != chord { return false }
        if let crossOrigin, crossOrigin != external { return false }
        if let host, host.lowercased() != url?.host?.lowercased() { return false }
        if let workspace, workspace != context { return false }
        if let tag, !tags.contains(tag) { return false }
        return focused == nil || focused == active
    }
}

/// The same deterministic election is used for rules, commands and public
/// metadata channels. An explicit connection wins, then priority, then ID.
struct BehaviorGraph: Sendable {
    let components: [ComponentDefinition]
    let routing: [String: String]

    init(_ definitions: [ComponentDefinition] = [], routing: [String: String] = [:]) {
        components = definitions.sorted { a, b in
            a.priority == b.priority ? a.type < b.type : a.priority > b.priority
        }
        self.routing = routing
    }

    func provider(_ key: String, where matches: (ComponentDefinition) -> Bool) -> ComponentDefinition? {
        if let choice = routing[key] {
            if choice == "$native" { return nil }
            if let component = components.first(where: { $0.type == choice }) { return matches(component) ? component : nil }
        }
        return components.first(where: matches)
    }

    var choices: [String: [String]] {
        var result: [String: [String]] = [:]
        for c in components {
            var keys = Set(c.hooks.map(\.hook))
            keys.formUnion(c.handles.keys.map { "command." + $0 })
            keys.formUnion(c.linkRules.keys.map { "link." + $0 })
            if let channel = c.publishes { keys.insert(channel) }
            for key in keys { result[key, default: []].append(c.type) }
        }
        return result
    }

    var channels: [String: String] {
        var result: [String: String] = [:]
        for key in Set(components.compactMap(\.publishes)) {
            result[key] = provider(key) { $0.publishes == key }?.type
        }
        return result
    }

    func decide(_ key: String, url: URL? = nil, workspace: String? = nil,
                tags: Set<String> = [], focused: Bool = false, gesture: String? = nil, crossOrigin: Bool? = nil) -> String? {
        func match(_ c: ComponentDefinition) -> BehaviorRule? {
            c.hooks.first { rule in
                guard rule.hook == key else { return false }
                // A plain-click takeover or blanket session discard needs an explicit connection.
                if key == "link.route" && gesture == "click" && routing[key] != c.type { return false }
                if key.hasPrefix("session."), rule.value == "skip", rule.host == nil, rule.tag == nil,
                   rule.workspace == nil, rule.focused == nil, routing[key] != c.type { return false }
                return rule.matches(url: url, context: workspace, tags: tags, active: focused, chord: gesture, external: crossOrigin)
            }
        }
        return provider(key, where: { match($0) != nil }).flatMap(match)?.value
    }
}

extension LayoutStore {
    var behavior: BehaviorGraph { BehaviorGraph(activeComponents, routing: document.routing) }
}

@MainActor extension PageRegistry {
    func tags(for id: UUID, graph: BehaviorGraph) -> Set<String> {
        Set(graph.channels.compactMap { key, owner in metadata[owner]?[id.uuidString] != nil ? key : nil })
    }

    func decision(_ hook: String, for page: BrowserPage, graph: BehaviorGraph) -> String? {
        graph.decide(hook, url: page.url, workspace: workspace, tags: tags(for: page.id, graph: graph), focused: focused == page.id)
    }

    mutating func insert(_ page: BrowserPage, source: UUID?, graph: BehaviorGraph) {
        let index = source.flatMap { id in open.firstIndex { $0.id == id } }
        let offset: Int
        let sourceTags = source.map { tags(for: $0, graph: graph) } ?? []
        switch graph.decide("page.insert", url: page.url, workspace: workspace, tags: sourceTags, focused: source == focused) {
        case "first": offset = 0
        case "last": offset = open.count
        case "beforeSource": offset = index ?? open.count
        default: offset = index.map { $0 + 1 } ?? open.count
        }
        open.insert(page, at: offset)
    }

    func successor(after index: Int, graph: BehaviorGraph) -> UUID? {
        let closing = open[index]
        let remaining = open.filter { $0.id != closing.id }
        guard let first = remaining.first else { return nil }
        switch decision("page.afterClose", for: closing, graph: graph) {
        case "opener":
            if let parent = parents[closing.id], remaining.contains(where: { $0.id == parent }) { return parent }
        case "next": return remaining[min(index, remaining.count - 1)].id
        case "last": return remaining.last?.id
        case "first": return first.id
        case "lastFocused":
            let ids = Set(remaining.map(\.id))
            if let id = focusHistory.last(where: { ids.contains($0) }) { return id }
        default: break
        }
        return remaining[max(0, index - 1)].id
    }
}

extension LayoutStore {
    /// A read-only description for editors and agents. It contains no browser
    /// data, local component state, script source or credential material.
    var capabilities: AnyJSON {
        func strings<S: Sequence>(_ values: S) -> AnyJSON where S.Element == String {
            .array(values.sorted().map(AnyJSON.string))
        }
        let entries: [AnyJSON] = userComponents.map { c in
            var entry: [String: AnyJSON] = [
                "package": AnyJSON(c.package), "id": AnyJSON(c.type), "title": AnyJSON(c.title), "group": AnyJSON(c.group),
                "uses": strings(c.uses), "commands": strings(c.handles.keys),
                "services": .object(c.services.mapValues(AnyJSON.string)), "workspace": AnyJSON(c.isWorkspace), "layout": AnyJSON(c.isLayoutProvider),
                "accepts": AnyJSON(c.accepts), "contributes": AnyJSON(c.contributes),
                "publishes": AnyJSON(c.publishes), "active": AnyJSON(isActive(c)),
                "hooks": strings(c.hooks.map(\.hook)), "priority": AnyJSON(c.priority),
                "placements": strings(c.placements.map(\.slot))
            ]
            entry["packageId"] = AnyJSON(c.identity?.id)
            entry["packageVersion"] = AnyJSON(c.identity?.version)
            entry["application"] = AnyJSON(c.application?.contract)
            entry["route"] = AnyJSON(c.pageRoute)
            entry["file"] = AnyJSON(c.source?.lastPathComponent)
            entry["slots"] = strings((c.blueprint?.flattened ?? c.shell?.document.allNodes ?? []).compactMap(\.slot))
            entry["props"] = strings(c.props.map(\.name))
            entry["events"] = strings(c.on.keys)
            entry["templates"] = strings(c.templates.keys)
            return .object(entry)
        }
        let services: [AnyJSON] = AddonRuntime.shared.records.map { record in
            let m = record.manifest
            return ["id": AnyJSON(m.name), "title": AnyJSON(m.title), "version": AnyJSON(m.version),
                    "packageId": AnyJSON(packageOwners[m.fileName]?.id), "permissions": strings(m.permissions.map(\.rawValue)),
                    "provides": .object(m.provides.mapValues(AnyJSON.string)), "requires": .object(m.requires.mapValues(AnyJSON.string)),
                    "optionalRequires": .object(m.optionalRequires.mapValues(AnyJSON.string)), "active": strings(record.activeContracts)]
        }
        let packages: [AnyJSON] = Dictionary(grouping: packageOwners.keys, by: { packageOwners[$0]! }).map { owner, files in
            ["id": AnyJSON(owner.id), "title": AnyJSON(owner.title), "version": AnyJSON(owner.version),
             "files": strings(files), "awaitingApproval": AnyJSON(pendingApprovals.contains { $0.id == owner.id })]
        }.sorted { ($0["id"]?.string ?? "") < ($1["id"]?.string ?? "") }
        return ["version": 4, "packages": .array(packages), "contracts": .object(AddonRuntime.shared.publicCapabilities), "services": .array(services), "components": .array(entries), "sections": strings(StateSection.all),
                "events": strings(ComponentEvent.allNames), "hooks": .object(BehaviorRule.options.mapValues(strings)),
                "routing": .object(document.routing.mapValues(AnyJSON.string)),
                "providers": .object(AddonRuntime.shared.activeProviders.mapValues(AnyJSON.string))]
    }

    func exportCapabilities() {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let url = directory.appendingPathComponent("capabilities.json")
        do {
            let data = try encoder.encode(capabilities)
            if (try? Data(contentsOf: url)) != data { try data.write(to: url, options: .atomic) }
        } catch {
            NSLog("Aria capability export failed: %@", error.localizedDescription)
        }
    }
}
