import Foundation

/// Semantic version (`major.minor.patch`) used for add-on versions and contract negotiation.
struct AddonSemver: Comparable, Hashable, Sendable, CustomStringConvertible {
    let major: Int
    let minor: Int
    let patch: Int

    var description: String { "\(major).\(minor).\(patch)" }

    init(major: Int, minor: Int = 0, patch: Int = 0) {
        self.major = max(0, major)
        self.minor = max(0, minor)
        self.patch = max(0, patch)
    }

    init?(_ raw: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let stripped = trimmed.hasPrefix("v") ? String(trimmed.dropFirst()) : trimmed
        let core = stripped.split(separator: "-", maxSplits: 1).first.map(String.init) ?? stripped
        let parts = core.split(separator: ".")
        guard !parts.isEmpty, parts.count <= 3 else { return nil }
        let nums = parts.compactMap { Int($0) }
        guard nums.count == parts.count, nums.allSatisfy({ $0 >= 0 }) else { return nil }
        self.major = nums[0]
        self.minor = nums.count > 1 ? nums[1] : 0
        self.patch = nums.count > 2 ? nums[2] : 0
    }

    static func < (lhs: AddonSemver, rhs: AddonSemver) -> Bool {
        if lhs.major != rhs.major { return lhs.major < rhs.major }
        if lhs.minor != rhs.minor { return lhs.minor < rhs.minor }
        return lhs.patch < rhs.patch
    }

    /// Evaluates common semver ranges: `"*"`, `"^1"`, `"^1.2"`, `"^1.2.3"`, `"~1.2"`, `">=1.0.0"`, `"1"`, `"1.2.0"`.
    func satisfies(_ rawRange: String) -> Bool {
        let range = rawRange.trimmingCharacters(in: .whitespacesAndNewlines)
        if range.isEmpty || range == "*" { return true }

        if range.hasPrefix("^") {
            let body = String(range.dropFirst()).trimmingCharacters(in: .whitespacesAndNewlines)
            guard let min = AddonSemver(body) else { return false }
            if self < min { return false }
            if min.major > 0 {
                return major == min.major
            }
            if min.minor > 0 {
                return major == 0 && minor == min.minor
            }
            return major == 0 && minor == 0 && patch == min.patch
        }

        if range.hasPrefix("~") {
            let body = String(range.dropFirst()).trimmingCharacters(in: .whitespacesAndNewlines)
            guard let min = AddonSemver(body) else { return false }
            return self >= min && major == min.major && minor == min.minor
        }

        if range.hasPrefix(">=") {
            guard let min = AddonSemver(String(range.dropFirst(2))) else { return false }
            return self >= min
        }
        if range.hasPrefix(">") {
            guard let min = AddonSemver(String(range.dropFirst(1))) else { return false }
            return self > min
        }
        if range.hasPrefix("<=") {
            guard let max = AddonSemver(String(range.dropFirst(2))) else { return false }
            return self <= max
        }
        if range.hasPrefix("<") {
            guard let max = AddonSemver(String(range.dropFirst(1))) else { return false }
            return self < max
        }

        // Shorthand major-only ("1") or major.minor ("1.2") matches prefix.
        let parts = range.split(separator: ".")
        if parts.count == 1, let reqMajor = Int(parts[0]) {
            return major == reqMajor
        }
        if parts.count == 2, let reqMajor = Int(parts[0]), let reqMinor = Int(parts[1]) {
            return major == reqMajor && minor == reqMinor
        }
        guard let exact = AddonSemver(range) else { return false }
        return self == exact
    }
}

/// Capabilities an add-on explicitly declares in `permissions`.
enum AddonPermission: Hashable, Sendable, CustomStringConvertible {
    case sqlite
    case fs
    case secrets
    /// Drives tabs and pages through `kernel.browser`: opening, navigating, reading and running scripts in them.
    case browser
    case read(String)
    case detector(PageContentScripts.Detector)
    /// Serves HTTP on `127.0.0.1:<port>` through `kernel.http.serve`; `nil` allows any port from 1024 up.
    case serve(port: UInt16?)
    case net(pattern: String)
    case events
    case unknown(String)

