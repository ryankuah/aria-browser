import AppKit
import CryptoKit
import Foundation

/// The signed list of features and add-on files Aria can download, generated from the repository's
/// `Addons/` folder by `scripts/addon-catalog.mjs`.
struct AddonCatalog: Codable, Equatable, Sendable {
    static let supportedSchema = 3

    struct System: Codable, Equatable, Identifiable, Sendable {
        var id: String
        var title: String
        var icon: String
        var summary: String
        var starter: [String]?
    }

    var systems: [System]

    /// A package offered as a choice or included automatically with a catalog layout.
    struct Feature: Codable, Equatable, Identifiable, Sendable {
        var id: String
        var title: String
        var icon: String
        var summary: String
        var files: [String]
        var version: String
        var dependencies: [String]
        var recommended: Bool?
        var requiredForSetup: Bool?
        var system: String?
        var splitFrom: String?
        var splitAt: String?
        var providerFor: String?
        var usage: [Usage]?

        struct Usage: Codable, Equatable, Sendable {
            var text: String
            var keys: [String]?
            var icon: String?
            var when: String?
        }

        func usage(for selection: Set<String>) -> [Usage] {
            (usage ?? []).filter { $0.when.map(selection.contains) ?? true }
        }
    }

    /// One downloadable add-on or component file.
    struct File: Codable, Equatable, Identifiable, Sendable {
        var name: String
        var kind: String
        var addonName: String?
        var title: String
        var version: String
        var sha256: String
        var size: Int
        var minAppVersion: String
        var provides: [String: String]
        var requires: [String: String]
        var optionalRequires: [String: String]
        var permissions: [String]

        var id: String { name }
    }

    var schema: Int
    var features: [Feature]
    var files: [File]
    var styles: [LayoutStyle]?

    /// Blank recovery and local shells are independent of catalog defaults.
    func requiredFeatureIDs(for styleID: String?) -> Set<String> {
        guard let styleID, styles?.contains(where: { $0.id == styleID }) == true else { return [] }
        return Set(features.filter { $0.requiredForSetup == true }.map(\.id))
    }

    /// Catalog presets share the same editable defaults. Scratch and local shells start empty.
    func starterFeatureIDs(for styleID: String) -> Set<String> {
        guard styles?.contains(where: { $0.id == styleID }) == true else { return [] }
        return Set(features.filter { $0.system != nil && $0.recommended == true }.map(\.id))
    }

    func resolve(_ requested: [String]) throws -> [Feature] {
        var active = Set<String>(), done = Set<String>(), result: [Feature] = []
        func include(_ id: String) throws {
            if done.contains(id) { return }
            guard active.insert(id).inserted, let package = feature(id) else {
                throw AddonCatalogError.invalidName("Missing or cyclic dependency \(id)")
            }
            for dependency in package.dependencies { try include(dependency) }
            active.remove(id)
            done.insert(id)
            result.append(package)
        }
        for id in requested { try include(id) }
        return result
    }

    func file(named name: String) -> File? { files.first { $0.name == name } }
    func feature(_ id: String) -> Feature? { features.first { $0.id == id } }
}

enum AddonCatalogError: LocalizedError, Sendable {
    case notConfigured
    case badSignature
    case unsupportedSchema(Int)
    case http(Int, String)
    case integrity(String)
    case invalidName(String)
    case incompatible(String, String)

    var errorDescription: String? {
        switch self {
        case .notConfigured: "This copy of Aria has no add-on catalog configured."
        case .badSignature: "The add-on catalog’s signature didn’t match, so Aria ignored it."
        case .unsupportedSchema(let schema): "The add-on catalog uses format \(schema). Update Aria to read it."
        case .http(let status, let name): "Downloading \(name) failed (HTTP \(status))."
        case .integrity(let name): "\(name) didn’t match the catalog’s checksum, so it wasn’t installed. The catalog may be mid-update; try again in a few minutes."
        case .invalidName(let name): "The catalog lists an invalid file name (\(name))."
        case .incompatible(let name, let version): "\(name) needs Aria \(version) or later."
        }
    }
}

