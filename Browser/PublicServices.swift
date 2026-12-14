import AppKit
import Foundation

/// Public interfaces shared by worker components and VM dependencies. A bare
/// "provides" entry is private until its provider declares a contract.
struct ServiceContract: Codable, Equatable, Sendable {
    static let native = "$native"
    static let vmReadable: Set<String> = ["bookmarks", "history", "downloads", "profiles", "settings"]
    let version: String
    let schema: String
    let initial: AnyJSON
    let actions: [String]
    let events: [String]
    let hooks: [String]
    let contributions: [String]
    let metadata: Bool
    let section: String?
    let orderedField: String?
    /// Volatile replies for sibling UI only. Never included in shared state.
    var packageQueries: [String] = []
    var packageActions: [String] = []
    var signals: [String] { section == nil ? [] : events }

    static func validName(_ value: String) -> Bool {
        value.utf8.count <= 128 && value.range(of: #"^[a-z][a-zA-Z0-9]*(?:[.-][a-zA-Z0-9]+)*$"#, options: .regularExpression) != nil &&
            !["state", "metadata", "setMetadata", "contributions", "describe", "adopt",
              "constructor", "prototype", "then", "toString", "valueOf", "teardown"].contains(value)
    }
    static func names(_ raw: AnyJSON?) throws -> [String] {
        guard let raw else { return [] }
        let names = raw.array?.compactMap(\.string) ?? []
        guard names.count == raw.array?.count, names.count <= 128, Set(names).count == names.count, names.allSatisfy(validName)
        else { throw AddonRuntimeError.invalidManifest("Invalid or duplicate service member.") }
        return names.sorted()
    }

    static func parse(_ value: AnyJSON, version: String) throws -> Self {
        guard let schema = value["schema"]?.string, !schema.isEmpty, schema.utf8.count <= 128,
              let initial = value["initial"], let fields = initial.object, fields.keys.allSatisfy({ !$0.isEmpty && !$0.hasPrefix("__") })
        else { throw AddonRuntimeError.invalidManifest("A service requires a schema and JSON object initial state.") }
        let actions = try names(value["actions"]), hooks = try names(value["hooks"])
        let points = try names(value["contributions"])
        guard Set(hooks).isSubset(of: actions), Set(points).isDisjoint(with: actions) else {
            throw AddonRuntimeError.invalidManifest("Hooks must target actions. Contribution points need distinct names.")
        }
        let queries = try names(value["packageQueries"]), commands = try names(value["packageActions"])
        guard Set(queries + commands + actions + points).count == queries.count + commands.count + actions.count + points.count else {
            throw AddonRuntimeError.invalidManifest("Service methods must have distinct names.")
        }
        return try Self(version: version, schema: schema, initial: initial, actions: actions,
                        events: names(value["events"]), hooks: hooks, contributions: points,
                        metadata: value["metadata"]?.bool == true, section: nil, orderedField: nil,
                        packageQueries: queries, packageActions: commands)
    }

    static let browser: [String: ServiceContract] = {
        var all: [String: ServiceContract] = [:]
        func add(_ section: String, _ actions: [String], signals: [String] = [], order: String? = nil,
                 metadata: Bool = false, hooks: [String] = [], contributions: [String] = []) {
            let name = "browser." + section
            all[name] = Self(version: "1.0.0", schema: name + "@1", initial: .null, actions: actions,
                             events: signals, hooks: hooks, contributions: contributions, metadata: metadata,
                             section: section, orderedField: order)
        }
        add("pages", ["newPage", "closePage", "focusPage", "movePage", "mutePage", "navigatePage"],
            signals: ["pageCreated", "pageClosed", "pageFocused", "pagesReordered", "visibilityChanged", "metadataChanged", "workspaceChanged", "pageChanged"],
            metadata: true, contributions: ["commands"])
        add("page", ["back", "forward", "reload", "stop", "retry", "zoomIn", "zoomOut", "resetZoom", "copyLink", "togglePermission"],
            signals: ["pageChanged", "pageFocused"])
        add("bookmarks", ["saveBookmark", "removeBookmark", "openBookmark", "copyBookmark", "editBookmark"],
            signals: ["bookmarksChanged"], order: "", metadata: true, hooks: ["saveBookmark"], contributions: ["commands"])
        add("history", ["refreshHistory"], signals: ["historyChanged"], order: "visits", metadata: true, contributions: ["filters"])
        add("session", ["restorePage"], signals: ["sessionChanged"], order: "recent")
        add("downloads", ["openDownload", "cancelDownload", "retryDownload", "revealDownload", "copyDownloadSource", "copyDownloadPath"],
            signals: ["downloadsChanged"], order: "", metadata: true, contributions: ["commands"])
        add("profiles", ["switchProfile"], signals: ["profileChanged"], order: "items")
        add("passwords", ["refreshPasswords", "fillPassword", "savePassword", "copyPassword", "copyPasswordUsername", "deletePassword"],
            signals: ["credentialsChanged"])
        add("settings", ["setBezelStyle", "setSearchEngine"])
        add("notices", ["showNotice", "dismissNotice"])
        add("console", ["clearConsole", "copyConsole"])
        add("address", ["typeAddress", "previewAddress"])
        return all
    }()

    func validate(_ state: AnyJSON) throws {
        guard let fields = initial.object, let data = state.object, fields.keys == data.keys,
              fields.allSatisfy({ key, sample in
                  switch (sample, data[key]) {
                  case (.null, _), (.bool, .bool), (.number, .number), (.string, .string), (.array, .array), (.object, .object): true
                  default: false
                  }
              }), state.jsonString().utf8.count <= ServiceStorage.maxBytes else {
            throw AddonRuntimeError.invalidManifest("Invalid or oversized state for \(schema).")
        }
    }

    func compatible(with old: Self) -> Bool {
        schema == old.schema && AddonSemver(version)?.major == AddonSemver(old.version)?.major &&
            Set(actions).isSuperset(of: old.actions) && Set(hooks).isSuperset(of: old.hooks) &&
            Set(events).isSuperset(of: old.events) && Set(contributions).isSuperset(of: old.contributions) &&
            Set(packageQueries).isSuperset(of: old.packageQueries) && Set(packageActions).isSuperset(of: old.packageActions) &&
            (!old.metadata || metadata) && section == old.section
    }

    private var stateFields: [String] {
        switch section {
        case "pages": ["all", "focused", "visible", "workspace", "channels", "metadata"]
        case "page": ["zoom", "zoomText", "zoomFlash", "security", "securityLabel", "securityIcon",
                      "canSetPermissions", "camera", "microphone", "find", "failed", "failure"]
        case "session": ["recent"]
        case "profiles": ["activeId", "activeName", "items"]
        case "history": ["visits", "journeys"]
        case "passwords": ["items", "currentOrigin", "matchingIds", "lastError"]
        case "settings": ["bezelStyle", "bezelStyles", "searchEngine", "searchEngines", "isDefaultBrowser", "downloadsFolder"]
        case "address": ["query", "mode", "text", "pageId", "focus", "editing"]
        case "bookmarks", "downloads", "console", "notices": ["[]"]
        default: initial.object?.keys.sorted() ?? []
        }
    }

    var description: [String: AnyJSON] {
        func strings(_ values: [String]) -> AnyJSON { .array(values.map(AnyJSON.string)) }
        return ["version": AnyJSON(version), "schema": AnyJSON(schema), "state": strings(stateFields),
                "actions": strings(actions), "packageQueries": strings(packageQueries), "packageActions": strings(packageActions), "events": strings(["changed"] + events), "hooks": strings(hooks),
                "metadata": AnyJSON(metadata), "contributions": strings(contributions),
                "uses": AnyJSON(section), "storage": section == nil ? "contract" : "browser",
                "replacement": section == nil ? "provider" : (orderedField == nil ? "protected" : "ordering"),
                "orderedField": AnyJSON(orderedField)]
    }
}

struct ServiceExtension: Equatable, Sendable {
    var hooks: [String]
    var contributions: [String]
    func matches(_ spec: ServiceContract) -> Bool {
        Set(hooks).isSubset(of: spec.hooks) && Set(contributions).isSubset(of: spec.contributions)
    }
}

extension AddonManifest {
    mutating func parseServices(_ raw: [String: AnyJSON]) throws {
        for (name, version) in provides where name.hasPrefix("browser.") {
            guard let spec = ServiceContract.browser[name], spec.orderedField != nil,
                  hasBrowserPermission, spec.version == version else {
                throw AddonRuntimeError.invalidManifest("Protected or incompatible browser service \(name).")
            }
            contracts[name] = spec
        }
        for key in ["contracts", "extends"] where raw[key] != nil && raw[key]?.object == nil {
            throw AddonRuntimeError.invalidManifest("\(key) must be an object.")
        }
        for (name, value) in raw["contracts"]?.object ?? [:] {
            guard ServiceContract.validName(name), !name.hasPrefix("browser."), let version = provides[name] else {
                throw AddonRuntimeError.invalidManifest("A contract must name a provided service and version.")
            }
            contracts[name] = try ServiceContract.parse(value, version: version)
        }
        for (name, value) in raw["extends"]?.object ?? [:] {
            guard requires[name] != nil, provides[name] == nil, value.object != nil,
                  !name.hasPrefix("browser.") || hasBrowserPermission else {
                throw AddonRuntimeError.invalidManifest("An extension must require its target contract and its permissions.")
            }
            extensions[name] = try ServiceExtension(hooks: ServiceContract.names(value["hooks"]),
                                                    contributions: ServiceContract.names(value["contributions"]))
        }
    }