    init(raw: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        switch trimmed {
        case "sqlite": self = .sqlite
        case "fs": self = .fs
        case "secrets": self = .secrets
        case "browser": self = .browser
        case "events": self = .events
        default:
            if trimmed.hasPrefix("site-script:") {
                let id = String(trimmed.dropFirst("site-script:".count)).trimmingCharacters(in: .whitespacesAndNewlines)
                if PageContentScripts.Detector.isValid(id) {
                    self = .detector(PageContentScripts.Detector(rawValue: id))
                } else {
                    self = .unknown(trimmed)
                }
            } else if trimmed.hasPrefix("read:browser."), ServiceContract.vmReadable.contains(String(trimmed.dropFirst("read:browser.".count))) {
                self = .read(String(trimmed.dropFirst("read:browser.".count)))
            } else if trimmed.hasPrefix("serve:") {
                let rawPort = String(trimmed.dropFirst(6)).trimmingCharacters(in: .whitespacesAndNewlines)
                if rawPort == "*" {
                    self = .serve(port: nil)
                } else if let port = UInt16(rawPort), port >= 1024 {
                    self = .serve(port: port)
                } else {
                    self = .unknown(trimmed)
                }
            } else if trimmed.hasPrefix("net:") {
                let pattern = String(trimmed.dropFirst(4)).trimmingCharacters(in: .whitespacesAndNewlines)
                self = pattern.isEmpty ? .unknown(trimmed) : .net(pattern: pattern.lowercased())
            } else {
                self = .unknown(trimmed)
            }
        }
    }

    var rawValue: String {
        switch self {
        case .sqlite: "sqlite"
        case .fs: "fs"
        case .secrets: "secrets"
        case .browser: "browser"
        case .detector(let detector): detector.permission
        case .read(let section): "read:browser." + section
        case .serve(let port): "serve:\(port.map(String.init) ?? "*")"
        case .net(let pattern): "net:\(pattern)"
        case .events: "events"
        case .unknown(let raw): raw
        }
    }

    var description: String {
        switch self {
        case .sqlite: "SQLite database"
        case .fs: "Add-on folder files"
        case .secrets: "Sealed secrets & Touch ID"
        case .browser: "Control pages and read websites"
        case .detector(let detector):
            if detector == .field { "Sign-in field script" }
            else if detector == .video { "Media script" }
            else { "Page detector script (\(detector.rawValue))" }
        case .read(let section): "Read " + section
        case .serve(let port): port.map { "Local server (port \($0), this Mac only)" } ?? "Local server (any port, this Mac only)"
        case .net(let pattern): pattern == "*" ? "Network (any host)" : "Network (\(pattern))"
        case .events: "Browser events"
        case .unknown(let raw): raw
        }
    }

    /// Checks whether a network permission pattern allows `url`.
    func allowsNetwork(url: URL) -> Bool {
        guard case .net(let pattern) = self,
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = url.host()?.lowercased(),
              !host.isEmpty else {
            return false
        }
        if pattern == "*" { return true }
        if pattern.hasPrefix("*.") {
            let suffix = String(pattern.dropFirst(2))
            return host == suffix || host.hasSuffix("." + suffix)
        }
        if let colon = pattern.lastIndex(of: ":"), let portNum = Int(pattern[pattern.index(after: colon)...]) {
            let expectedHost = String(pattern[..<colon])
            let actualPort = url.port ?? (scheme == "https" ? 443 : 80)
            return host == expectedHost && actualPort == portNum
        }
        return host == pattern
    }
}

/// A page-content overlay anchor declared by a detector add-on (e.g. `field`, `video`, or a custom anchor).
struct AddonPageAnchor: Equatable, Hashable, Identifiable, Sendable {
    var id: String
    var title: String
    var icon: String
    var summary: String
    var addonName: String
}