/// Where a catalog file stands in the active profile's `Addons/` folder.
enum AddonCatalogFileStatus: Equatable, Sendable {
    case notInstalled
    case installed
    /// Unchanged since it was installed, and the catalog has a newer copy.
    case updateAvailable
    /// Differs from both the catalog and what was installed: someone edited it.
    case customized
    case incompatible(String)
}

/// Loads, verifies and installs from the add-on catalog. Aria never installs or updates catalog files
/// on its own: every download here starts from a choice in setup or Settings → Add-ons.
@MainActor
final class AddonCatalogStore: ObservableObject {
    static let shared = AddonCatalogStore()

    @Published private(set) var catalog: AddonCatalog?
    /// Whether `catalog` came from the network rather than the snapshot bundled with the app.
    @Published private(set) var isLive = false
    @Published private(set) var isRefreshing = false
    @Published private(set) var lastError: String?
    @Published private(set) var lastChecked: Date?
    @Published private(set) var installing: Set<String> = []
    /// How many overlapping installs are downloading each file.
    private var installCounts: [String: Int] = [:]
    /// SHA-256 of each `.js` file in the scanned `Addons/` folder, by file name.
    @Published private(set) var localHashes: [String: String] = [:]

    let baseURL: URL?
    private let publicKey: Curve25519.Signing.PublicKey?
    private let snapshotURL: URL?

    nonisolated static let maxFileSize = 4 * 1024 * 1024
    private static let fileNamePattern = #"\A[A-Za-z0-9_-]+\.js\z"#

    static var appVersion: AddonSemver {
        let raw = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.0.0"
        return AddonSemver(raw) ?? AddonSemver(major: 0)
    }

    init(bundle: Bundle = .main) {
        // A file:// catalog is only for local testing, so only the environment override may use one.
        let override = ProcessInfo.processInfo.environment["ARIA_ADDON_CATALOG_URL"]
        let configured = override ?? bundle.object(forInfoDictionaryKey: "AriaAddonCatalogURL") as? String
        baseURL = configured.flatMap { raw in
            let withSlash = raw.hasSuffix("/") ? raw : raw + "/"
            guard let url = URL(string: withSlash), url.scheme == "https" || (override != nil && url.isFileURL) else { return nil }
            return url
        }
        publicKey = (bundle.object(forInfoDictionaryKey: "AriaAddonCatalogPublicKey") as? String)
            .flatMap { Data(base64Encoded: $0) }
            .flatMap { try? Curve25519.Signing.PublicKey(rawRepresentation: $0) }
        let defaults = bundle.url(forResource: "PanelDefaults", withExtension: nil)
        snapshotURL = defaults?.appendingPathComponent("catalog-snapshot.json")
        loadSnapshot()
    }

    // MARK: Loading

    private func loadSnapshot() {
        guard let snapshotURL,
              let data = try? Data(contentsOf: snapshotURL),
              let signature = try? Data(contentsOf: snapshotURL.appendingPathExtension("sig")) else { return }
        do {
            catalog = try verifiedCatalog(data: data, signature: signature)
        } catch {
            lastError = error.localizedDescription
        }
    }

    /// Fetches the latest signed catalog. Keeps the current one if the network or signature fails.
    func refresh() async {
        guard !isRefreshing else { return }
        guard let baseURL else {
            lastError = AddonCatalogError.notConfigured.localizedDescription
            return
        }
        isRefreshing = true
        defer { isRefreshing = false }
        do {
            async let data = Self.download(baseURL.appendingPathComponent("catalog.json"), name: "catalog.json")
            async let signature = Self.download(baseURL.appendingPathComponent("catalog.json.sig"), name: "catalog.json.sig")
            catalog = try verifiedCatalog(data: try await data, signature: try await signature)
            isLive = true
            lastError = nil
        } catch {
            lastError = error.localizedDescription
        }
        lastChecked = Date()
    }