    static var browserServices: Self {
        Self(name: ServiceContract.native, version: "1.0.0", title: "Aria", icon: "globe", summary: "Browser services",
             provides: ServiceContract.browser.mapValues(\.version), requires: [:], optionalRequires: [:], permissions: [],
             contracts: ServiceContract.browser, fileName: "", sourceURL: nil)
    }
}

/// State and ownership move together. No new database is opened on handoff.
struct ServiceStorage {
    static let maxBytes = 2_097_152
    struct Record: Codable, Equatable {
        var contract: ServiceContract
        var owner: String
        var state: AnyJSON
        var metadata: [String: [String: AnyJSON]] = [:]
    }
    let url: URL
    private(set) var records: [String: Record] = [:]
    private var lastData: Data?
    private var loadFailure: String?

    init(directory: URL) {
        url = directory.appendingPathComponent("service-state.json")
        do {
            if FileManager.default.fileExists(atPath: url.path) {
                let bytes = try Data(contentsOf: url)
                records = try JSONDecoder().decode([String: Record].self, from: bytes)
                lastData = bytes
            }
        } catch { loadFailure = error.localizedDescription }
    }

    mutating func commit(_ next: [String: Record]) throws {
        if let loadFailure { throw AddonRuntimeError.invalidManifest("Service data needs recovery. " + loadFailure) }
        let current = FileManager.default.fileExists(atPath: url.path) ? try Data(contentsOf: url) : nil
        guard lastData == current else { throw AddonRuntimeError.invalidManifest("Service data changed on disk. Reload the profile.") }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let bytes = try encoder.encode(next)
        if lastData != bytes {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try bytes.write(to: url, options: .atomic)
            lastData = bytes
        }
        records = next
    }
}


extension AddonRuntime {
    enum ServiceCaller {
        case component(String, ActionOrigin, Set<String>, String)
        case application(String)
        case service(AddonManifest)