/// Static metadata extracted from a `defineAddon(...)` file.
struct AddonManifest: Equatable, Identifiable, Sendable {
    var name: String
    var version: String
    var title: String
    var icon: String
    var summary: String
    /// Contract name -> semver string (e.g. `"storage": "1.0.0"`).
    var provides: [String: String]
    /// Contract name -> semver range (e.g. `"storage": "^1"`).
    var requires: [String: String]
    /// Optional contract name -> semver range.
    var optionalRequires: [String: String]
    var permissions: [AddonPermission]
    /// Page overlay anchors declared by this add-on for the layout editor.
    var anchors: [AddonPageAnchor] = []
    var contracts: [String: ServiceContract] = [:]
    var extensions: [String: ServiceExtension] = [:]
    var fileName: String
    var sourceURL: URL?
    /// Assigned by the loader. A matching JavaScript export name alone never
    /// conveys a stored provider choice or access to another package's files.
    var packageID: String = ""
    var providerID: String { name == ServiceContract.native ? name : packageID + ":" + name }
    var storageID: String { AddonCatalogStore.sha256(Data(providerID.utf8)) }

    var id: String { name }

    var hasSQLitePermission: Bool { permissions.contains(.sqlite) }
    var hasFSPermission: Bool { permissions.contains(.fs) }
    var hasSecretsPermission: Bool { permissions.contains(.secrets) }
    var hasBrowserPermission: Bool { permissions.contains(.browser) }

    func canRead(_ section: String) -> Bool {
        ServiceContract.vmReadable.contains(section) && (permissions.contains(.read(section)) || hasBrowserPermission)
    }

    func allowsServing(port: UInt16) -> Bool {
        guard port >= 1024 else { return false }
        return permissions.contains { permission in
            if case .serve(let allowed) = permission { return allowed == nil || allowed == port }
            return false
        }
    }

    func allowsNetwork(url: URL) -> Bool {
        permissions.contains { $0.allowsNetwork(url: url) }
    }
}

/// Runtime health and lifecycle state of a service add-on.
enum AddonStatus: Equatable, Sendable {
    case active
    case disabled
    case missingDependency(String)
    case standby(String)
    case error(String)

    var label: String {
        switch self {
        case .active: "Active"
        case .disabled: "Disabled"
        case .missingDependency: "Missing dependency"
        case .standby: "Standby"
        case .error: "Error"
        }
    }

    var detail: String? {
        switch self {
        case .active, .disabled: nil
        case .missingDependency(let message), .standby(let message), .error(let message): message
        }
    }

    var isHealthy: Bool {
        if case .active = self { return true }
        return false
    }
}

/// Snapshot shown in Settings -> Add-ons for each discovered service add-on.
struct AddonRecord: Equatable, Identifiable, Sendable {
    var manifest: AddonManifest
    var status: AddonStatus
    /// Contracts this add-on is currently serving as the active provider.
    var activeContracts: [String]

    var id: String { manifest.name }
}

/// Persistent per-profile add-on preferences (`addons-state.json`).
/// A profile's add-on choices and records, saved as `addons-state.json`.
struct AddonStateFile: Codable, Equatable, Sendable {
    var version: Int = 3
    var disabledAddons: Set<String> = []
    /// Contract name -> preferred provider add-on name when multiple add-ons provide the same contract.
    var preferredProviders: [String: String] = [:]
    var safeMode: Bool = false
    /// Files installed from the add-on catalog, by file name, with the hash they had when installed.
    var catalogInstalls: [String: AddonCatalogInstall] = [:]
    /// Features chosen in setup. Nil until setup.
    var selectedFeatures: [String]?
    var hasSeparateChoices: Bool? = true
    /// The layout style chosen in setup.
    var layoutStyle: String?
    /// A new profile shows the setup screen until a choice is made there.
    var featureSetupPending = false
    var approvals: [String: String] = [:]

    static let fileName = "addons-state.json"

    init() {}

    // A pre-split selection meant the whole bundle. Expand it once, without
    // opting the profile into future add-ons or writing over edited files.
    mutating func expandChoices(in catalog: AddonCatalog) {
        guard hasSeparateChoices != true else { return }
        if let selectedFeatures {
            let original = Set(selectedFeatures)
            let parts = catalog.features.filter { $0.splitFrom.map(original.contains) == true }
            self.selectedFeatures = original.union(parts.map(\.id)).sorted()
        }
        hasSeparateChoices = true
    }