    /// Refreshes unless the catalog was fetched from the network in the last few minutes.
    func refreshIfStale() async {
        if isLive, let lastChecked, Date().timeIntervalSince(lastChecked) < 300 { return }
        await refresh()
    }

    private func verifiedCatalog(data: Data, signature: Data) throws -> AddonCatalog {
        guard let publicKey else { throw AddonCatalogError.notConfigured }
        let text = String(decoding: signature, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard let raw = Data(base64Encoded: text), publicKey.isValidSignature(raw, for: data) else {
            throw AddonCatalogError.badSignature
        }
        struct SchemaProbe: Decodable { var schema: Int }
        let schema = try JSONDecoder().decode(SchemaProbe.self, from: data).schema
        guard schema == AddonCatalog.supportedSchema else { throw AddonCatalogError.unsupportedSchema(schema) }
        let decoded = try JSONDecoder().decode(AddonCatalog.self, from: data)
        for file in decoded.files where file.name.range(of: Self.fileNamePattern, options: .regularExpression) == nil {
            throw AddonCatalogError.invalidName(file.name)
        }
        let packages = decoded.features
        let owners = packages.flatMap(\.files) + (decoded.styles ?? []).map(\.layout)
        guard Set(packages.map(\.id)).count == packages.count,
              Set(owners).count == owners.count, Set(owners) == Set(decoded.files.map(\.name)),
              owners.count == decoded.files.count, packages.allSatisfy({
                !$0.files.isEmpty && AddonSemver($0.version) != nil &&
                $0.id.range(of: #"^[a-zA-Z][a-zA-Z0-9.-]*$"#, options: .regularExpression) != nil
              }) else { throw AddonCatalogError.invalidName("Invalid package inventory") }
        let systems = Set(decoded.systems.map(\.id))
        guard systems.count == decoded.systems.count, packages.allSatisfy({ feature in
            feature.system.map { systems.contains($0) && feature.requiredForSetup != true } ?? true
        }) else { throw AddonCatalogError.invalidName("Invalid feature systems") }
        _ = try decoded.resolve(packages.map(\.id))
        var ids = Set<String>()
        for style in decoded.styles ?? [] {
            guard style.id != LayoutStyle.recovery.id, ids.insert(style.id).inserted,
                  decoded.file(named: style.layout)?.kind == "component" else {
                throw AddonCatalogError.invalidName(style.layout)
            }
        }
        return decoded
    }

    private nonisolated static func download(_ url: URL, name: String) async throws -> Data {
        if url.isFileURL {
            let data = try Data(contentsOf: url)
            guard data.count <= maxFileSize else { throw AddonCatalogError.integrity(name) }
            return data
        }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        request.setValue("Aria", forHTTPHeaderField: "User-Agent")
        let session = URLSession(configuration: .ephemeral, delegate: HTTPSOnlyRedirects(), delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let (data, response) = try await session.data(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw AddonCatalogError.http(http.statusCode, name)
        }
        guard data.count <= maxFileSize else { throw AddonCatalogError.integrity(name) }
        return data
    }

    // MARK: Resolving

    /// The files the features need, plus any catalog files that provide contracts they require.
    func packageIDs(for selection: [String]) -> [String] {
        let members = Set(files(for: selection).map(\.name))
        return catalog?.features.filter { !members.isDisjoint(with: $0.files) }.map(\.id) ?? []
    }

    func files(for featureIDs: [String]) -> [AddonCatalog.File] {
        guard let catalog else { return [] }
        return (try? resolvedFiles(for: featureIDs, in: catalog)) ?? []
    }

    func resolvedFiles(for ids: [String], in catalog: AddonCatalog, styleID: String? = nil) throws -> [AddonCatalog.File] {
        var packages = try catalog.resolve(ids + catalog.requiredFeatureIDs(for: styleID).sorted())
        var index = 0
        while index < packages.count {
            let package = packages[index]
            for file in package.files.compactMap(catalog.file(named:)) {
                for (name, range) in file.requires.sorted(by: { $0.key < $1.key }) {
                    if let native = ServiceContract.browser[name], AddonSemver(native.version)?.satisfies(range) == true { continue }
                    let candidates = catalog.files.filter { entry in
                        guard let raw = entry.provides[name] else { return false }
                        return AddonSemver(raw)?.satisfies(range) == true
                    }
                    if candidates.contains(where: { candidate in packages.contains { $0.files.contains(candidate.name) } }) { continue }
                    guard candidates.count == 1, let provider = catalog.features.first(where: { $0.files.contains(candidates[0].name) }) else {
                        throw AddonCatalogError.invalidName("Choose a provider for \(name) \(range)")
                    }
                    packages = try catalog.resolve(packages.map(\.id) + [provider.id])
                }
            }
            index += 1
        }
        return packages.flatMap(\.files).compactMap(catalog.file(named:))
    }

    // MARK: Status

    /// Re-reads the hashes of the `.js` files in `directory`.
    func rescan(_ directory: URL) {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path))?.filter { $0.hasSuffix(".js") } ?? []
        var hashes: [String: String] = [:]
        for name in names {
            if let data = try? Data(contentsOf: directory.appendingPathComponent(name)) { hashes[name] = Self.sha256(data) }
        }
        if hashes != localHashes { localHashes = hashes }
    }

    func status(of file: AddonCatalog.File, state: AddonStateFile) -> AddonCatalogFileStatus {
        let compatible = AddonSemver(file.minAppVersion).map { Self.appVersion >= $0 } ?? false
        guard let local = localHashes[file.name] else {
            return compatible ? .notInstalled : .incompatible(file.minAppVersion)
        }
        if local == file.sha256 { return .installed }
        if let installed = state.catalogInstalls[file.name], installed.sha256 == local {
            return compatible ? .updateAvailable : .incompatible(file.minAppVersion)
        }
        return .customized
    }

    // MARK: Installing

    /// Downloads and verifies each file, then writes it into `directory`. A file that's already there is
    /// kept as it is unless `replacingExisting` is true, so setup never overwrites someone's edits.
    /// Returns the files that couldn't be installed, with why.
    @discardableResult
    func install(_ files: [AddonCatalog.File], into directory: URL, replacingExisting: Bool = false) async -> [String: String] {
        guard !files.isEmpty else { return [:] }
        guard let baseURL else {
            return Dictionary(uniqueKeysWithValues: files.map { ($0.name, AddonCatalogError.notConfigured.localizedDescription) })
        }
        let fm = FileManager.default
        try? fm.createDirectory(at: directory, withIntermediateDirectories: true)
        let runtime = AddonRuntime.shared
        let profile = directory.deletingLastPathComponent()
        guard runtime.isActiveProfile(profile), files.allSatisfy({ catalog?.file(named: $0.name) == $0 }) else {
            return ["catalog": "The active profile or catalog has changed."]
        }
        func digest(_ file: AddonCatalog.File) -> String? {
            (try? Data(contentsOf: directory.appendingPathComponent(file.name))).map(Self.sha256)
        }
        let starting = Dictionary(uniqueKeysWithValues: files.map { ($0.name, digest($0) ?? "") })
        let wanted = files.filter { file in
            replacingExisting || !fm.fileExists(atPath: directory.appendingPathComponent(file.name).path)
        }
        if replacingExisting {
            let changes = wanted.compactMap { file -> String? in
                let previous = runtime.stateFile.catalogInstalls[file.name]
                let added = previous?.additions(for: file) ?? file.permissions
                return added.isEmpty ? nil : file.title + " — " + added.joined(separator: ", ")
            }
            if !changes.isEmpty {
                let prompt = NSAlert()
                prompt.messageText = "Allow new package access?"
                prompt.informativeText = changes.joined(separator: "\n")
                prompt.addButton(withTitle: "Cancel")
                prompt.addButton(withTitle: "Allow and Update")
                guard prompt.runModal() == .alertSecondButtonReturn else { return ["permissions": "Update cancelled."] }
            }
        }
        beginInstalling(wanted.map(\.name))
        defer { endInstalling(wanted.map(\.name)) }

        let results = await fetch(wanted, from: baseURL)
        let failed = results.compactMap { file, result -> (String, String)? in
            if case .failure(let error) = result { return (file.name, error.localizedDescription) }
            return nil
        }
        if !failed.isEmpty { return Dictionary(uniqueKeysWithValues: failed) }
        guard runtime.isActiveProfile(profile), files.allSatisfy({ catalog?.file(named: $0.name) == $0 }) else {
            return ["profile": "The profile or catalog changed during installation."]
        }
        // No suspension between the first rename and publishing the new grants.
        // Keep unrelated files in place and roll back the complete batch on failure.
        let stage = profile.appendingPathComponent(".install-" + UUID().uuidString, isDirectory: true)
        let backup = stage.appendingPathComponent("previous", isDirectory: true)
        var written: [String] = []
        var backedUp: [String] = []
        do {
            try fm.createDirectory(at: backup, withIntermediateDirectories: true)
            for (file, result) in results {
                try result.get().write(to: stage.appendingPathComponent(file.name))
            }
            for file in wanted {
                let target = directory.appendingPathComponent(file.name)
                guard (digest(file) ?? "") == starting[file.name] else { throw AddonCatalogError.integrity(file.name) }
                if fm.fileExists(atPath: target.path) {
                    let attrs = try target.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                    guard replacingExisting, attrs.isRegularFile == true, attrs.isSymbolicLink != true else {
                        throw AddonCatalogError.invalidName(file.name)
                    }
                    try fm.moveItem(at: target, to: backup.appendingPathComponent(file.name))
                    backedUp.append(file.name)
                }
                try fm.moveItem(at: stage.appendingPathComponent(file.name), to: target)
                written.append(file.name)
            }
            var verified: [String: AddonCatalogInstall] = [:]
            for file in files where digest(file) == file.sha256 {
                if runtime.stateFile.catalogInstalls[file.name]?.sha256 != file.sha256 {
                    verified[file.name] = .init(file)
                }
            }
            try runtime.recordInstall(verified)
            try? fm.removeItem(at: stage)
            rescan(directory)
            return [:]
        } catch {
            let problem = error.localizedDescription
            do {
                for name in written { try fm.removeItem(at: directory.appendingPathComponent(name)) }
                for name in backedUp {
                    try fm.moveItem(at: backup.appendingPathComponent(name), to: directory.appendingPathComponent(name))
                }
                try? fm.removeItem(at: stage)
            } catch {
                return ["install": problem + " Recover the previous files from " + backup.path]
            }
            return ["install": problem]
        }
    }

    func fetch(_ wanted: [AddonCatalog.File], from baseURL: URL) async -> [(AddonCatalog.File, Result<Data, Error>)] {
        let appVersion = Self.appVersion
        return await withTaskGroup(of: (AddonCatalog.File, Result<Data, Error>).self) { group in
            for file in wanted {
                group.addTask {
                    do {
                        guard let minimum = AddonSemver(file.minAppVersion), appVersion >= minimum else {
                            throw AddonCatalogError.incompatible(file.name, file.minAppVersion)
                        }
                        let data = try await Self.download(baseURL.appendingPathComponent(file.name), name: file.name)
                        guard data.count == file.size, Self.sha256(data) == file.sha256 else {
                            throw AddonCatalogError.integrity(file.name)
                        }
                        return (file, .success(data))
                    } catch {
                        return (file, .failure(error))
                    }
                }
            }
            var collected: [(AddonCatalog.File, Result<Data, Error>)] = []
            for await result in group { collected.append(result) }
            return collected
        }
    }

    private func beginInstalling(_ names: [String]) {
        for name in names { installCounts[name, default: 0] += 1 }
        installing = Set(installCounts.keys)
    }

    private func endInstalling(_ names: [String]) {
        for name in names {
            let count = (installCounts[name] ?? 1) - 1
            installCounts[name] = count > 0 ? count : nil
        }
        installing = Set(installCounts.keys)
    }

    // MARK: Helpers

    nonisolated static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

}

/// Follows a redirect only to another HTTPS URL, so a download can't be downgraded to plain HTTP.
private final class HTTPSOnlyRedirects: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? {
        request.url?.scheme == "https" ? request : nil
    }
}