        var namespace: String {
            switch self {
            case let .component(name, _, _, _): "component:" + LayoutDocument.baseType(name)
            case let .application(id): "application:" + id
            case let .service(m): "service:" + m.providerID
            }
        }
        var interactive: Bool {
            switch self {
            case let .component(_, origin, _, _): origin == .userAction || origin == .userKey
            // A background VM never inherits a component gesture. Apps can only
            // mutate the managed service in their own package, checked at mount.
            case .service: false
            case .application: true
            }
        }
        var description: AnyJSON {
            switch self {
            case let .component(name, origin, _, window):
                ["component": AnyJSON(LayoutDocument.baseType(name)), "instance": AnyJSON(name),
                 "origin": AnyJSON(String(describing: origin)), "windowId": AnyJSON(window)]
            case let .application(id): ["application": AnyJSON(id)]
            case let .service(m): ["service": AnyJSON(m.name)]
            }
        }
    }

    func publicContract(_ name: String) -> ServiceContract? {
        if let native = ServiceContract.browser[name] { return native }
        guard let provider = contractToAddon[name] else { return nil }
        return vmsByAddon[provider]?.manifest.contracts[name]
    }

    var publicCapabilities: [String: AnyJSON] {
        var result: [String: AnyJSON] = [:]
        for name in Set(ServiceContract.browser.keys).union(providersByContract.keys).union(serviceStorage.records.keys) {
            guard let spec = publicContract(name) ?? serviceStorage.records[name]?.contract
                    ?? records.compactMap({ $0.manifest.contracts[name] }).first else { continue }
            var info = spec.description
            info["provider"] = AnyJSON(activeProviders[name])
            info["eventChannel"] = AnyJSON("service." + name)
            if let section = spec.section {
                info["stateType"] = AnyJSON("BrowserState[\"" + section + "\"]")
                info["pointerOnly"] = .array(spec.actions.filter(AriaSDK.Policy.pointerOnlyCommands.contains).map(AnyJSON.string))
            }
            info["candidates"] = .array((providersByContract[name] ?? []).map(AnyJSON.string))
            info["extensions"] = .array(extensions(for: name).map { vm in
                let ext = vm.manifest.extensions[name]!
                return ["id": AnyJSON(vm.manifest.name), "hooks": .array(ext.hooks.map(AnyJSON.string)),
                        "contributions": .array(ext.contributions.map(AnyJSON.string))]
            })
            result[name] = .object(info)
        }
        return result
    }

