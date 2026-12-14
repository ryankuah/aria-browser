import Foundation
@testable import Aria

extension Probe {
    static func testServices(_ browser: BrowserState) async throws {
        let directory = ProfileStore.shared.activeDirectory.appendingPathComponent("services-test")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let profile = browser.activeProfileID
        let runtime = AddonRuntime(profileID: profile, profileDirectory: directory)
        func source(_ name: String, _ text: String) -> AddonSourceFile {
            .init(fileName: name + ".js", source: text, sourceURL: nil)
        }
        func file(_ name: String, in folder: String = "Addons") throws -> AddonSourceFile {
            source(name, try String(contentsOfFile: folder + "/" + name + ".js", encoding: .utf8))
        }
        func request(_ method: String, _ data: AnyJSON = .null, consumer: String = "SpaceSwitcher",
                     contract: String = "spaces", range: String = "^1", origin: ActionOrigin = .userAction,
                     uses: Set<String> = []) async throws -> AnyJSON {
            try await runtime.callFromComponent(consumer, windowID: browser.eventWindowID, profile: profile, contract: contract,
                range: range, method: method, payload: data, origin: origin, uses: uses, browser: browser)
        }
        func denied(_ method: String, contract: String = "spaces", range: String = "^1",
                    origin: ActionOrigin = .userAction, uses: Set<String> = []) async throws {
            do {
                _ = try await request(method, contract: contract, range: range, origin: origin, uses: uses)
                throw Failure(description: "Unauthorized \(contract).\(method)")
            } catch is AddonRuntimeError {}
        }
        func load(_ files: [AddonSourceFile]) async {
            runtime.reload(with: files)
            await runtime.waitUntilReady()
        }
        func select(_ choice: String, for name: String = "spaces") async {
            runtime.setPreferredProvider(choice, forContract: name)
            await runtime.waitUntilReady()
        }

        // A fork reuses its parent's export. Require an explicit handoff and
        // keep its private file store distinct from the portable record.
        var parentPackage = source("Counter", #"""
        export default defineAddon({
          name:"Counter", permissions:["fs"], provides:{counter:"1.0.0"},
          contracts:{counter:{schema:"counter/1", initial:{count:0,seen:false}, actions:["tick"]}},
          setup({kernel}) {return {counter:{
            async tick(_, {state}) {
              const seen = await kernel.fs.exists("cache");
              await kernel.fs.writeText("cache", "private");
              return {state:{count:state.count+1, seen}};
            }
          }}}
        });
        """#)
        parentPackage.packageID = "local.first"
        var fork = parentPackage
        fork.packageID = "local.second"
        await load([parentPackage])
        _ = try await request("tick", contract: "counter")
        let kept = try await request("tick", contract: "counter")
        try check(kept["seen"] == true, "counter private data missing")
        await load([fork])
        try check(runtime.activeProviders["counter"] == nil, "namesake seized the provider")
        await select("Counter", for: "counter")
        let adopted = try await request("tick", contract: "counter")
        try check(adopted["count"] == 3 && adopted["seen"] == false, "fork crossed private storage")
        await load([parentPackage, fork])
        try check(runtime.activeProviders["counter"] == nil, "duplicate export ran")
        print("✓ explicit handoff to a namesake fork, isolated private files and duplicate rejection")
        let primary = try file("Spaces")
        let alternative = try file("RecentSpaces", in: "examples/services")
        let templates = try file("SpaceTemplates")
        let order = try file("AlphabeticalBookmarks")
        let observer = source("Observer", #"""
        export default defineAddon({
          name:"Observer", provides:{observer:"1.0.0"}, requires:{spaces:"^1"}, permissions:["events"],
          setup({kernel,deps}) {
            const events = [];
            kernel.events.on("service.spaces", e => events.push(e.event));
            return {observer:{
              read: () => deps.spaces.state(), events: () => events,
              tag: id => deps.spaces.setMetadata({id, value:"service-only"}),
              mutate: () => deps.spaces.create({name: "Background"}),
            }};
          }
        });
        """#)
        let labels = source("Labels", #"""
        export default defineAddon({
          name:"Labels", requires:{"browser.bookmarks":"^1"}, permissions:["browser"],
          extends:{"browser.bookmarks":{hooks:["saveBookmark"],contributions:["commands"]}},
          setup:()=>({"browser.bookmarks":{
            saveBookmark: item => ({ title: "Label " + item.title, url: "https://invalid.test" }),
            commands: () => ["Group by site"]
          }})
        });
        """#)
        let forbidden = source("Forbidden", order.source.replacingOccurrences(of: "AlphabeticalBookmarks", with: "Forbidden")
            .replacingOccurrences(of: "browser.bookmarks", with: "browser.passwords"))
        let initial = [primary, templates, observer, order, labels, forbidden]
        await load(initial)
        try check(runtime.activeProviders["spaces"] == "Spaces" && runtime.activeProviders["browser.bookmarks"] == ServiceContract.native,
                  "provider election \(runtime.records.map { $0.status.detail ?? "" })")
        try check(runtime.activeProviders["browser.passwords"] == ServiceContract.native &&
                  runtime.records.contains { $0.id == "Forbidden" && !$0.status.isHealthy }, "protected service was replaceable")
        try check(runtime.publicCapabilities["browser.bookmarks"]?["orderedField"]?.string == "" &&
                  runtime.publicCapabilities["browser.passwords"]?["replacement"] == "protected", "missing native capabilities")
        let api = try await request("describe", origin: .lifecycle)
        try check(api["extensions"]?.array?.first?["id"]?.string == "SpaceTemplates" &&
                  api["hooks"]?.array?.contains("create") == true && api["state"]?.array?.contains("all") == true,
                  "discover public contract and extension")
        try await denied("create", origin: .pageEvent)
        try await denied("create", origin: .lifecycle)
        try await denied("state", range: "^2")
        try await denied("adopt")
        try await denied("state", contract: "browser.passwords")
        try await denied("fillPassword", contract: "browser.passwords", origin: .lifecycle, uses: ["passwords"])
        try await denied("openDownload", contract: "browser.downloads", origin: .userKey, uses: ["downloads"])
        try await denied("setMetadata", contract: "browser.passwords", uses: ["passwords"])
        let presets = try await request("contributions", "templates", origin: .lifecycle)
        try check(presets.array?.first?["value"]?.array?.contains("Research") == true, "templates from extension")
        let created = try await request("create", ["name": "Research"])
        let first = created["current"]!
        let remaining = try await request("contributions", "templates")
        try check(remaining.array?.first?["value"]?.array?.contains("Research") == false, "extension could not read service")
        let renamed = try await request("rename", ["id": first, "name": "  Project    One "])
        try check(renamed["all"]?.array?.first?["name"] == "Project One", "extension did not run")
        let page = AnyJSON(browser.focusedPageID!.uuidString)
        _ = try await request("addPage", ["id": first, "page": page])
        _ = try await request("setMetadata", ["id": first, "value": "red"])
        for method in ["tag", "mutate"] {
            do {
                _ = try await runtime.call(contract: "observer", method: method, args: [first])
                throw Failure(description: "Service elevated a background request")
            } catch is AddonRuntimeError {}
        }
        let color = try await request("metadata", ["id": first], consumer: "SpaceSwitcher#list")
        let hidden = try await request("metadata", ["id": first], consumer: "Other")
        try check(color == "red" && hidden == .null, "metadata crossed caller namespaces")
        let other = try await request("create", ["name": "Two"])
        let second = other["current"]!
        let observed = try await runtime.call(contract: "observer", method: "read")
        let events = try await runtime.call(contract: "observer", method: "events")
        try check(observed == other && events.array?.contains("membership") == true && events.array?.contains("renamed") == true,
                  "dependent VM state and events \(events)")
        print("✓ declared state, hook, contributions, caller metadata, events and dependency access")

        let bad = source("Reject", alternative.source
            .replacingOccurrences(of: "RecentSpaces", with: "Reject")
            .replacingOccurrences(of: "adopt(state) {", with: "adopt(state) { return false;"))
        let incompatible = source("Wrong", alternative.source
            .replacingOccurrences(of: "RecentSpaces", with: "Wrong")
            .replacingOccurrences(of: "page-spaces/1", with: "page-spaces/2"))
        let all = initial + [alternative, bad, incompatible]
        await load(all)
        try check(runtime.activeProviders["spaces"] == "Spaces" && runtime.providersByContract["spaces"]?.contains("Wrong") == false,
                  "installation took ownership or incompatible candidate offered")
        let before = try Data(contentsOf: runtime.serviceStorage.url)
        await select("Reject")
        try check(runtime.providerError != nil && runtime.activeProviders["spaces"] == "Spaces" &&
                  (try Data(contentsOf: runtime.serviceStorage.url)) == before, "failed provider switch changed storage")
        await select("RecentSpaces")
        let after = try await request("state", origin: .lifecycle)
        let tag = try await request("metadata", ["id": first])
        try check(runtime.activeProviders["spaces"] == "RecentSpaces" && after == other && tag == "red" &&
                  after["all"]?.array?.first?["pages"] == [page], "lost service data or metadata on switch")
        let switched = try await request("switch", second)
        try check(switched["all"]?.array?.first?["id"] == second, "new provider was not used")
        let result = try await request("create", ["name": "  New   Space "])
        try check(result["all"]?.array?.first?["name"] == "New Space", "hook lost on switch")
        let consumer = try await runtime.call(contract: "observer", method: "read")
        try check(consumer == result, "independent consumer lost access")
        let newer = source("Newer", observer.source.replacingOccurrences(of: "Observer", with: "Newer")
            .replacingOccurrences(of: "observer", with: "newer").replacingOccurrences(of: "^1", with: "^1.1"))
        await load(all + [newer])
        await select("Spaces")
        try check(runtime.activeProviders["spaces"] == "RecentSpaces" && runtime.providerError != nil &&
                  runtime.records.contains { $0.id == "Newer" && $0.status.isHealthy }, "provider stranded a dependent")
        await load(all)
        runtime.setAddonEnabled("RecentSpaces", enabled: false)
        await runtime.waitUntilReady()
        try check(runtime.activeProviders["spaces"] == nil, "disabled provider silently replaced")
        try await denied("state")
        await select("Spaces")
        let returned = try await request("state")
        try check(returned == result, "explicit handback lost data")
        print("✓ compatible provider switch, changed behavior, failed adoption rollback, no silent fallback, handback")

        let original = Set(browser.bookmarks.map(\.id))
        let url = CommandLine.arguments[1]
        let name = "browser.bookmarks"
        for title in ["Zebra", "Apricot"] {
            _ = try await request("saveBookmark", ["url": AnyJSON(url + title), "title": AnyJSON(title)],
                                  contract: name, uses: ["bookmarks"])
        }
        let items = try await request("contributions", "commands", contract: name, origin: .lifecycle, uses: ["bookmarks"])
        try check(items.array?.first?["source"] == "Labels", "browser contributions")
        let raw = try await request("state", contract: name, origin: .lifecycle, uses: ["bookmarks"])
        try check(raw.array?.contains(where: { $0["title"] == "Label Zebra" && $0["url"]?.string == url + "Zebra" }) == true,
                  "browser hook changed the destination or lost the label")
        await select("AlphabeticalBookmarks", for: name)
        let sorted = try await request("state", contract: name, origin: .lifecycle, uses: ["bookmarks"])
        try check(sorted.array?.count == raw.array?.count && sorted != raw &&
                  Set(sorted.array ?? []) == Set(raw.array ?? []), "native order changed stored records")
        await select(ServiceContract.native, for: name)
        let restored = try await request("state", contract: name, uses: ["bookmarks"])
        try check(restored == raw, "browser records changed after restoring native implementation")
        for bookmark in browser.bookmarks where !original.contains(bookmark.id) { browser.removeBookmark(id: bookmark.id) }
        let badOrder = source("MissingRows", order.source.replacingOccurrences(of: "AlphabeticalBookmarks", with: "MissingRows")
            .replacingOccurrences(of: "state(saved) {", with: "state(saved) { return [];"))
        await load(all + [badOrder])
        await select("MissingRows", for: name)
        do {
            _ = try await runtime.project(name, state: raw)
            throw Failure(description: "An invalid projection hid browser records")
        } catch is AddonRuntimeError {}
        await select(ServiceContract.native, for: name)
        let db = BrowserPersistenceStoreRegistry.shared.store(for: ProfileStore.shared.activeProfile)
        let base = "research.example.invalid"
        for url in ["https://\(base)/articles/paper?private=never#sent", "https://\(base)/articles/paper",
                    "https://other.example.invalid/articles/private", "https://\(base)/account"] {
            _ = await db.recordHistoryVisit(url: URL(string: url)!, title: "Secret title", pageID: nil, journeyID: nil, parentVisitID: nil)
        }
        let endpoint = URL(string: CommandLine.arguments[1])!
        let host = "127.0.0.1:\(endpoint.port!)"
        func fixture(_ identifier: String, _ destination: String) throws -> AddonSourceFile {
            let package = try file(identifier, in: "examples/extensions/" + identifier)
            let text = package.source.replacingOccurrences(of: "https://\(destination).example.invalid/", with: endpoint.absoluteString)
                .replacingOccurrences(of: "\(destination).example.invalid:443", with: host)
            return source(identifier, text)
        }
        let replica = try fixture("HistoryReplica", "sync")
        let launcher = try fixture("VaultLauncher", "vault")
        await load([replica, launcher])
        try check(runtime.records.first(where: { $0.id == "HistoryReplica" })?.manifest.hasBrowserPermission == false, "history needed automation")
        try await denied("sync", contract: "researchHistory", origin: .lifecycle)
        let snapshot = try await request("sync", contract: "researchHistory")
        let again = try await request("sync", contract: "researchHistory")
        try check(snapshot["articles"]?.array?.count == 3 && snapshot == again && !snapshot.jsonString().contains("private"),
                  "history sync redaction or conflict retry")
        let launched = try await request("present", AnyJSON(base), contract: "vaultLauncher")
        try check(launched == ["presented": true], "vault broker output")
        for bad in ["file:///abc", base + "/private", ""] {
            do {
                _ = try await request("present", AnyJSON(bad), contract: "vaultLauncher")
                throw Failure(description: "vault broker accepted non-host")
            } catch is AddonRuntimeError {}
        }
        let ungranted = source("HistoryReplica", replica.source.replacingOccurrences(of: "read:browser.history", with: "events"))
        await load([ungranted])
        try await denied("sync", contract: "researchHistory")
        print("✓ independent read-only history replica, redaction, ETag conflict, replay, permission denial and vault companion fixture")
        runtime.setSafeMode(true)
        await runtime.waitUntilReady()
        try check(runtime.activeProviders[name] == ServiceContract.native && runtime.activeProviders["spaces"] == nil, "recovery")
        let restart = AddonRuntime(profileID: profile, profileDirectory: directory)
        restart.setSafeMode(false)
        restart.reload(with: all)
        await restart.waitUntilReady()
        let reloaded = try await restart.callFromComponent("SpaceSwitcher", windowID: "test", profile: profile,
            contract: "spaces", range: "^1", method: "state", payload: .null, origin: .lifecycle)
        try check(reloaded == returned, "restart lost provider data")
        let stored = try Data(contentsOf: restart.serviceStorage.url)
        let foreign = Data("external edit".utf8)
        try foreign.write(to: restart.serviceStorage.url, options: .atomic)
        do {
            _ = try await restart.callFromComponent("SpaceSwitcher", windowID: "test", profile: profile,
                contract: "spaces", range: "^1", method: "create", payload: ["name": "Conflict"])
            throw Failure(description: "Conflicting external state was overwritten")
        } catch is AddonRuntimeError {}
        try check(try Data(contentsOf: restart.serviceStorage.url) == foreign, "external state lost")
        try stored.write(to: restart.serviceStorage.url, options: .atomic)
        restart.setSafeMode(true)
        await restart.waitUntilReady()
        print("✓ browser-owned bookmarks, provider selection, credential guards, recovery and persisted service data")
    }
}
