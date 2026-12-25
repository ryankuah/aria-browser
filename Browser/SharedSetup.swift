import Foundation

/// Portable references and declarative edits only. Never deserialize a runtime state
/// file, executable path, download URL or approval supplied by a setup author.
struct SharedSetup: Codable {
    var schema = 1
    var style: String
    var packages: [String: String]
    var inventory: [String: String]
    var providers: [String: String]
    var layout: LayoutDocument

    static let limit = 2 * 1024 * 1024
    static func read(_ data: Data) throws -> Self {
        guard data.count <= limit else { throw CocoaError(.fileReadTooLarge) }
        return try JSONDecoder().decode(Self.self, from: data)
    }

    enum Problem: LocalizedError {
        case unavailable, customized, ambiguous
        var errorDescription: String? {
            switch self {
            case .unavailable: "The exact packages, layout or providers are unavailable in this catalog."
            case .customized: "This setup uses local, changed or disabled code. Share a setup based on the signed packages and distribute code edits separately."
            case .ambiguous: "Choose a service provider before sharing this setup."
            }
        }
    }

    @MainActor
    static func inventory(_ ids: [String], style: String) throws -> ([String: String], [AddonCatalog.File]) {
        let source = AddonCatalogStore.shared
        guard let catalog = source.catalog else { throw Problem.unavailable }
        let shell = catalog.styles?.first(where: { $0.id == style }).flatMap { catalog.file(named: $0.layout) }
        guard shell != nil || style == LayoutStyle.recovery.id else { throw Problem.unavailable }
        let files = try source.resolvedFiles(for: ids, in: catalog, styleID: style)
        let selected = Set(files.map(\.name))
        let versions = catalog.features.filter { !selected.isDisjoint(with: $0.files) }.map { ($0.id, $0.version) }
        return (Dictionary(uniqueKeysWithValues: versions), files + (shell.map { [$0] } ?? []))
    }

    @MainActor
    func validate() throws -> [AddonCatalog.File] {
        let (versions, files) = try Self.inventory(Array(packages.keys), style: style)
        guard schema == 1, versions == packages, layout.allNodes.count <= 1024,
              Dictionary(uniqueKeysWithValues: files.map { ($0.name, $0.sha256) }) == inventory,
              files.allSatisfy({ file in AddonSemver(file.minAppVersion).map { AddonCatalogStore.appVersion >= $0 } == true })
        else { throw Problem.unavailable }
        try layout.validate()
        for contract in Set(files.flatMap { $0.provides.keys }).union(providers.keys) {
            var choices = files.filter { $0.provides[contract] != nil }.compactMap(\.addonName)
            if ServiceContract.browser[contract] != nil { choices.append(ServiceContract.native) }
            if let name = providers[contract] {
                guard choices.contains(name) else { throw Problem.unavailable }
            } else if choices.count > 1 && !choices.contains(ServiceContract.native) { throw Problem.ambiguous }
        }
        return files
    }

    @MainActor
    static func export(from store: LayoutStore) throws -> Data {
        let state = AddonRuntime.shared.stateFile
        guard let style = store.currentStyleID else { throw Problem.unavailable }
        let (versions, files) = try inventory(store.currentFeatures, style: style)
        let sources = try PackageSource.read(store.addonsURL)
        guard state.disabledAddons.isEmpty, sources.unreadable.isEmpty,
              sources.files.keys.allSatisfy({ AddonCatalogStore.shared.catalog?.owner(of: $0) != nil }),
              files.allSatisfy({ file in
                  guard let code = sources.files[file.name] else { return false }
                  return AddonCatalogStore.sha256(Data(code.utf8)) == file.sha256
              }) else { throw Problem.customized }
        let known = Set(files.flatMap { $0.provides.keys })
        let current = AddonRuntime.shared.activeProviders
        guard AddonRuntime.shared.isReady, known.allSatisfy({ current[$0] != nil }) else { throw Problem.ambiguous }
        let active = current.filter { known.contains($0.key) && $0.value != ServiceContract.native }
        let setup = Self(style: style, packages: versions,
                         inventory: Dictionary(uniqueKeysWithValues: files.map { ($0.name, $0.sha256) }),
                         providers: active, layout: store.document)
        _ = try setup.validate()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(setup)
        guard data.count <= limit else { throw CocoaError(.fileWriteOutOfSpace) }
        return data
    }

    /// The UI has displayed this inventory and obtained fresh consent. Recheck all
    /// bytes immediately before writing to a new, unpublished profile directory.
    @MainActor
    func install(name: String, cache: URL, activate: Bool) async throws -> BrowserProfile {
        let source = AddonCatalogStore.shared
        let files = try validate()
        var staged: [String: Data] = [:]
        for file in files {
            if let data = try? Data(contentsOf: cache.appendingPathComponent(file.name)),
               data.count == file.size, AddonCatalogStore.sha256(data) == file.sha256 { staged[file.name] = data }
        }
        let missing = files.filter { staged[$0.name] == nil }
        if !missing.isEmpty {
            guard let base = source.baseURL else { throw AddonCatalogError.notConfigured }
            for (file, result) in await source.fetch(missing, from: base) { staged[file.name] = try result.get() }
        }
        try Task.checkCancellation()
        guard Set(try validate().map(\.name)) == Set(files.map(\.name)) else { throw Problem.unavailable }
        return try ProfileStore.shared.createProfile(name: name, switchToNew: activate) { folder in
            let directory = folder.appendingPathComponent("Addons", isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            var state = AddonStateFile()
            state.selectedFeatures = packages.keys.sorted()
            state.layoutStyle = style
            for (contract, name) in providers {
                if name == ServiceContract.native { state.preferredProviders[contract] = name; continue }
                guard let file = files.first(where: { $0.addonName == name && $0.provides[contract] != nil }),
                      let package = source.catalog?.owner(of: file.name) else { throw Problem.unavailable }
                state.preferredProviders[contract] = package.id + ":" + name
            }
            for file in files {
                guard let data = staged[file.name], AddonCatalogStore.sha256(data) == file.sha256 else {
                    throw AddonCatalogError.integrity(file.name)
                }
                try data.write(to: directory.appendingPathComponent(file.name))
                state.catalogInstalls[file.name] = .init(file)
            }
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(state).write(to: folder.appendingPathComponent(AddonStateFile.fileName))
            try encoder.encode(layout).write(to: folder.appendingPathComponent("ui-config.json"))
        }
    }
}
