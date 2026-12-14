import CryptoKit
import Foundation

/// The signed list of features and add-on files Aria can download, generated from the repository's
/// `Addons/` folder by `scripts/addon-catalog.mjs`.
struct AddonCatalog: Codable, Equatable, Sendable {
    static let supportedSchema = 2

    /// Something a person chooses in setup, made of one or more add-on files.
    struct Feature: Codable, Equatable, Identifiable, Sendable {
        var id: String
        var title: String
        var icon: String
        var summary: String
        var files: [String]
        var recommended: Bool?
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
    func files(for featureIDs: [String]) -> [AddonCatalog.File] {
        guard let catalog else { return [] }
        var names: [String] = []
        for id in featureIDs {
            for file in catalog.feature(id)?.files ?? [] where !names.contains(file) { names.append(file) }
        }
        var index = 0
        while index < names.count {
            if let file = catalog.file(named: names[index]) {
                let provided = Set(names.compactMap(catalog.file(named:)).flatMap(\.provides.keys))
                for contract in file.requires.keys.sorted() where !provided.contains(contract) && ServiceContract.browser[contract] == nil {
                    if let provider = catalog.files.first(where: { $0.provides[contract] != nil }), !names.contains(provider.name) {
                        names.append(provider.name)
                    }
                }
            }
            index += 1
        }
        return names.compactMap(catalog.file(named:))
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

    /// A feature is installed when every file it lists is in the folder.
    func isInstalled(_ feature: AddonCatalog.Feature) -> Bool {
        feature.files.allSatisfy { localHashes[$0] != nil }
    }

    /// Features whose files are all present in `directory`. Reads the folder directly rather than
    /// through `localHashes`, so it's safe to call while a view is being built.
    func installedFeatureIDs(in directory: URL) -> [String] {
        let fm = FileManager.default
        return catalog?.features.filter { feature in
            feature.files.allSatisfy { fm.fileExists(atPath: directory.appendingPathComponent($0).path) }
        }.map(\.id) ?? []
    }

    // MARK: Installing

    /// Downloads and verifies each file, then writes it into `directory`. A file that's already there is
    /// kept as it is unless `replacingExisting` is true, so setup never overwrites someone's edits.
    /// Returns the files that couldn't be installed, with why.
    @discardableResult
    func install(_ files: [AddonCatalog.File], into directory: URL, replacingExisting: Bool = false) async -> [String: String] {
        guard let baseURL else {
            return Dictionary(uniqueKeysWithValues: files.map { ($0.name, AddonCatalogError.notConfigured.localizedDescription) })
        }
        let fm = FileManager.default
        try? fm.createDirectory(at: directory, withIntermediateDirectories: true)
        let appVersion = Self.appVersion
        let wanted = files.filter { replacingExisting || !fm.fileExists(atPath: directory.appendingPathComponent($0.name).path) }
        beginInstalling(wanted.map(\.name))
        defer { endInstalling(wanted.map(\.name)) }

        let results = await withTaskGroup(of: (AddonCatalog.File, Result<Data, Error>).self) { group in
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

        var failures: [String: String] = [:]
        var installed: [String: AddonCatalogInstall] = [:]
        for (file, result) in results {
            switch result {
            case .success(let data):
                do {
                    try data.write(to: directory.appendingPathComponent(file.name), options: .atomic)
                    installed[file.name] = AddonCatalogInstall(sha256: file.sha256, version: file.version, installedAt: Date())
                } catch {
                    failures[file.name] = error.localizedDescription
                }
            case .failure(let error):
                failures[file.name] = error.localizedDescription
            }
        }
        // Files that were already present and match the catalog count as installed from it.
        for file in files where installed[file.name] == nil && failures[file.name] == nil {
            if let data = try? Data(contentsOf: directory.appendingPathComponent(file.name)), Self.sha256(data) == file.sha256 {
                installed[file.name] = AddonCatalogInstall(sha256: file.sha256, version: file.version, installedAt: Date())
            }
        }
        // The profile may have changed while downloading; its state isn't this folder's to record.
        if AddonRuntime.shared.isActiveProfile(directory.deletingLastPathComponent()) {
            AddonRuntime.shared.updateState { state in
                state.catalogInstalls.merge(installed) { _, new in new }
                state.pendingCatalogFiles.removeAll { installed[$0] != nil }
            }
            rescan(directory)
        }
        return failures
    }

    /// Retries files setup couldn't download. Runs only for files the person already chose.
    func installPending(into directory: URL) async -> [String: String] {
        let pending = AddonRuntime.shared.stateFile.pendingCatalogFiles
        guard !pending.isEmpty else { return [:] }
        await refreshIfStale()
        guard let catalog else {
            return Dictionary(uniqueKeysWithValues: pending.map { ($0, lastError ?? "The add-on catalog isn’t available.") })
        }
        let files = pending.compactMap { catalog.file(named: $0) }
        let failures = await install(files, into: directory)
        guard AddonRuntime.shared.isActiveProfile(directory.deletingLastPathComponent()) else { return failures }
        // Only settle the names this retry started with: ones now in the folder, or that the catalog no
        // longer has. Names added meanwhile, and ones that failed again, stay.
        let dropped = Set(pending.filter { name in
            catalog.file(named: name) == nil || (failures[name] == nil
                && FileManager.default.fileExists(atPath: directory.appendingPathComponent(name).path))
        })
        AddonRuntime.shared.updateState { state in
            state.pendingCatalogFiles.removeAll { dropped.contains($0) }
        }
        return failures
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

    /// SHA-256 of every version of each file earlier versions of Aria shipped inside the app, so an
    /// unedited copy in an upgraded profile can be recognised.
    static let previouslyBundled: [String: Set<String>] = [
        "Button.js": [
            "42f41e9678c3c9611980bb4d87bd8e45e6719f954755c4de46fba6c74d5432e0",
            "9dea70a35d2814a0631f19947844cc84ccc1b06d4802f4d6702e6dbfc109081b",
            "a314a72b0b65c98f570f11363b0cb3bbbb823ee2825bd248670f2ce8edcc2f51",
        ],
        "Console.js": [
            "1f7d924435791041d47a44166186941d908c1506fbed7d9d7f21d37cb6286a4a",
            "604dffbe29ba578921f5bd77e54e443e8fcceb7d3b8ffaa2da671128c85e0bc0",
            "84b3a86169e367170fcce42fd4859a2320b520f8b247625c6d6bc985ef0cd86b",
            "91dc17782a229ccb2db6e6f16904b6cb3807c622f75c9d80f9877696a683d9ea",
            "a1a97ae9aba671b3262034d18dd702b23088ef6d0095bbe08229cc50d407d220",
            "c3e6f3b2f8be484f8d7a55b046665b96df06193233d4e1d504dd9636590548b1",
            "d1c801df6ae44230ab9a0bada1f210602338d828282811f4fbed3948f6af4918",
        ],
        "Divider.js": [
            "17e1101f67a06f12db828696b6f0862605d1b73c0dde9e2ac58a26e412082f5e",
        ],
        "Field.js": [
            "8a47b9930f8c24df3172fd8f84de19a67c6e322bcd0611db1b9fd59ac9f667fd",
            "9def8bd67e420abdea81dfda0265572df1b36a8a8f38b557e7527aba1cd49901",
            "a742085fe5db80fcebf65dda88a9f519309b0818c1fc72a72ae219e5c0ccc9b3",
            "bf716372eb43bc29f365e24c491a6c7d9362e1c6e2382970b3d5f6eb436fc4aa",
            "c6c727f85e4e7ceb403421ef27759c6cbfaa993f7c2737305eadd1d2341dc265",
        ],
        "HistoryPage.js": [
            "29db2868a2d47e2ab438c3003204da86df8d5af203ebfb0231067455a906db36",
            "7f1622d6762dd1b145ccd4f64670ccc93042f01eeca810e03417a634e94c36d7",
            "85bf43828590af0b9da276a99f375d0c4cb1dcca75855749a98932d639829502",
            "9d4b9dc213ad47b48df0c4f62c9c751c6d19a0ee615421ba59a8a3ed0b7fc77b",
            "c289bd11920b73d949d971847fec6bbefa17782f87cda8fee179e743d789db19",
        ],
        "PageAccent.js": [
            "a9d7611d5d552bf43fbb603792405e74088fcc45524dc5119aa5f1ae50be22d1",
            "a9f9900affdf8b89228d25dcd3899323e02797d8604344e627e72f2b0c5b9eb6",
            "d9f8d1aba4b81995735b3b5f2c05815d7108566873479a926e8bff54bed2f53d",
        ],
        "PageFailure.js": [
            "4976c015f637e461f6769294e01b905820d67c3a82ad492c18e8ff9f71af4b30",
            "4bf774a3da417c4384659ef2c227a5710f9cf1af22052ae9e58168527fe99022",
            "50059502cc1f797a628fc7aad7313fed34f34bd88bcb994eb4115c967d760531",
            "c1c3b662a8d5347b62b6905060e852a306a5f19e70e0a8d90f206164f1712baa",
        ],
        "PasswordManager.js": [
            "2206f3350dfca9cc998e8b199c7ebfb4615523532087ed548515d74777b71bec",
            "76976bdfad51e442254523ec2f90184ba1b173e99349f9451dc1baa579ad706b",
            "96e1e6a4f5e268325714af603e497ccf26a02c35035056112cce6dd5023ef779",
            "a48355dfd4fd254c5dfcf08e64a146c265b5296b8b3b80758c871d27ee490b9b",
            "b84fb630de5d5ac191b715453952104db0c53fcbf510b2e9607708475a7aabb5",
            "baa6b75e0a832996669c1cbd6480dbf02c3fe918797d2d31b4efc3c6331ac6ad",
            "f60bf0435b2cef6c8df70ce1d37682085cf8d5d9a17c15a311beb66754959098",
            "f9788224f2b6bfb7f1d46be90ad9cd768438c27780a53a5c68f1e8d042a1d9c9",
        ],
        "Picker.js": [
            "0b0cd24384235380cdd6ccb1f4987548b4d48868e3dacd9343d846997cbf025d",
            "dbb0f61845828f40ebd0a1356b01fef295f07c5582aed300c9de219a69d80e6b",
        ],
        "Suggestions.js": [
            "3a6dda49801636776c1ef89423a8dbbe897c03a93d83ddfa544d545e98c36edd",
            "3fa1074220a8be825ddbd12c130d9919f0366a28a9e25fc6573b684ceb5e2cf4",
            "4c00616ac5b8463b0ec4d57dd93e2d5541e1b741126d35d213a8891d58ba6214",
            "7410d1e39bf40e20b936905fb5404540970f43b8e88d7b9aa7de73b0e3ab5f16",
            "dbbc3cf7aa004156947a57dca449b82ca0b5bb9c95d7f9dca1080aa38c9e151d",
        ],
        "Text.js": [
            "8daa5eb28debc2f038fd3121021fa17eed46f9e427c5f1b5ad9470bf64a1e7c6",
            "95d5a714663c83fe2f9e36bf98b595e9c9b27c066ac616537a1db3e54ae3fc4a",
            "d8e221b04d4d104ba5b181f6261cf13021b6ccd1e96e679299f2ac53dbded435",
        ],
    ]
}

/// Follows a redirect only to another HTTPS URL, so a download can't be downgraded to plain HTTP.
private final class HTTPSOnlyRedirects: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? {
        request.url?.scheme == "https" ? request : nil
    }
}
