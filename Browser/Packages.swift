import Foundation

/// The unit of approval and distribution. A signed feature, local manifest and
/// single-file package are normalized before evaluating any JavaScript.
struct PackageIdentity: Hashable, Codable, Sendable {
    let id: String
    let version: String
    let title: String
}

struct PackageSource: Equatable, Sendable {
    var files: [String: String] = [:]
    var unreadable: [String] = []
    var owners: [String: PackageIdentity] = [:]

    private struct Manifest: Decodable {
        let schema: Int
        let id: String
        let version: String
        let title: String
        let files: [String]
    }

    static func read(_ folder: URL) throws -> Self {
        guard FileManager.default.fileExists(atPath: folder.path) else { return Self() }
        let urls = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
                                                               options: [.skipsHiddenFiles])
        var output = Self(), ids = Set<String>()
        func read(_ url: URL, root: URL) throws -> Data {
            let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            guard values.isRegularFile == true, (values.fileSize ?? .max) <= 4 * 1024 * 1024,
                  url.resolvingSymlinksInPath().path.hasPrefix(root.resolvingSymlinksInPath().path + "/") else {
                throw CocoaError(.fileReadNoPermission)
            }
            return try Data(contentsOf: url)
        }
        for file in urls.sorted(by: { $0.path < $1.path }) {
            let name = file.lastPathComponent
            do {
                guard try file.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true else {
                    throw CocoaError(.fileReadNoPermission)
                }
                if file.pathExtension == "js" {
                    let data = try read(file, root: folder)
                    guard let code = String(data: data, encoding: .utf8) else { throw CocoaError(.fileReadInapplicableStringEncoding) }
                    output.files[name] = code
                    continue
                }
                let manifest = file.appendingPathComponent("manifest.json")
                guard FileManager.default.fileExists(atPath: manifest.path) else { continue }
                let spec = try JSONDecoder().decode(Manifest.self, from: read(manifest, root: file))
                guard spec.schema == 3, !spec.title.isEmpty, !spec.files.isEmpty, Set(spec.files).count == spec.files.count,
                      spec.id.range(of: #"^[A-Za-z][A-Za-z0-9.-]*$"#, options: .regularExpression) != nil,
                      AddonSemver(spec.version) != nil, ids.insert(spec.id).inserted else { throw CocoaError(.fileReadCorruptFile) }
                let owner = PackageIdentity(id: "local." + spec.id, version: spec.version, title: spec.title)
                var entries: [String: String] = [:]
                for path in spec.files {
                    guard path.hasSuffix(".js"), !path.components(separatedBy: "/").contains(where: { $0.hasPrefix(".") || $0.isEmpty }),
                          let source = String(data: try read(file.appendingPathComponent(path), root: file), encoding: .utf8)
                    else { throw CocoaError(.fileReadNoPermission) }
                    entries[name + "/" + path] = source
                }
                for (path, source) in entries { output.files[path] = source; output.owners[path] = owner }
            } catch { output.unreadable.append(name + (file.pathExtension == "js" ? "" : "/manifest.json")) }
        }
        return output
    }
}

struct PackageApproval: Identifiable, Equatable {
    var package: PackageIdentity
    var files: [String]
    var digest: String
    var id: String { package.id }
}

extension AddonCatalog {
    func owner(of path: String) -> PackageIdentity? {
        if let package = features.first(where: { $0.files.contains(path) }) {
            return PackageIdentity(id: "aria." + package.id, version: package.version, title: package.title)
        }
        if let style = styles?.first(where: { $0.layout == path }), let entry = file(named: path) {
            return PackageIdentity(id: "shell." + style.id, version: entry.version, title: style.title)
        }
        return nil
    }
}

extension LayoutStore {
    func approve(_ review: PackageApproval) {
        // Approve the digest the person saw. Reload re-hashes the actual files.
        guard pendingApprovals.contains(review) else { return }
        AddonRuntime.shared.updateState { $0.approvals[review.id] = review.digest }
        reloadComponents(force: true)
    }

    struct PackageInputs {
        var owners: [String: PackageIdentity] = [:]
        var approvals: [PackageApproval] = []
        var components: [String: String] = [:]
        var services: [AddonSourceFile] = []
    }

    func approvedEntries(_ input: PackageSource, selecting: Set<String>? = nil, style: String? = nil) -> PackageInputs {
        guard !AddonRuntime.shared.safeMode else { return PackageInputs() }
        let state = AddonRuntime.shared.stateFile
        let catalog = AddonCatalogStore.shared
        let selected = selecting.map(Array.init) ?? state.selectedFeatures ?? []
        let enabled = Set(catalog.files(for: selected).map(\.name))
        var owners = input.owners
        for file in input.files.keys where owners[file] == nil {
            let title = String(file.dropLast(3))
            owners[file] = catalog.catalog?.owner(of: file) ?? PackageIdentity(id: "file." + title, version: "1.0.0", title: title)
        }
        var result: [String: String] = [:], approvals: [PackageApproval] = []
        for (owner, members) in Dictionary(grouping: owners.keys, by: { owners[$0]! }) {
            let files = members.sorted()
            if owner.id.hasPrefix("aria."), let package = catalog.catalog?.feature(String(owner.id.dropFirst(5))) {
                guard enabled.isSuperset(of: package.files), files == package.files.sorted() else { continue }
            }
            if owner.id.hasPrefix("shell."), String(owner.id.dropFirst(6)) != (style ?? state.layoutStyle) { continue }
            var hashes = [owner.id, owner.version, owner.title]
            var verified = true
            for file in files {
                let hash = AddonCatalogStore.sha256(Data(input.files[file]!.utf8))
                hashes += [file, hash]
                if state.catalogInstalls[file]?.sha256 != hash { verified = false }
            }
            let digest = AddonCatalogStore.sha256((try? JSONEncoder().encode(hashes)) ?? Data())
            if !verified && state.approvals[owner.id] != digest {
                approvals.append(PackageApproval(package: owner, files: files, digest: digest))
                continue
            }
            for file in files { result[file] = input.files[file] }
        }
        var inputs = PackageInputs(owners: owners, approvals: approvals.sorted { $0.id < $1.id })
        for (file, source) in result.sorted(by: { $0.key < $1.key }) {
            let url = addonsURL.appendingPathComponent(file)
            switch AddonRuntime.classifyFile(source: source, fileName: file, sourceURL: url) {
            case .addon, .addonError:
                inputs.services.append(AddonSourceFile(fileName: file, source: source, sourceURL: url, packageID: owners[file]!.id))
            case .component:
                inputs.components[file] = source
            }
        }
        return inputs
    }
}