    @MainActor static func load(from directory: URL) -> AddonStateFile {
        let url = directory.appendingPathComponent(fileName)
        guard let data = try? Data(contentsOf: url),
              var decoded = try? JSONDecoder().decode(AddonStateFile.self, from: data), decoded.version == 3 else {
            return AddonStateFile()
        }
        if let catalog = AddonCatalogStore.shared.catalog { decoded.expandChoices(in: catalog) }
        return decoded
    }

    func save(to directory: URL) {
        let url = directory.appendingPathComponent(Self.fileName)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(self) {
            try? data.write(to: url, options: .atomic)
        }
    }
}

/// One catalog file as it was installed into a profile.
struct AddonCatalogInstall: Codable, Equatable, Sendable {
    var sha256: String
    var version: String
    var installedAt: Date
    var permissions: [String]
    var provides: [String: String]
    var requires: [String: String]

    init(_ file: AddonCatalog.File) {
        sha256 = file.sha256
        version = file.version
        installedAt = Date()
        permissions = file.permissions
        provides = file.provides
        requires = file.requires
    }

    func additions(for file: AddonCatalog.File) -> [String] {
        var changes = Array(Set(file.permissions).subtracting(permissions))
        for (key, version) in file.requires where requires[key] != version { changes.append("requires " + key + " " + version) }
        for (key, version) in file.provides where provides[key] != version { changes.append("provides " + key + " " + version) }
        return changes.sorted()
    }
}

/// Structured diagnostic log emitted by an add-on or the add-on kernel.
struct AddonLogEntry: Identifiable, Equatable, Sendable {
    let id = UUID()
    let timestamp: Date
    let addonName: String
    let level: String
    let message: String
}

/// Errors surfaced by the add-on runtime.
enum AddonRuntimeError: LocalizedError, Sendable {
    case invalidManifest(String)
    case permissionDenied(addon: String, permission: String)
    case contractUnavailable(String)
    case methodNotFound(contract: String, method: String)
    case executionFailed(addon: String, message: String)
    case timeout(addon: String, operation: String)
    case dependencyCycle([String])

    var errorDescription: String? {
        switch self {
        case .invalidManifest(let msg): msg
        case .permissionDenied(let addon, let perm): "Add-on \"\(addon)\" lacks required permission \"\(perm)\"."
        case .contractUnavailable(let contract): "No active provider for contract \"\(contract)\"."
        case .methodNotFound(let contract, let method): "Contract \"\(contract)\" does not expose method \"\(method)\"."
        case .executionFailed(let addon, let msg): "\(addon): \(msg)"
        case .timeout(let addon, let op): "\(addon) timed out during \(op)."
        case .dependencyCycle(let cycle): "Circular add-on dependency: \(cycle.joined(separator: " -> "))."
        }
    }
}

/// Helpers to convert between `AnyJSON` and JSON-compatible Foundation objects for JavaScriptCore.
extension AnyJSON {
    static func fromFoundation(_ raw: Any?) -> AnyJSON {
        guard let raw, !(raw is NSNull) else { return .null }
        if let num = raw as? NSNumber {
            if CFGetTypeID(num) == CFBooleanGetTypeID() {
                return .bool(num.boolValue)
            }
            let double = num.doubleValue
            return double.isFinite ? .number(double) : .null
        }
        if let bool = raw as? Bool { return .bool(bool) }
        if let int = raw as? Int { return .number(Double(int)) }
        if let int64 = raw as? Int64 { return .number(Double(int64)) }
        if let double = raw as? Double { return double.isFinite ? .number(double) : .null }
        if let string = raw as? String { return .string(string) }
        if let array = raw as? [Any] { return .array(array.map { AnyJSON.fromFoundation($0) }) }
        if let dict = raw as? [String: Any] {
            var out: [String: AnyJSON] = [:]
            out.reserveCapacity(dict.count)
            for (k, v) in dict {
                out[k] = AnyJSON.fromFoundation(v)
            }
            return .object(out)
        }
        return .string(String(describing: raw))
    }

    func jsonString() -> String {
        let encoder = JSONEncoder()
        guard let data = try? encoder.encode(self),
              let text = String(data: data, encoding: .utf8) else {
            return "null"
        }
        return text
    }

    static func parseJSONString(_ text: String) -> AnyJSON? {
        guard let data = text.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(AnyJSON.self, from: data)
    }
}