/// Setup works on a draft. Only the final layout action can change a profile.
struct SetupSelection {
    private let catalog: AddonCatalog?
    private var saved: [String: Set<String>] = [:]
    private var initialProviders: [String: String] = [:]
    private var original: Set<String> = []
    var enabled: Set<String> { Set(visibleChoices.compactMap(\.system)) }
    private(set) var selected: Set<String> = []

    init(catalog: AddonCatalog?, initial: Set<String> = [], providers: [String: String] = [:]) {
        self.catalog = catalog
        guard let catalog else { return }
        initialProviders = providers
        include(initial.intersection(catalog.features.map(\.id)))
        // A provider may be installed without being the one serving this profile.
        for feature in catalog.features {
            if let (contract, id) = provider(feature), providers[contract] != id { selected.remove(feature.id) }
        }
        original = selected
    }

    private func provider(_ feature: AddonCatalog.Feature) -> (String, String)? {
        guard let catalog, let contract = feature.providerFor,
              let file = feature.files.compactMap(catalog.file(named:)).first(where: { $0.provides[contract] != nil }),
              let name = file.addonName, let owner = catalog.owner(of: file.name) else { return nil }
        return (contract, owner.id + ":" + name)
    }

    var providerChanges: [String: String] {
        var changes: [String: String] = [:]
        for feature in features where original.contains(feature.id) != selected.contains(feature.id) {
            guard let (contract, id) = provider(feature) else { continue }
            if selected.contains(feature.id) { changes[contract] = id }
            else if initialProviders[contract] == id && changes[contract] == nil { changes[contract] = ServiceContract.native }
        }
        return changes
    }