    func hookedContract(for command: String) -> String? {
        ServiceContract.browser.first { key, spec in
            spec.hooks.contains(command) && extensions(for: key).contains { $0.manifest.extensions[key]?.hooks.contains(command) == true }
        }?.key
    }

    private func extensions(for contract: String) -> [AddonVM] {
        vmsByAddon.values.filter { $0.manifest.extensions[contract] != nil }.sorted { $0.manifest.name < $1.manifest.name }
    }

    /// Setup is staged. Only a complete graph can replace the previous binding.
    func prepareService(_ vm: AddonVM, contracts: [String], generation: UInt64) async throws {
        try checked(generation, browser: nil)
        let manifest = vm.manifest
        var staged = preparing
        for (name, ext) in manifest.extensions {
            try checked(generation, browser: nil)
            guard let target = publicContract(name), ext.matches(target) else {
                throw AddonRuntimeError.invalidManifest("Unknown hook or contribution for \(name).")
            }
            _ = try await vm.call(contract: name, method: "$prepare", args: [.array((ext.hooks + ext.contributions).map(AnyJSON.string))])
        }
        for name in contracts {
            try checked(generation, browser: nil)
            guard let spec = manifest.contracts[name] else { continue }
            let previous = staged[name]
            if let previous, !spec.compatible(with: previous.contract) {
                throw AddonRuntimeError.invalidManifest("Incompatible data or API for \(name).")
            }
            let state = previous?.state ?? spec.initial
            if spec.section == nil { try spec.validate(state) }
            let members = spec.section == nil ? spec.actions + spec.packageQueries + spec.packageActions : ["state"]
            let initial = try await vm.call(contract: name, method: "$prepare",
                args: [.array(members.map(AnyJSON.string)), state, .bool(previous != nil)])
            if spec.section == nil {
                let retained = previous?.state ?? initial
                try spec.validate(retained)
                staged[name] = .init(contract: spec, owner: manifest.providerID, state: retained, metadata: previous?.metadata ?? [:])
            }
        }
        guard reloadGeneration == generation else { throw CancellationError() }
        preparing = staged
    }

    func callDependency(_ manifest: AddonManifest, generation: UInt64, contract: String, method: String, args: [AnyJSON]) async throws -> AnyJSON {
        guard generation == reloadGeneration, !safeMode,
              let range = manifest.requires[contract] ?? manifest.optionalRequires[contract],
              let owner = contractToAddon[contract] else { throw AddonRuntimeError.contractUnavailable(contract) }
        if let spec = publicContract(contract) {
            guard AddonSemver(spec.version)?.satisfies(range) == true else { throw AddonRuntimeError.contractUnavailable(contract) }
            let result = try await request(contract, method, args.first ?? .null, from: .service(manifest))
            guard generation == reloadGeneration else { throw CancellationError() }
            return result
        }
        guard let vm = vmsByAddon[owner], let raw = vm.manifest.provides[contract],
              AddonSemver(raw)?.satisfies(range) == true else { throw AddonRuntimeError.contractUnavailable(contract) }
        let result = try await vm.call(contract: contract, method: method, args: args)
        guard generation == reloadGeneration else { throw CancellationError() }
        return result
    }

    func serviceEvent(_ name: String, event: String, windowID: String? = nil) {
        guard !safeMode, isReady, let spec = publicContract(name) else { return }
        let info: AnyJSON = ["contract": AnyJSON(name), "event": AnyJSON(event), "version": AnyJSON(spec.version),
                             "provider": AnyJSON(activeProviders[name]), "windowId": AnyJSON(windowID)]
        for vm in vmsByAddon.values {
            let m = vm.manifest
            guard m.permissions.contains(.events), spec.section.map({ m.canRead($0) }) ?? true,
                  let range = m.requires[name] ?? m.optionalRequires[name],
                  AddonSemver(spec.version)?.satisfies(range) == true else { continue }
            vm.deliverEvent(name: "service." + name, payload: info)
        }
        NotificationCenter.default.post(name: Self.invalidated, object: name, userInfo: ["change": info])
    }

    private func checked(_ generation: UInt64, browser: BrowserState?) throws {
        guard !Task.isCancelled, generation == reloadGeneration, !safeMode,
              browser == nil || browser?.activeProfileID == profileID else { throw CancellationError() }
    }

    /// A service can reorder a collection. Only a permutation of the same IDs
    /// is accepted. Every value shown to consumers still comes from the host.
    func project(_ name: String, state: AnyJSON) async throws -> AnyJSON {
        guard let field = ServiceContract.browser[name]?.orderedField,
              let owner = contractToAddon[name], owner != ServiceContract.native,
              let vm = vmsByAddon[owner] else { return state }
        let generation = reloadGeneration
        guard let rows = (field.isEmpty ? state : state[field])?.array else { return state }
        let ids = try await vm.call(contract: name, method: "state", args: [.array(rows)], timeoutSeconds: 3)
        try checked(generation, browser: nil)
        let byID = Dictionary(rows.compactMap { row in row["id"].map { ($0, row) } }, uniquingKeysWith: { first, _ in first })
        guard let order = ids.array, order.count == rows.count, byID.count == rows.count, Set(order) == Set(byID.keys) else {
            throw AddonRuntimeError.invalidManifest("Provider \(owner) returned an invalid order for \(name).")
        }
        let ordered = AnyJSON.array(order.compactMap { byID[$0] })
        guard !field.isEmpty, var object = state.object else { return ordered }
        object[field] = ordered
        return .object(object)
    }

    private func nativeSnapshot(_ section: String, in browser: BrowserState, caller: ServiceCaller) -> AnyJSON {
        let state = browser.addonState(isDefaultBrowser: DefaultBrowserController.shared.isDefaultBrowser,
            isDark: NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua, uses: [section])
        let component: String?
        if case .component(let name, _, _, _) = caller { component = name } else { component = nil }
        return state.slice([section], componentName: component)[section] ?? .null
    }