    var systems: [AddonCatalog.System] { catalog?.systems ?? [] }
    var features: [AddonCatalog.Feature] { catalog?.features ?? [] }
    private var visibleChoices: [AddonCatalog.Feature] { features.filter { $0.system != nil && selected.contains($0.id) } }

    func members(_ system: AddonCatalog.System) -> [AddonCatalog.Feature] {
        features.filter { $0.system == system.id }
    }

    func dependents(of ids: Set<String>) -> Set<String> {
        var removed = ids
        for feature in ((try? catalog?.resolve(Array(selected))) ?? []) where !removed.isDisjoint(with: feature.dependencies) {
            removed.insert(feature.id)
        }
        return removed.subtracting(ids)
    }

    private mutating func include(_ ids: Set<String>) {
        let resolved = (try? catalog?.resolve(Array(ids))) ?? []
        selected.formUnion(resolved.map(\.id))
    }

    private mutating func remove(_ ids: Set<String>) {
        let removed = ids.union(dependents(of: ids))
        // Recompute hidden dependencies from the choices that remain. Presets
        // add their own required packages when applied, scratch does not.
        let remaining = Set(visibleChoices.map(\.id)).subtracting(removed)
        selected.removeAll()
        include(remaining)
    }

    mutating func toggle(_ system: AddonCatalog.System) {
        let group = members(system)
        if enabled.contains(system.id) {
            let active = selected.intersection(group.map(\.id))
            if !active.isEmpty { saved[system.id] = active }
            remove(active)
        } else {
            let defaults = system.starter ?? group.filter { $0.recommended == true }.map(\.id)
            include(saved[system.id] ?? Set(defaults))
        }
    }

    mutating func toggle(_ feature: AddonCatalog.Feature) {
        if selected.contains(feature.id) {
            remove([feature.id])
        } else {
            include([feature.id])
        }
    }
}