    func request(_ name: String, _ method: String, _ input: AnyJSON, from caller: ServiceCaller,
                 browser: BrowserState? = nil) async throws -> AnyJSON {
        guard !safeMode, let spec = publicContract(name), let owner = contractToAddon[name] else {
            throw AddonRuntimeError.contractUnavailable(name)
        }
        let generation = reloadGeneration
        let denied = AddonRuntimeError.permissionDenied(addon: caller.namespace, permission: name + "." + method)
        if method == "describe" { return publicCapabilities[name] ?? .null }
        guard input.jsonString().utf8.count <= ServiceStorage.maxBytes else { throw denied }
        let writing = method == "setMetadata" || spec.actions.contains(method) || spec.packageActions.contains(method)
        if writing && (!caller.interactive || !isReady) { throw denied }
        if spec.packageQueries.contains(method) || spec.packageActions.contains(method) {
            guard case let .component(component, origin, _, windowID) = caller,
                  let browser, browser.eventWindowID == windowID, browser.activeProfileID == profileID,
                  origin == .userAction || origin == .userKey || origin == .lifecycle,
                  let vm = vmsByAddon[owner],
                  let package = LayoutStore.shared.packageOwners[vm.manifest.fileName],
                  let definition = LayoutStore.shared.definition(for: component),
                  definition.identity == package, definition.services[name] != nil
            else { throw denied }
            let result = try await vm.call(contract: name, method: method, args: [input, caller.description])
            try checked(generation, browser: browser)
            guard result.jsonString().utf8.count <= ServiceStorage.maxBytes else { throw denied }
            return result
        }
        var window = browser
        if let section = spec.section {
            switch caller {
            case .application: throw denied
            case let .component(_, _, uses, windowID):
                guard uses.contains(section), let browser, browser.eventWindowID == windowID else { throw denied }
            case let .service(manifest):
                // VM dependencies can read safe sections. They cannot synthesize
                // a user gesture, read protected controls or act on an internal page.
                guard manifest.canRead(section), !spec.actions.contains(method) else { throw denied }
                window = BrowserWindowCoordinator.shared.browsers.first { $0.activeProfileID == profileID }
            }
            guard window?.activeProfileID == profileID else { throw denied }
            if section == "history", method == "state" { await window?.prepareHistorySnapshot() }
        }
        try checked(generation, browser: window)
        var record = (isReady ? serviceStorage.records[name] : preparing[name]) ??
            ServiceStorage.Record(contract: spec, owner: ServiceContract.native, state: .null)
        if method == "metadata" || method == "setMetadata" {
            guard spec.metadata, let id = input["id"]?.string, !id.isEmpty, id.utf8.count <= 256 else { throw denied }
            var values = record.metadata[caller.namespace] ?? [:]
            if method == "setMetadata" {
                guard !serviceWrites.contains(name), let value = input["value"], value.jsonString().utf8.count <= 16_384 else { throw denied }
                if value == .null { values.removeValue(forKey: id) } else { values[id] = value }
                if values.isEmpty { record.metadata.removeValue(forKey: caller.namespace) }
                else { record.metadata[caller.namespace] = values }
                guard AnyJSON.object(record.metadata.mapValues(AnyJSON.object)).jsonString().utf8.count <= ServiceStorage.maxBytes else { throw denied }
                var next = serviceStorage.records
                if next[name] != record {
                    next[name] = record
                    try serviceStorage.commit(next)
                    serviceEvent(name, event: "changed")
                }
            }
            return values[id] ?? .null
        }

        let state: AnyJSON
        if let section = spec.section, let window {
            state = nativeSnapshot(section, in: window, caller: caller)
        } else {
            state = record.state
        }
        if method == "state" { return try await project(name, state: state) }
        // Another package must never see the calling component's private annotations.
        var shared = state
        if spec.section == "pages", var fields = state.object {
            fields.removeValue(forKey: "metadata")
            shared = .object(fields)
        }
        let context: AnyJSON = ["state": shared, "caller": caller.description]
        if method == "contributions" {
            guard let key = input.string, spec.contributions.contains(key) else { throw denied }
            var items: [AnyJSON] = []
            for vm in extensions(for: name) where vm.manifest.extensions[name]?.contributions.contains(key) == true {
                let item = try await vm.call(contract: name, method: key, args: [.null, context], timeoutSeconds: 3)
                try checked(generation, browser: window)
                items.append(["source": AnyJSON(vm.manifest.name), "value": item])
            }
            return .array(items)
        }
        guard spec.actions.contains(method) else { throw AddonRuntimeError.methodNotFound(contract: name, method: method) }
        guard serviceWrites.insert(name).inserted else {
            throw AddonRuntimeError.executionFailed(addon: owner, message: "A \(name) action is already in progress.")
        }
        defer { if generation == reloadGeneration { serviceWrites.remove(name) } }
        var payload = input
        if spec.hooks.contains(method) {
            for vm in extensions(for: name) where vm.manifest.extensions[name]?.hooks.contains(method) == true {
                payload = try await vm.call(contract: name, method: method, args: [payload, context], timeoutSeconds: 3)
                try checked(generation, browser: window)
            }
        }
        if let section = spec.section, let window {
            guard case let .component(component, origin, uses, _) = caller,
                  AriaSDK.Policy.denialReason(method, origin: origin, callerComponent: component, callerUses: uses) == nil else { throw denied }
            // A bookmark extension can suggest a title, never rewrite the destination.
            if payload != input {
                guard method == "saveBookmark", let url = input["url"]?.string, let title = payload["title"]?.string else { throw denied }
                payload = ["url": AnyJSON(url), "title": AnyJSON(String(title.prefix(1024)))]
            }
            guard window.runAddonCommand(method, payload, from: component, callerUses: uses, defaultBrowser: .shared) else { throw denied }
            try checked(generation, browser: window)
            return try await project(name, state: nativeSnapshot(section, in: window, caller: caller))
        }
        guard let vm = vmsByAddon[owner] else { throw denied }
        let output = try await vm.call(contract: name, method: method, args: [payload, context], timeoutSeconds: 5)
        try checked(generation, browser: nil)
        guard let nextState = output["state"] else { throw AddonRuntimeError.invalidManifest("Missing state from \(name).\(method).") }
        try spec.validate(nextState)
        let event = output["event"]?.string ?? "changed"
        guard event == "changed" || spec.events.contains(event) else { throw AddonRuntimeError.invalidManifest("Undeclared event \(event).") }
        if nextState != record.state {
            record.state = nextState
            var next = serviceStorage.records
            next[name] = record
            try serviceStorage.commit(next)
            serviceEvent(name, event: event)
        }
        return nextState
    }
}
