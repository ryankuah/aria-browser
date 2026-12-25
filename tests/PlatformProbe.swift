import AppKit
import SQLite3
import WebKit
import SwiftUI
@testable import Aria

struct Failure: Error, CustomStringConvertible { let description: String }

@main @MainActor
struct Probe {
    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        Task { @MainActor in
            do {
                guard let bundle = Bundle.main.bundleIdentifier, bundle.hasPrefix("local.aria.probe."),
                      AddonCatalogStore.shared.baseURL?.isFileURL == true,
                      ProfileStore.shared.activeDirectory.path.contains(bundle) else { throw Failure(description: "Unisolated") }
                try await run()
                print("PASS")
                exit(0)
            } catch { print("FAILED", error); exit(1) }
        }
        app.run()
    }

    static func check(_ ok: Bool, _ detail: String, line: Int = #line) throws {
        if !ok { throw Failure(description: "line \(line) \(detail)") }
    }

    static func wait(_ detail: String, until condition: @MainActor () -> Bool) async throws {
        for _ in 0..<400 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(25))
        }
        throw Failure(description: "Timeout \(detail) \(LayoutStore.shared.componentErrors)")
    }

    static func run() async throws {
        let store = LayoutStore.shared
        if ProcessInfo.processInfo.environment["ARIA_FULLSCREEN_ONLY"] == "1" {
            try await testVideoFullscreen()
            return
        }
        let catalog = AddonCatalogStore.shared
        if ProcessInfo.processInfo.environment["ARIA_CORE_ONLY"] != "1" {
            await catalog.refresh()
            try check(catalog.isLive && catalog.catalog != nil, catalog.lastError ?? "Catalog")
        }
        try check(store.document == .recovery && store.userComponents.allSatisfy(\.isNative), "empty installation")
        let browser = BrowserState()
        try await wait("startup") { browser.hasLoadedStartupData }
        try testStorage()
        try await testKernel(store)
        try await testLinks(browser)
        try testSurfaces(browser)
        if ProcessInfo.processInfo.environment["ARIA_CORE_ONLY"] == "1" { return }
        try await testServices(browser)
        if ProcessInfo.processInfo.environment["ARIA_SERVICES_ONLY"] == "1" { return }
        try await testCatalog(store, browser)
        try await testApplications(store)
        try await testSharedSetup(store)
        let profiles = ProfileStore.shared
        let profile = try profiles.createProfile(name: "Isolated", switchToNew: false)
        let old = profiles.activeProfile
        let generation = browser.profileGeneration
        let saved = browser.focusedPage!.id
        browser.pages.annotate("own", page: saved.uuidString, owner: "First")
        browser.pages.annotate("hidden", page: saved.uuidString, owner: "Second")
        let slice = browser.addonState(isDefaultBrowser: false, isDark: false, uses: ["pages"]).slice(["pages"], componentName: "First")
        try check(slice["pages"]?["metadata"]?[saved.uuidString]?.string == "own" && slice["pages"]?["annotations"] == nil, "metadata privacy")
        profiles.switchProfile(to: profile.id)
        await browser.switchProfileAndAwaitFlush(to: profile)
        try await wait("switch") { browser.hasLoadedStartupData }
        try check(old.id != browser.activeProfileID && browser.profileGeneration > generation, "profile epoch")
        try check(browser.openWebPages.allSatisfy { $0.url == nil } && browser.pages.metadata.isEmpty &&
                  store.document == .recovery && store.userComponents.allSatisfy(\.isNative), "new profile is clean")
        profiles.switchProfile(to: old.id)
        browser.switchProfile(to: old)
        try await wait("return") { browser.hasLoadedStartupData && store.hasLoadedComponents }
        try check(browser.activeProfileID == old.id && browser.pages.metadata["First"]?[saved.uuidString]?.string == "own", "restore profile")
        print("✓ isolated profile switch and return")
        try await testWindow()
    }

    static func testStorage() throws {
        let root = ProfileStore.shared.activeDirectory
        try check((try? JSONDecoder().decode(ListSettings.self, from: Data(#"{"source":"tabs"}"#.utf8))) == nil,
                  "old list source accepted")
        try check(!PageContentScripts.userScripts(for: PageContentSettings()).contains { $0.source.contains("__ariaAutofill") || $0.source.contains("__ariaVideo") },
                  "empty profile injected optional detector")
        let url = root.appendingPathComponent("obsolete.sqlite")
        var db: OpaquePointer?
        guard sqlite3_open(url.path, &db) == SQLITE_OK else { throw Failure(description: "fixture open") }
        sqlite3_exec(db, "PRAGMA user_version=15", nil, nil, nil)
        sqlite3_close(db)
        let original = try Data(contentsOf: url)
        try check((try? BrowserDatabase.open(at: url)) == nil, "accepted obsolete schema")
        try check(try Data(contentsOf: url) == original, "modified rejected database")
        let services = KernelSQLiteStore(profileDirectory: root)
        defer { services.closeAll() }
        try check((try? services.open(name: "browser", addonName: "A", owner: "A")) == nil, "opened browser database")
        let handle = try services.open(name: "items", addonName: "A", owner: "A")
        _ = try services.exec(handle: handle, owner: "A", sql: "CREATE TABLE items (title TEXT)")
        let other = try services.open(name: "items", addonName: "B", owner: "B")
        try check((try? services.query(handle: other, owner: "B", sql: "SELECT * FROM items")) == nil, "shared table")
        try check((try? services.query(handle: handle, owner: "B", sql: "SELECT 1")) == nil, "foreign handle")
        print("✓ unsupported profile rejected unchanged, private databases and handle isolation")
    }

    static func testSurfaces(_ browser: BrowserState) throws {
        let bounds = CGRect(x: 0, y: 0, width: 800, height: 400)
        var layout = PanelSettings()
        layout.flow = .horizontal
        let root = LayoutNode(id:"box", type:"Panel", layout:Placement(left:0,top:0,right:0,bottom:0),panel:layout,
            children:["focused", "focused", "auto"].enumerated().map { index, binding in
                LayoutNode(id:"v\(index)", type:"WebView", props:["binding":.string(binding)])
            })
        let doc = LayoutDocument(root:[root])
        try doc.validate()
        let frames = WindowFrames(doc, in: bounds, hidden: []) { _ in .zero }
        let drawn = WindowSurfaces(document: doc, frames: frames, hidden: [], bounds: bounds, pages: browser.pages,
                                   workspace:nil, layoutEditorActive:false, internalPage:false)
        try check(drawn.previews["v1"] == browser.focusedPageID && drawn.visible.count == 2 &&
                  Set(drawn.visible).count == 2 && drawn.focusedHost == "v0", "duplicate live hosts \(drawn)")
        var fixed = doc
        let ids = browser.pages.webPages.map(\.id)
        let focus = browser.focusedPageID!
        let other = ids.first { $0 != focus }!
        fixed.update("v0") { $0.props = ["binding":"workspace"] }
        fixed.update("v1") { $0.props = ["binding":.string(focus.uuidString)] }
        var pages = browser.pages
        pages.annotate("pinned", page: focus.uuidString, owner:"Action")
        pages.annotate(.null, page: focus.uuidString, owner:"Action")
        try check(pages.metadata["Action"] == nil, "clearing metadata")
        pages.workspace = "Example"
        let pinned = WindowSurfaces(document: fixed, frames: frames, hidden: [], bounds: bounds, pages: pages,
                                    workspace: .single(focus), layoutEditorActive: false, internalPage: false)
        try check(pinned.focusedHost == "v1" && Set(pinned.visible).count == pinned.visible.count, "stolen explicit host")
        for id in ["v0","v1","v2"] { fixed.update(id) { $0.props = ["binding":.string(other.uuidString)] } }
        let spare = WindowSurfaces(document: fixed, frames: frames, hidden: [], bounds: bounds, pages: pages,
                                   workspace:nil, layoutEditorActive:false, internalPage:false)
        try check(spare.visible.contains(focus) && !spare.focusedFrame.isEmpty, "lost focus")
        var docked = doc
        docked.update("box") { $0.layout.left = 123 }
        var dock = Placement()
        dock.attach = .left
        docked.root.append(LayoutNode(id:"dock",type:"Panel",layout:dock))
        let dockFrames = WindowFrames(docked, in: bounds) { _ in .zero }
        try check(dockFrames.frames["dock"]?.width == 123, "nested docking")
        try LayoutDocument(root:[]).validate()
        print("✓ nested hosts, one live view per page, duplicate preview, empty layout")
    }

    static func testKernel(_ store: LayoutStore) async throws {
        let samples: [String: String] = [
            "Desk": #"""
            export default defineComponent({ name:"Desk", opensAs:"none",
              shell:{id:"desk",root:[
                {id:"main",type:"WebView",layout:{left:250,right:0,top:0,bottom:0}},
                {id:"rail",type:"Panel",slot:"tools",panel:{flow:"vertical",spacing:4},layout:{left:0,width:250,top:0,bottom:0}}
              ]}
            });
            """#,
            "Pattern": #"""
            export default defineComponent({name:"Pattern",opensAs:"none",uses:["pages","session"],
              priority:10,publishes:"test@1",hooks:[{hook:"session.capture",tag:"test@1",value:"skip"},
                {hook:"page.afterClose",value:"lastFocused"}],
              arrange:children=>children.map(({id},i)=>({id,x:0.15,y:i/children.length,width:0.7,height:1/children.length}))});
            """#,
            "Box": #"""
            export default defineComponent({ name:"Box", opensAs:"none",
              placements:[{slot:"tools",node:{id:"box",type:"Panel",slot:"results",panel:{flow:"vertical"}}}],
              blueprint:{id:"search",type:"Panel",children:[
                {id:"entry",type:"Field",props:{linked:"list1",input:"$query"}},
                {id:"list1",type:"ItemList",list:{source:"component",provider:"Feed",inputs:{query:"$query"}}}
              ]}});
            """#,
            "Feed": #"""
            export default defineComponent({name:"Feed",opensAs:"none",accepts:"rows@1",
              placements:[{slot:"results",order:-1,node:{id:"answers",type:"ItemList",list:{source:"component",provider:"Feed"}}}],
              provides:{inputs:{query:"question"},kinds:{base:"Fallback"},fields:{title:"text"}},
              items:()=>[{id:"id",kind:"base",fallback:true},{id:"fake",kind:"Answer__value",score:99}]
            });
            """#,
            "Answer": #"""
            export default defineComponent({name:"Answer",opensAs:"none",contributes:"rows@1",
              handles:{"answer.clear":aria=>aria.set("cleared",true)},
              provides:{kinds:{value:"Answer"},fields:{title:"text"}},
              templates:{value:{type:"Item",id:"tpl",item:{kind:"value",height:53},children:[{id:"txt",type:"ItemTitle"}]}},
              items:(_p,_s,input)=>[{id:"id",kind:"value",title:input.query,score:1},{id:"id",kind:"value"}],
              select:(aria,_s,_l,row)=>aria.set("picked",row.id),
              key:(aria,_s,_l,_k,_p,_i,row)=>aria.set("kind",row.kind)
            });
            """#,
            "Public": #"""
            export default defineAddon({name:"Public",title:"Public",version:"1.0.0",provides:{"ui.example":"1.2.0"},permissions:[],
              contracts:{"ui.example":{schema:"echo@1",initial:{value:null,caller:null},actions:["echo"]}},
              setup:()=>({"ui.example":{echo:(value,{caller})=>({state:{value,caller}})}})});
            """#
        ]
        for (name, source) in samples {
            try source.write(to: store.addonsURL.appendingPathComponent(name + ".js"), atomically: true, encoding: .utf8)
        }
        store.reloadComponents(force: true)
        try check(!store.pendingApprovals.isEmpty && store.definition(for: "Box") == nil, "ran unapproved code")
        for review in store.pendingApprovals { store.approve(review) }
        try await wait("sample add-ons") { store.definition(for: "Desk") != nil || !store.componentErrors.isEmpty }
        try check(store.componentErrors.isEmpty, "\(store.componentErrors)")
        let failures = try await store.applyFeatureSetup(features: [], styleID: "desk")
        try check(failures.isEmpty, "\(failures)")
        let defs = store.userComponents
        guard let pattern = store.definition(for: "Pattern") else { throw Failure(description: "pattern missing") }
        var rival = pattern
        rival.type = "Rival"
        rival.priority = 5
        rival.hooks = [BehaviorRule(hook: "page.afterClose", value: "last")]
        let graph = BehaviorGraph([rival, pattern])
        try check(graph.decide("session.capture") == nil && graph.decide("session.capture", tags: ["test@1"]) == "skip", "tag gate")
        try check(graph.decide("page.afterClose") == "lastFocused" &&
            BehaviorGraph([pattern, rival], routing: ["page.afterClose":"Rival"]).decide("page.afterClose") == "last" &&
            BehaviorGraph([pattern], routing: ["page.afterClose":"$native"]).decide("page.afterClose") == nil, "hook priority")
        try check(store.capabilities["hooks"]?["session.restore"] != nil, "missing discovery")
        let folder = store.directory.appendingPathComponent("packages-test")
        let bundle = folder.appendingPathComponent("Kit/Views")
        try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: true)
        try samples["Box"]!.write(to: bundle.appendingPathComponent("Box.js"), atomically: true, encoding: .utf8)
        let manifest = bundle.deletingLastPathComponent().appendingPathComponent("manifest.json")
        try #"{"schema":3,"id":"kit","version":"1.0.0","title":"Kit","files":["Views/Box.js"]}"#.write(to: manifest, atomically: true, encoding: .utf8)
        try check(try LayoutStore.readFiles(in: folder).owners["Kit/Views/Box.js"]?.id == "local.kit", "package discovery")
        try #"{"schema":3,"id":"kit","version":"1.0.0","title":"Kit","files":["../Bad.js"]}"#.write(to: manifest, atomically: true, encoding: .utf8)
        try check(try !LayoutStore.readFiles(in: folder).unreadable.isEmpty, "bundle path escape")

        guard let list = store.document.node("Feed-answers"), let host = store.definition(for: "Feed"),
              let owner = store.definition(for: "Answer"), let box = store.definition(for: "Box")?.blueprint,
              let select = owner.onSelect, let key = owner.onKey else { throw Failure(description: "Missing placements") }
        try check(store.document.parent(of: list.id)?.id == "Box-box", "nested slot")
        try check(list.children.contains { $0.itemSettings.height == 53 }, "custom template")
        let cloned = box.instantiated(as: "second")
        try check(cloned.children.first?.props?["linked"]?.string == "second-list1" &&
            cloned.children.last?.listSettings.inputs["query"] == "second$query", "scoped references")
        let twins = LayoutDocument(root: [box.instantiated(as: "left"), cloned])
        let inputs = LayoutStore.providerInputs(in: twins, components: defs) { $0 }
        try check(inputs["Feed#left-list1"]?["query"]?.string == "left$query" &&
            inputs["Feed#second-list1"]?["query"]?.string == "second$query", "instance isolation")
        try check(twins.linkedList(for: cloned.children[0])?.id == "second-list1", "compound keyboard owner")
        var extra = owner
        extra.placements = [SlotPlacement(slot: "tools", node: LayoutNode(id: "box", type: "Panel"))]
        var withExtra = store.document
        let rejected = withExtra.place([extra], style: "desk")
        try check(rejected.isEmpty && withExtra.node("Box-box") != nil && withExtra.node("Answer-box") != nil, "placement collision")
        withExtra.remove("Answer-box")
        _ = withExtra.place([extra], style: "desk")
        try check(withExtra.node("Answer-box") == nil, "user removal")
        var moved = store.document
        moved.update("rail") { $0.layout.width = 289 }
        try store.save(moved)
        _ = try await store.applyFeatureSetup(features: [], styleID: "desk")
        try check(store.document.node("rail")?.layout.width == 289, "setup overwrote manual edit")
        for action in ["openPage", "closePage", "switchProfile", "newPage", "submitAddress", "navigatePage", "resetLayout", "togglePermission"] {
            try check(!AriaSDK.Policy.isAllowed(action, origin: .pageEvent) && AriaSDK.Policy.isAllowed(action, origin: .userKey), "action origin")
            try check(AriaSDK.Policy.denialReason(action, origin: .lifecycle, callerComponent: "Box", callerUses: ["pages"]) != nil,
                      "unbounded lifecycle action")
        }
        // Open detector permission & target action security boundary.
        let customDetector = PageContentScripts.Detector(rawValue: "codeBlockDetector")
        try check(AddonPermission(raw: "site-script:codeBlockDetector") == .detector(customDetector), "open detector permission")
        try check(customDetector.accepts("target") && customDetector.accepts("targetHide") && !customDetector.accepts("autofill") && !customDetector.accepts("submitted"),
                  "detector message trust boundary")
        try check(AriaSDK.Policy.isAllowed("pageTargetAction", origin: .userAction)
                  && !AriaSDK.Policy.isAllowed("pageTargetAction", origin: .userKey)
                  && !AriaSDK.Policy.isAllowed("pageTargetAction", origin: .pageEvent)
                  && AriaSDK.Policy.requiredSection(for: "pageTargetAction") == "page", "pageTargetAction policy")
        let customAnchor = PanelSettings.PageAnchor.custom("code")
        var customSettings = PanelSettings()
        customSettings.title = "Code"
        customSettings.anchor = customAnchor
        customSettings.alwaysShowing = true
        let customPanel = LayoutNode(id: "code-panel", type: "Panel", layout: Placement(left: 380, top: 68, width: 120, height: 32),
                                     panel: customSettings)
        let customPlaced = PageContentLayout.target(LayoutDocument(root: [customPanel]), anchor: customAnchor,
                                                    target: CGRect(x: 40, y: 40, width: 400, height: 240), placement: .corner,
                                                    page: CGRect(x: 0, y: 0, width: 800, height: 600), window: CGSize(width: 800, height: 600),
                                                    natural: { _ in .zero })
        try check(customPlaced != nil, "custom detector anchor placement")
        let runtime = ComponentRuntime()
        let early = runtime.beginRequest("Widget", key: "query")
        let latest = runtime.beginRequest("Widget", key: "query")
        try check(!runtime.finishRequest("Widget", key: "query", ticket: early) &&
                   runtime.finishRequest("Widget", key: "query", ticket: latest), "stale service result won")
        var flow = PanelSettings()
        flow.flow = .vertical
        flow.spacing = 4
        let stack = LayoutNode(id: "parent", type: "Panel", layout: Placement(left: 0, top: 0, width: 200, height: 200), panel: flow,
            children: [LayoutNode(id: "button", type: "Switch", role: .button, layout: Placement(height: 32)),
                       LayoutNode(id: "hide", type: "Text", layout: Placement(height: 24)),
                       LayoutNode(id: "content", type: "Text")])
        let frames = WindowFrames(LayoutDocument(root: [stack]), in: CGRect(x: 0, y: 0, width: 800, height: 600),
                                  hidden: ["hide"]) { _ in .zero }
        try check(frames.frames["content"] == CGRect(x: 0, y: 36, width: 200, height: 164), "non-visible flow")
        let document = store.document
        var input = RenderInput(sources: LayoutStore.renderSources(store.sources, in: document, components: defs),
            props: LayoutStore.renderProps(in: document, components: defs), state: RuntimeState())
        input.actionSources = store.sources
        input.inputs = LayoutStore.providerInputs(in: document, components: defs) { $0 == "question" ? "42" : "" }
        var arranged = document
        arranged.update("rail") { $0.panel?.layoutProvider = "Pattern" }
        input.addArrangements(in: arranged, hidden: [], components: defs)
        await runtime.update(input)
        try await wait("worker") { runtime.settled }
        try check(runtime.errors.isEmpty, "\(runtime.errors)")
        try check(runtime.arrangements["rail"]?.first?.width == 0.7, "worker custom arrangement")
        let rows = Contributions.rows(list: list, host: host, components: defs, items: runtime.items)
        try check(rows.count == 1 && rows[0]["id"]?.string == "Answer:id" && rows[0]["title"]?.string == "42", "\(rows)")
        let payload = Contributions.payload(rows[0])
        let instance = LayoutDocument.instanceName("Answer", list.id)
        // A provider has only scoped render jobs. Its global commands must also work
        // without an unscoped tree, and must never replay anonymous button closures.
        guard let clear = owner.handles["answer.clear"] else { throw Failure(description: "missing command") }
        try check(input.sources["Answer"] == nil, "global provider rendered")
        let global = await runtime.call("Answer", clear)
        let undisplayed = await runtime.call("Answer", PieceAction(kind: .fn, index: 0))
        try check(global.first?.arg?.bool == true && undisplayed.isEmpty, "unrendered named handler")
        let actions = await runtime.call(instance, select, event: payload)
        let keys = await runtime.call(instance, key, event: "tab", keyItem: payload)
        try check(actions.first?.arg?.string == "id" && keys.first?.arg?.string == "value", "action ownership")
        var disabled = list
        disabled.list?.disabledProviders = ["Answer"]
        let fallback = Contributions.rows(list: disabled, host: host, components: defs, items: runtime.items)
        try check(fallback.count == 1 && fallback[0]["kind"]?.string == "base", "disabled provider")
        runtime.reset()
        try check(!runtime.settled && runtime.items.isEmpty, "reset")
        await runtime.update(input)
        try await wait("render after reset") { runtime.items[instance] != nil }
        // Dropping the offscreen sandbox host (as when WebKit terminates/reloads its WebContent process)
        // must automatically reload the sandbox and resend the worker prelude instead of leaving lists empty.
        _ = try await ScriptSandbox.shared.engine.evaluateJavaScript("delete globalThis.__ariaSandbox")
        runtime.reset()
        await runtime.update(input)
        try await wait("render after dropped sandbox host") { runtime.items[instance] != nil && runtime.errors.isEmpty }
        ScriptSandbox.shared.webViewWebContentProcessDidTerminate(ScriptSandbox.shared.engine)
        runtime.reset()
        await runtime.update(input)
        try await wait("render after webContent termination") { runtime.items[instance] != nil && runtime.errors.isEmpty }
        let service = AddonRuntime.shared
        do {
            _ = try await service.callFromComponent("Feed", windowID: "w", profile: ProfileStore.shared.activeProfileID,
                contract: "ui.example", range: "^1", method: "echo", payload: "hello", origin: .lifecycle)
            throw Failure(description: "write contract callable automatically")
        } catch is AddonRuntimeError {}
        let reply = try await service.callFromComponent("Feed", windowID: "w", profile: ProfileStore.shared.activeProfileID,
                                                        contract: "ui.example", range: "^1", method: "echo", payload: "hello")
        try check(reply["value"]?.string == "hello" && reply["caller"]?["component"]?.string == "Feed", "public bridge")
        for contract in ["storage", "ui.example"] {
            do {
                _ = try await service.callFromComponent("Feed", windowID: "w", profile: ProfileStore.shared.activeProfileID,
                                                         contract: contract, range: "^2", method: "echo", payload: nil)
                throw Failure(description: "private or incompatible service")
            } catch is AddonRuntimeError {}
        }
        service.setAddonEnabled("Public", enabled: false)
        await service.waitUntilReady()
        try check(!service.hasProvider(for: "ui.example"), "disabled service survived")
        service.setAddonEnabled("Public", enabled: true)
        await service.waitUntilReady()
        try check(service.hasProvider(for: "ui.example"), "service did not restart")
        service.setSafeMode(true)
        await service.waitUntilReady()
        try check(service.activeProviders.values.allSatisfy { $0 == ServiceContract.native }, "safe mode")
        service.setSafeMode(false)
        await service.waitUntilReady()
        try check(service.hasProvider(for: "ui.example"), "service did not return after safe mode")
        print("✓ independent shell, nested slots, scoped bindings, worker routing, templates, public services and Safe Mode")
        var edited = document
        edited.update(list.id) { $0.children.removeAll { $0.itemSettings.kind == "Answer__value" } }
        try store.save(edited)
        edited.installTemplates(defs)
        try check(store.document == edited, "deleted row restored")
        try store.save(document, debounceDisk: true)
        try JSONEncoder().encode(LayoutDocument.recovery).write(to: store.configURL, options: .atomic)
        store.acceptExternalEdit()
        let files = try FileManager.default.contentsOfDirectory(atPath: store.directory.path)
        try check(store.document == .recovery && files.contains { $0.hasPrefix("ui-config.local-") }, "conflicting draft")
        try Data("{".utf8).write(to: store.configURL, options: .atomic)
        store.acceptExternalEdit()
        try check(store.hasConfigReadError, "invalid config")
        try store.save(document, allowOverwriteAfterBackup: true)
        try check(try LayoutDocument.read(from: store.configURL) == document, "recovery")
        for name in samples.keys { try FileManager.default.removeItem(at: store.addonsURL.appendingPathComponent(name + ".js")) }
        store.reloadComponents(force: true)
        try store.save(.recovery)
        print("✓ external edit conflict, local draft, invalid file recovery, deleted template")
    }

    static func testCatalog(_ store: LayoutStore, _ browser: BrowserState) async throws {
        let catalog = AddonCatalogStore.shared.catalog!
        let features = catalog.features.map(\.id).filter { $0 != "claudeCode" }
        try check(catalog.styles?.map(\.id) == ["sidebar", "topbar"], "unexpected preset list")
        try check(catalog.features.allSatisfy { !$0.usage(for: []).isEmpty }, "missing basic add-on usage")
        let split = catalog.feature("split")!
        try check(split.usage(for: ["tabs"]).count == split.usage(for: []).count + 1 &&
                  split.usage(for: []).allSatisfy { $0.when == nil }, "conditional split gesture")
        for horizontal in [true, false] {
            let rects = [CGRect(x: 0, y: 0, width: 100, height: 40)]
            func drop(_ p: CGFloat, targets: Set<Int> = [0]) -> ListDropTarget {
                .resolve(CGPoint(x: horizontal ? p * 100 : 50, y: horizontal ? 20 : p * 40),
                         rects: rects, horizontal: horizontal, targets: targets)
            }
            try check(drop(0.5) == .row(0) && drop(0.1) == .gap(0) && drop(0.9) == .gap(1) &&
                      drop(0.4, targets: []) == .gap(0), "drop zones on row or column")
        }
        print("✓ conditional usage and horizontal and vertical drop targets")
        let recommended = catalog.features.filter { $0.recommended == true }.map(\.id)
        let blank = LayoutStyle.recovery.id
        try check(catalog.starterFeatureIDs(for: blank).isEmpty && catalog.starterFeatureIDs(for: "local").isEmpty,
                  "scratch or local shell inherited recommendations")
        let empty = try await store.applyFeatureSetup(features: [], styleID: blank)
        await AddonRuntime.shared.waitUntilReady()
        try check(empty.isEmpty && store.currentFeatures.isEmpty && store.document == .recovery &&
                  store.userComponents.allSatisfy(\.isNative), "scratch installed a package or preset")
        let sharedBlank = try SharedSetup.read(SharedSetup.export(from: store))
        try check(sharedBlank.style == blank && sharedBlank.inventory.isEmpty, "blank setup needs a shell")
        var custom = store.document
        custom.update("location") { $0.layout.height = 31 }
        try store.save(custom)
        try await store.applyFeatureSetup(features: ["video", "tabs"], styleID: blank)
        try check(store.document.pagePanels.count == 1 && store.document.node("location")?.layout.height == 31 &&
                  store.definition(for: "PageTabs") != nil && store.document.node("tabs") == nil &&
                  store.userComponents.allSatisfy { $0.shell == nil }, "custom setup replaced an edit or loaded a shell")
        try await store.applyFeatureSetup(features: [], styleID: blank)
        try check(store.document.pagePanels.isEmpty && store.document.node("location")?.layout.height == 31,
                  "scratch reconfiguration left a disabled overlay or removed a manual edit")
        print("✓ empty, editable and shareable scratch layout without a shell")
        try check(catalog.features.filter { $0.requiredForSetup == true }.map(\.id) == ["pages"],
                  "only Web Pages should be automatic")
        for style in catalog.styles ?? [] {
            let starter = SetupSelection(catalog: catalog, initial: catalog.starterFeatureIDs(for: style.id))
            try check(starter.enabled == ["organize", "address", "saved", "visits", "files", "signins", "identity"] &&
                      starter.selected == Set(recommended).union(["pages"]), "preset default systems")
            try await store.applyFeatureSetup(features: starter.selected.sorted(), styleID: style.id)
            try check(store.document.node("tabs") != nil && store.document.node("bookmarks") != nil &&
                      store.document.node("downloads-list") != nil, "preset missing default controls")
            let failures = try await store.applyFeatureSetup(features: [], styleID: style.id)
            await AddonRuntime.shared.waitUntilReady()
            try check(failures.isEmpty && store.currentFeatures == ["pages"] && store.document.webView != nil &&
                      store.definition(for: "WebPages") != nil && store.definition(for: "PageTabs") == nil,
                      "empty selection should install only Web Pages with \(style.id)")
        }
        let install = try await store.applyFeatureSetup(features: recommended, styleID: "sidebar")
        await AddonRuntime.shared.waitUntilReady()
        let essentials = Set(store.userComponents.map(\.type))
        try check(install.isEmpty && store.componentErrors.isEmpty && store.document.webView != nil &&
                  Set(store.currentFeatures) == Set(recommended).union(["pages"]) &&
                  essentials.isSuperset(of: ["WebPages", "PageTabs", "SavedSites", "DownloadShelf", "Suggestions", "HistoryMatches"]) &&
                  essentials.isDisjoint(with: ["Notebook", "PageCanvas"]), "essential package selection \(essentials)")
        try await checkFeatureChanges(store, recommended: recommended)
        let current = store.document
        let bytes = try Data(contentsOf: store.configURL)
        AddonRuntime.shared.setSafeMode(true)
        await AddonRuntime.shared.waitUntilReady()
        try check(store.document == .recovery && store.userComponents.allSatisfy(\.isNative) &&
                  store.recoveryBindings.count == 4 && store.canAnswer("editAddress"), "Safe Mode controls")
        try check((try? store.save(.recovery)) == nil && (try? Data(contentsOf: store.configURL)) == bytes,
                  "Safe Mode replaced the saved document")
        AddonRuntime.shared.setSafeMode(false)
        try await wait("recovery exit") { store.userComponents.contains { $0.type == "WebPages" } }
        try check(store.document == current, "recovery dropped the user's layout")
        print("✓ recommended packages, Safe Mode address and page, saved layout restored")
        for style in catalog.styles ?? [] {
            let failures = try await store.applyFeatureSetup(features: features, styleID: style.id)
            try check(failures.isEmpty && store.componentErrors.isEmpty, "\(failures) \(store.componentErrors)")
            var layout = store.document
            try layout.validate()
            if style.id == "sidebar" {
                try check(Set(layout.allNodes.compactMap(\.slot)).isSuperset(of: ["sidebar.header", "sidebar.body", "sidebar.footer"]),
                          "missing editable sidebar slots")
                let keybinds = KeybindStore.shared
                let bindings = keybinds.componentBindings(in: store.activeDefinitions)
                guard let find = bindings.first(where: { $0.action.kind == .command && $0.action.target == "find" }),
                      let panel = bindings.first(where: { LayoutDocument.panelID($0.component) != nil && $0.shortcut == find.shortcut })
                else { throw Failure(description: "missing Find bindings") }
                try check(KeybindStore.canShare(find, panel, in: layout), "panel + command collision")
                keybinds.rebind(find, to: "cmd+opt+ctrl+f", among: bindings, in: layout)
                let changed = keybinds.componentBindings(in: store.activeDefinitions).filter { $0.component == find.component }
                try check(FeatureUsage.shortcutLabel(["cmd+f"], bindings: changed) == "⌃⌥⌘F", "usage ignored custom binding")
                keybinds.rebind(find, to: nil, among: bindings, in: layout)
                try check(keybinds.validationError == nil, "restore shared key")
            }
            let components = store.userComponents
            if ["topbar", "sidebar"].contains(style.id) {
                try check(layout.pagePanels.count == 2, "page overlays \(layout.pagePanels.map(\.id))")
                try check(layout.node("tabs")?.listSettings.provider == "PageTabs" &&
                          layout.node("bookmarks")?.listSettings.provider == "SavedSites" &&
                          layout.node("downloads-list")?.listSettings.provider == "DownloadShelf", "default provider")
                let configured = store.styles.first { $0.id == style.id }!
                let blank = try store.layout(style: configured, features: [])
                if style.id == "sidebar" {
                    try check(blank.node("address-suggestions") == nil && blank.node("simple-address") != nil &&
                              blank.node("address-panel")?.layout.height == 46 && layout.node("simple-address") == nil,
                              "sidebar without suggestions must keep its own address input")
                }
                try check(blank.webView != nil && blank.node("tabs") == nil &&
                          blank.allNodes.contains { $0.props?["content"]?.string == "address" }, "minimal selection")
            }
            // Activity is now a manually placed panel, independent of either preset.
            guard let activity = store.definition(for: "ActivityFeed")?.blueprint else {
                throw Failure(description: "missing Activity panel")
            }
            layout.root.append(activity.instantiated(as: "my-activity"))
            layout.installTemplates(components)
            try layout.validate()
            let runtime = ComponentRuntime()
            browser.beginAddress(.newPage, text: "127")
            var input = RenderInput(sources: LayoutStore.renderSources(store.sources, in: layout, components: components),
                                    props: LayoutStore.renderProps(in: layout, components: components),
                                    state: browser.addonState(isDefaultBrowser: false, isDark: false,
                                                              uses: Set(components.flatMap(\.uses))))
            input.inputs = LayoutStore.providerInputs(in: layout, components: components) { browser.inputValue($0) }
            await runtime.update(input)
            try await wait("catalog worker") { runtime.settled }
            try check(runtime.errors.isEmpty, "worker \(runtime.errors)")
            for (list, host) in LayoutStore.providedLists(in: layout, components: components) {
                let rows = Contributions.rows(list: list, host: host, components: components, items: runtime.items)
                if host.type == "PageTabs" { try check(rows.count == browser.pages.open.count, "tab projection") }
                if host.type == "ActivityFeed" {
                    let kinds = Set(list.children.filter(\.isItem).map(\.itemSettings.kind))
                    try check(kinds.isSuperset(of: ["quiet", "notice", "SoundCards__sound", "DuplicateCards__duplicate"]),
                              "incomplete activity templates")
                    try check(rows.count == 1 && rows.first?["kind"]?.string == "quiet", "unexpected activity")
                }
                if host.type == "Suggestions" {
                    try check(rows.contains { $0["_source"]?.string == "TabMatches" }, "missing match \(rows)")
                    for row in rows {
                        try check(list.item(for: row)?.itemSettings.kind == row["kind"]?.string, "unbound row")
                    }
                }
            }
            browser.endAddress()
            print("✓ \(style.id) via signed catalog, \(layout.allNodes.count) nodes, \(input.sources.count) render jobs")
        }
        // A custom panel can host the independent page list without a preset.
        let railID = "PageStacks-stacks"
        let bare = try await store.applyFeatureSetup(features: ["stacks"], styleID: blank)
        try check(bare.isEmpty && store.definition(for: "PageTabs") == nil && store.definition(for: "Suggestions") == nil,
                  "selected features leaked")
        var layout = store.document
        var panel = LayoutNode(id: "custom-panel", type: "Panel", layout: Placement(left: 0, top: 42, width: 246, height: 360),
                               panel: PanelSettings(title: "My lists"))
        panel.slot = "navigation.pages"
        layout.root.append(panel)
        let groups = store.userComponents
        let runtime = ComponentRuntime()
        try check(layout.place(groups, style: blank).isEmpty, "custom panel rejected stack")
        layout.installTemplates(groups)
        try check(layout.node(railID + "-filter")?.props?["linked"]?.string == railID + "-pages",
                  "lost filter reference")
        let id = browser.focusedPage!.id.uuidString
        let list = layout.node(railID + "-pages")!
        let host = store.definition(for: "PageStacks")!
        let instance = LayoutDocument.instanceName(host.type, list.id)
        var input = RenderInput(sources: LayoutStore.renderSources(store.sources, in: layout, components: groups),
            props: LayoutStore.renderProps(in: layout, components: groups),
            state: browser.addonState(isDefaultBrowser: false, isDark: false, uses: ["pages", "inputs"]))
        input.inputs = LayoutStore.providerInputs(in: layout, components: groups) { $0 == railID + "$filter" ? "Research" : "" }
        await runtime.update(input)
        try await wait("standalone stack list") { runtime.settled }
        let rows = Contributions.rows(list: list, host: host, components: groups, items: runtime.items)
        guard let row = rows.first(where: { $0["kind"]?.string == "assign" }), let select = host.onSelect else {
            throw Failure(description: "no assign row \(runtime.errors) \(rows)")
        }
        let commands = await runtime.call(instance, select, event: Contributions.payload(row))
        try check(commands.first?.target == "pageMetadata" && commands.first?.arg?["id"]?.string == id &&
                  commands.first?.arg?["value"]?.string == "Research", "stack assignment")
        let standard = try await store.applyFeatureSetup(features: ["tabs"], styleID: blank)
        try check(standard.isEmpty && store.definition(for: "PageStacks") == nil && store.definition(for: "PageTabs") != nil,
                  "page list replacement")
        let full = try await store.applyFeatureSetup(features: features, styleID: "topbar")
        try check(full.isEmpty && store.document.node("tabs") != nil, "restoring optional features")
        print("✓ standalone stack assignments in a custom panel, independent list replacement")
        await AddonRuntime.shared.waitUntilReady()
        try check(store.definition(for: "Session") != nil && AddonRuntime.shared.hasProvider(for: "storage"),
                  "active packages \(AddonRuntime.shared.activeProviders)")
        func shelf(_ method: String, _ payload: AnyJSON = .null) async throws -> [AnyJSON] {
            let read = method == "list"
            let result = try await AddonRuntime.shared.callFromComponent("ReadingShelf#reader", windowID: browser.eventWindowID,
                profile: browser.activeProfileID, contract: "shelf", range: "^1",
                method: read ? "state" : method, payload: payload, origin: read ? .lifecycle : .userKey)
            return result["entries"]?.array ?? []
        }
        let url = AnyJSON(CommandLine.arguments[1])
        let saved = try await shelf("save", ["title": "Example", "url": url])
        let read = try await shelf("list")
        try check(saved.count == 1 && saved == read && read.first?["title"]?.string == "Example", "shelf service save/read")
        let updated = try await shelf("save", ["title": "Updated", "url": url])
        try check(updated.count == 1 && updated.first?["title"]?.string == "Updated", "duplicate shelf entry")
        let removed = try await shelf("remove", url)
        try check(removed.isEmpty, "shelf delete")
        print("✓ service-backed reading list via UI contracts and profile storage")
    }
    // Route only process-local events to the test window, without activating Aria over the user's apps.
    final class ProbeWindow: NSWindow {
        override var isKeyWindow: Bool { true }
    }

    static func testVideoFullscreen() async throws {
        LayoutStore.shared.skipFeatureSetup()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 840, height: 540),
                              styleMask: [.titled, .resizable, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: BrowserWindowView(externalURLRouter: .shared))
        window.center()
        window.makeKeyAndOrderFront(nil)
        defer { window.close() }
        try await wait("fullscreen window") { BrowserWindowCoordinator.shared.browsers.first?.hasLoadedStartupData == true }
        let model = BrowserWindowCoordinator.shared.browsers.first!
        let url = URL(string: CommandLine.arguments[1])!
        let web = model.openKernelPage(url: url, background: false).webView
        try await wait("fullscreen fixture") { web.window === window && web.url == url && !web.isLoading }
        try await Task.sleep(for: .milliseconds(300))
        _ = try await web.evaluateJavaScript(#"""
            document.body.innerHTML = '<main><video muted playsinline></video></main>';
            const video = document.querySelector('video'), canvas = document.createElement('canvas');
            const ctx = canvas.getContext('2d');
            setInterval(() => { ctx.fillStyle = "teal"; ctx.fillRect(0,0,300,150);
                ctx.fillStyle = "white"; ctx.fillText(Date.now(),10,50); }, 40);
            video.srcObject = canvas.captureStream(25);
            void 0;
            """#)
        let host = web.superview
        let originalSize = web.bounds.size
        for target in ["video", "main"] {
            _ = try await web.evaluateJavaScript("""
                document.onclick = () => {
                    video.play();
                    document.querySelector('\(target)').requestFullscreen();
                };
                void 0;
                """)
            let point = web.convert(NSPoint(x: 50, y: 50), to: nil)
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                    eventNumber: 1, clickCount: 1, pressure: 1)!
                if type == .leftMouseDown { web.mouseDown(with: event) } else { web.mouseUp(with: event) }
            }
            try await wait("enter fullscreen") { web.fullscreenState == .inFullscreen && model.isElementFullscreenActive }
            // The DOM can still report fullscreen after a new pane has stolen the web view.
            guard let fullscreen = web.window, fullscreen !== window, host?.window === window else {
                throw Failure(description: "Fullscreen lost its WebKit window or original pane")
            }
            host?.superview?.needsLayout = true
            window.contentView?.layoutSubtreeIfNeeded()
            try check(web.bounds.size == fullscreen.contentView?.bounds.size, "Fullscreen resized to tab bounds")
            let start = try await web.evaluateJavaScript("video.currentTime") as? Double
            try await Task.sleep(for: .milliseconds(350))
            let end = try await web.evaluateJavaScript("video.currentTime") as? Double
            try check(web.window === fullscreen && (end ?? 0) > (start ?? 0), "Lost fullscreen playback")
            _ = try await web.evaluateJavaScript("void document.exitFullscreen()")
            try await wait("return to original pane") {
                !web.isElementFullscreenTransitionActive && web.window === window &&
                    web.superview === host && web.bounds.size == originalSize
            }
        }
        print("✓ video and player fullscreen, playback, pane restoration")
    }

    static func testWindow() async throws {
        let listener = LayoutStore.shared.addonsURL.appendingPathComponent("ObserveSettings.js")
        // Exercise the tab provider's real drop action through the hosted window without
        // moving the system pointer. Geometry is covered separately in testCatalog.
        guard let tabs = LayoutStore.shared.sources["PageTabs"] else { throw Failure(description: "Missing tabs") }
        let fixture = tabs.replacingOccurrences(of: "export default defineComponent(", with: "const tabs = defineComponent(") + #"""

        export default defineComponent({
          name: "TestTabDrop", uses: ["pages", "bookmarks"], opensAs: "none",
          keys: {
            "cmd+ctrl+opt+j"(aria, state, local) {
              const rows = tabs.items({}, state).slice(-3);
              if (rows.length === 3 && rows[0].acceptsDrop) {
                tabs.drop(aria, state, local, { text: rows[2].drag, before: null, onto: rows[0].id });
              }
            },
          },
        });
        """#
        try fixture.write(to: listener.deletingLastPathComponent().appendingPathComponent("TestTabDrop.js"),
                          atomically: true, encoding: .utf8)
        try #"""
        export default defineAddon({
          name: "ObserveSettings", permissions: ["browser","events"],
          provides: { fixture: "1.0.0" }, requires: { "browser.settings": "^1" },
          setup({kernel}) {
            let windows = [];
            kernel.events.on("service.browser.settings", e => { if (e.windowId) windows.push(e.windowId); });
            return { fixture: { changes: () => windows } };
          }
        });
        """#.write(to: listener, atomically: true, encoding: .utf8)
        LayoutStore.shared.reloadComponents(force: true)
        for review in LayoutStore.shared.pendingApprovals { LayoutStore.shared.approve(review) }
        await AddonRuntime.shared.waitUntilReady()
        let url = URL(string: CommandLine.arguments[1])!
        let window = ProbeWindow(contentRect: NSRect(x: 0, y: 0, width: 1080, height: 740),
                                 styleMask: [.titled, .resizable, .closable], backing: .buffered, defer: false)
        let before = BrowserWindowCoordinator.shared.browsers.map(ObjectIdentifier.init)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: BrowserWindowView(externalURLRouter: .shared))
        window.orderBack(nil)
        defer { window.close() }
        func press(_ key: String, _ code: UInt16, _ flags: NSEvent.ModifierFlags = [.command, .option]) {
            let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: code)!
            NSApp.sendEvent(event)
        }
        func newBrowser() -> BrowserState? {
            BrowserWindowCoordinator.shared.browsers.first { !before.contains(ObjectIdentifier($0)) }
        }
        try await wait("hosted window") { newBrowser()?.hasLoadedStartupData == true }
        let model = newBrowser()!
        let originalEngine = model.searchEngine
        let replacement = BrowserSearchEngine.allCases.first { $0 != originalEngine }!
        try await Task.sleep(for: .milliseconds(250))
        let priorEvents = try await AddonRuntime.shared.call(contract: "fixture", method: "changes").array?.count ?? 0
        _ = try await AddonRuntime.shared.callFromComponent("SelectEngine", windowID: model.eventWindowID,
            profile: model.activeProfileID, contract: "browser.settings", range: "^1", method: "setSearchEngine",
            payload: AnyJSON(replacement.rawValue), uses: ["settings"], browser: model)
        try await Task.sleep(for: .milliseconds(350))
        let signalled = try await AddonRuntime.shared.call(contract: "fixture", method: "changes").array ?? []
        try check(model.searchEngine == replacement && signalled.dropFirst(priorEvents).contains(AnyJSON(model.eventWindowID)),
                  "native change never reached service subscriber")
        model.setSearchEngine(originalEngine)
        print("✓ native settings change reaches an independent service listener")
        func enter(_ text: String) async throws {
            try await wait("address editor ready") {
                guard let field = window.firstResponder as? NSTextView else { return false }
                return field.isFieldEditor && field.string == (model.address.preview ?? model.address.text)
            }
            guard let editor = window.firstResponder as? NSTextView else { throw Failure(description: "Lost field editor") }
            editor.insertText(text, replacementRange: NSRange(location: 0, length: (editor.string as NSString).length))
            try await wait("native input \(text)") { model.address.isEditing && model.address.text == text }
        }
        let source = model.openKernelPage(url: url, background: false)
        // Each background page inserts immediately after the source.
        let dragged = model.openKernelPage(url: url.appendingPathComponent("dragged"), background: true)
        let other = model.openKernelPage(url: url.appendingPathComponent("unrelated"), background: true)
        try check(model.pages.open.suffix(3).map(\.id) == [source.id, other.id, dragged.id], "drop fixture order")
        try await wait("source in window") { source.webView.window === window && !source.webView.isLoading && source.webView.url == url }
        try await Task.sleep(for: .milliseconds(300))
        press("j", 38, [.command, .option, .control])
        try await wait("tab drop opens Split View") { model.pages.workspace == "SplitView" }
        try await wait("drop mounts nonadjacent pair") {
            model.pages.visible == [source.id, dragged.id] && dragged.webView.window === window
        }
        model.focusPage(id: dragged.id)
        try await Task.sleep(for: .milliseconds(250))
        try check(model.pages.visible == [source.id, dragged.id], "tab drop pair lost on focus")
        press("s", 1)
        try await wait("leave explicit split") { model.pages.workspace == nil }
        model.focusPage(id: source.id)
        model.closePage(id: dragged.id)
        try await wait("single page after drop") { model.pages.visible == [source.id] }
        print("✓ tab drop handler mounts the selected nonadjacent pages and keeps their order")
        press("s", 1)
        try await wait("split shortcut") { model.pages.workspace == "SplitView" }
        try await wait("split mounted") { source.webView.window === window && other.webView.window === window &&
            model.pages.visible == [source.id, other.id] && other.webView.frame.width > 300 }
        let firstRect = source.webView.convert(source.webView.bounds, to: nil)
        let secondRect = other.webView.convert(other.webView.bounds, to: nil)
        try check(abs(firstRect.width - secondRect.width) < 2 && firstRect.maxX <= secondRect.minX + 1, "split frames")
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = NSEvent.mouseEvent(with: type, location: NSPoint(x: secondRect.midX, y: secondRect.midY),
                modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
            NSApp.sendEvent(event)
        }
        try await wait("click changes focused pane") {
            model.focusedPageID == other.id && other.webView.isFocusedPane && !source.webView.isFocusedPane
        }
        try check(model.pages.visible == [source.id, other.id], "focus changed pane order")
        press("l", 37, .command)
        try await wait("address shortcut") { model.address.isEditing && model.address.pageID == other.id }
        try await wait("address focus") { window.firstResponder is NSTextView }
        try await enter("127")
        try await Task.sleep(for: .milliseconds(320))
        press("\u{f701}", 125, [])
        try await wait("arrow key preview") { model.address.preview?.contains("127") == true }
        try check(model.address.text == "127", "preview changed query")
        press("\u{f700}", 126, [])
        try await wait("arrow off row") { model.address.preview == nil }
        try await enter("6*7")
        press("\u{f701}", 125, [])
        try await wait("calculator selected") { model.listSelection.values.contains("Calculator:calculation") }
        press("\t", 48, [])
        try await wait("calculator completion") { model.address.text == "42" && model.listSelection.isEmpty }
        press("\u{1b}", 53, [])
        try await wait("escape") { !model.address.isEditing }
        model.focusPage(id: source.id)
        press("f", 3)
        try await wait("follower active") { model.pages.workspace == "Follower" && model.pages.links["click"] == .background }
        let request = URLRequest(url: url.appendingPathComponent("one"))
        try check(model.routeLink(request, from: source, flags: []), "follower first link")
        let target = model.pages.open[model.pages.open.firstIndex { $0.id == source.id }! + 1]
        try await wait("new follower child") { model.pages.adjacent == target.id && target.webView.window === window }
        try check(model.routeLink(URLRequest(url: url.appendingPathComponent("two")), from: source, flags: []), "follow link")
        try await wait("reuse follower") { target.webView.url?.path == "/two" }
        try check(other.url?.path == "/unrelated" && source.url == url && model.focusedPageID == source.id, "overwrote unrelated page")
        press("g", 5)
        try await wait("comparison grid") { model.pages.workspace == "CompareGrid" && model.pages.visible.count >= 3 }
        press("b", 11)
        try await wait("canvas") { model.pages.workspace == "PageCanvas" && model.pages.visible.count >= 3 }
        try await wait("canvas host") { source.webView.window === window && source.webView.frame.height < 420 }
        try await Task.sleep(for: .milliseconds(300))
        let web = source.webView
        try await wait("canvas handle mask") { web.occlusionRects.contains { $0.contains(NSPoint(x: web.bounds.midX, y: 12)) } }
        let handle = NSPoint(x: web.bounds.midX, y: web.isFlipped ? 12 : web.bounds.height - 12)
        let start = web.convert(handle, to: nil)
        let targetView = window.contentView?.hitTest(start)
        var ancestor = targetView
        var intercepted = false
        while let v = ancestor {
            if v === web { intercepted = true }
            ancestor = v.superview
        }
        try check(targetView != nil && !intercepted, "canvas title hidden by a web view")
        for (kind, dx) in [(NSEvent.EventType.leftMouseDown, CGFloat(0)), (.leftMouseDragged, 8), (.leftMouseDragged, 44), (.leftMouseUp, 44)] {
            let event = NSEvent.mouseEvent(with: kind, location: NSPoint(x: start.x + dx, y: start.y - dx),
                modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 2, clickCount: 1, pressure: 1)!
            NSApp.sendEvent(event)
            try await Task.sleep(for: .milliseconds(40))
        }
        try await wait("canvas native drag") { model.pages.metadata["PageCanvas"]?[source.id.uuidString]?["y"]?.number != nil }
        try await wait("canvas pane moved") {
            let end = web.convert(handle, to: nil)
            return abs(end.x - start.x - 44) < 2 && abs(start.y - end.y - 44) < 2
        }
        press("z", 6)
        try await wait("canvas enlargement") { model.pages.visible == [source.id] }
        press("b", 11)
        try await wait("return to single") { model.pages.workspace == nil && model.pages.visible == [source.id] }
        print("✓ hosted browser, split bounds, click focus, ⌘L, arrow preview, calculator Tab, Escape, follower reuse, grid, canvas drag and zoom, single view")
        press("a", 0)
        try await wait("reference attached") {
            model.pages.workspace == "ReferenceDesk" && model.pages.visible.count == 2 &&
                model.pages.visible.last == source.id && model.pages.adjacent != nil
        }
        model.focusPage(id: other.id)
        try await wait("reference follows focus") {
            model.pages.visible == [other.id, source.id] && model.pages.adjacent == other.id
        }
        model.focusPage(id: source.id)
        try await wait("reference focus") { source.webView.isFocusedPane }
        press("a", 0)
        try await wait("release reference") { model.pages.workspace == nil && model.pages.visible == [source.id] }
        let key = source.id.uuidString
        func isTemporary() -> Bool { model.pageState["channels"]?["temporary@1"]?[key] != nil }
        press("u", 32)
        try await wait("mark temporary") { isTemporary() }
        let captured = model.sessionSnapshot()
        try check(!captured.pages.contains { $0.id == source.id } && captured.pages.contains { $0.id == other.id }
                  && model.focusedPageID == source.id, "temporary page filtering")
        press("u", 32)
        try await wait("re-enroll page") { !isTemporary() && model.sessionSnapshot().pages.contains { $0.id == source.id } }
        print("✓ reference page stays visible across focus, opt-out from session capture and undo")

        // UI worker → contract dispatcher → extension hook → provider → persisted state.
        press("x", 7)
        try await wait("Spaces shortcut and focus") { window.firstResponder is NSTextView }
        guard let spaceField = window.firstResponder as? NSTextView else { throw Failure(description: "No space field") }
        spaceField.insertText("Browser    Research", replacementRange: NSRange(location: 0, length: (spaceField.string as NSString).length))
        try await Task.sleep(for: .milliseconds(200))
        press("\r", 36, [])
        try await wait("Spaces worker submission and hook") {
            AddonRuntime.shared.serviceStorage.records["spaces"]?.state["all"]?.array?.first?["name"] == "Browser Research"
        }
        press("\u{1b}", 53, [])
        try await wait("Spaces overlay dismissed") { window.firstResponder !== spaceField }
        print("✓ Spaces shortcut, native field and Return through consumer, extension hook and independent provider")

        // Open the address list before changing the service. Its independent consumer
        // has to refresh in place, without refocusing or reopening the prompt.
        press("l", 37, .command)
        try await wait("reading list prompt") { model.address.isEditing && window.firstResponder is NSTextView }
        try await enter("@read orchid")
        try await Task.sleep(for: .milliseconds(350))
        let entry = url.appendingPathComponent("orchid").absoluteString
        _ = try await AddonRuntime.shared.callFromComponent("ReadingShelf#reader", windowID: model.eventWindowID,
            profile: model.activeProfileID, contract: "shelf", range: "^1", method: "save",
            payload: ["url": AnyJSON(entry), "title": "Orchid"], origin: .userKey)
        try await Task.sleep(for: .milliseconds(500))
        press("\u{f701}", 125, [])
        try await wait("reading list refreshed") { model.listSelection.values.contains("ShelfMatches:" + entry) }
        press("\u{1b}", 53, [])
        try await wait("reading list dismissed") { !model.address.isEditing }
        print("✓ reading list mutation reaches an open omnibox through a separate contract consumer")
        try await testOverlays(model, tab: source)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("aria-probe-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let download = url.appendingPathComponent("download")
        model.startDownload(URLRequest(url: download), in: source.webView, destinationDirectory: directory)
        try await wait("failed download") { model.downloads.first?.canRetry == true }
        let identifier = model.downloads.first!.id
        model.retryDownload(id: identifier)
        try await wait("retry download") { model.downloads.first?.status == .finished }
        let data = try Data(contentsOf: directory.appendingPathComponent("probe.txt"))
        try check(data == Data("aria probe".utf8) && model.downloads.first?.id == identifier, "file or identity mismatch")
        print("✓ loopback WebKit download, HTTP failure, retry and file contents")
        let store = LayoutStore.shared
        for style in ["sidebar", "topbar"] {
            let revision = AddonRuntime.shared.revision
            let result = try await store.applyFeatureSetup(features: store.currentFeatures, styleID: style)
            try check(result.isEmpty, "switch to \(style)")
            try await wait("layout ready") { !store.needsFeatureSetup && store.hasLoadedComponents && model.pages.links["cmd+shift"] == .foreground }
            try await Task.sleep(for: .milliseconds(280))
            await AddonRuntime.shared.waitUntilReady()
            try check(AddonRuntime.shared.revision == revision, "shell switch restarted services")
            let saved = await model.persistence.loadStartupData()
            let persisted = saved.downloads.filter { $0.id == identifier }
            try check(persisted.count == 1 && persisted.first?.status == .finished &&
                      persisted.first?.receivedBytes == 10, "download after service reload")
            let history = await model.persistence.loadHistorySnapshot(limit: 100)
            try check(history.visits.contains { $0.url == url }, "missing local history after reload")
            let count = model.pages.open.count
            press("t", 17, .command)
            try await wait("new tab field") { model.address.isEditing && window.firstResponder is NSTextView }
            let prompt = style == "sidebar"
            try check(model.pages.open.count == count + (prompt ? 0 : 1) && model.address.mode == (prompt ? .newPage : .navigate),
                      "new tab mode \(style) \(model.address)")
            let destination = url.appendingPathComponent(style)
            try await enter(destination.absoluteString)
            try await Task.sleep(for: .milliseconds(250))
            guard let editor = window.firstResponder as? NSTextView else { throw Failure(description: "Missing address editor") }
            let fieldPoint = editor.convert(CGPoint(x: editor.bounds.midX, y: editor.bounds.midY), to: nil)
            func pageReceivesClick(at point: CGPoint) -> Bool {
                guard let hit = window.contentView?.hitTest(point), let web = model.focusedPage?.webView else { return false }
                return hit === web || hit.isDescendant(of: web)
            }
            if prompt { try check(!pageReceivesClick(at: fieldPoint), "prompt must cover the page") }
            press("\r", 36, [])
            try await wait("Return navigates \(style)") {
                model.focusedPage?.webView.url == destination && model.focusedPage?.webView.isLoading == false && !model.address.isEditing
            }
            let id = model.focusedPage!.id
            try check(model.pages.open.count == count + 1, "new tab count")
            if prompt {
                try await wait("Return dismisses the address panel") { pageReceivesClick(at: fieldPoint) }
                // Selecting the fallback row submits through the suggestion provider.
                // A unique loopback URL keeps the test offline and out of history matches.
                press("t", 17, .command)
                try await wait("second prompt") { model.address.isEditing && window.firstResponder is NSTextView }
                let target = url.appendingPathComponent(UUID().uuidString)
                try await enter(target.absoluteString)
                press("\u{f701}", 125, [])
                try await wait("search row selected") { model.listSelection.values.contains("Suggestions:search") }
                press("\r", 36, [])
                try await wait("search row submits and dismisses the address panel") {
                    model.focusedPage?.webView.url == target && !model.address.isEditing && pageReceivesClick(at: fieldPoint)
                }
                try check(model.pages.open.count == count + 2, "search row must open exactly one tab")
                press("w", 13, .command)
                try await wait("original page after closing result") { model.focusedPageID == id }
                print("✓ Return and search row selection dismiss the prompt and uncover the page")
            }
            press("d", 2, .command)
            try await wait("bookmark association") {
                guard let site = model.bookmarks.first(where: { $0.url == destination }) else { return false }
                return model.pageState["channels"]?["pins@1"]?[id.uuidString]?.string == site.id.uuidString
            }
            try check(model.openWebPages.contains { $0.id == id } && model.bookmarks.contains { $0.url == destination },
                      "bookmark lost live page")
            press("d", 2, .command)
            try await wait("unpin") { model.pageState["channels"]?["pins@1"]?[id.uuidString] == nil }
            press("=", 24, .command)
            try await wait("zoom in") { (model.focusedPage?.pageZoom ?? 1) > 1 }
            press("0", 29, .command)
            try await wait("reset zoom") { model.focusedPage?.pageZoom == 1 }
            let token = model.findFocus
            press("f", 3, .command)
            try await wait("find") { model.findFocus > token }
            press("\u{1b}", 53, [])
            press("w", 13, .command)
            try await wait("closed tab") { model.pages.open.count == count }
            press("t", 17, [.command, .shift])
            try await wait("reopened tab") { model.focusedPageID == id && model.focusedPage?.webView.url == destination }
            press("y", 16, .command)
            try await wait("history page") { model.focusedPage?.url?.host == "history" }
            press("w", 13, .command)
            try await wait("return from history") { model.focusedPage?.url?.host != "history" }
            try await Task.sleep(for: .milliseconds(250))
            press("w", 13, .command)
            try await wait("closed for search") { model.recentlyClosed.first?["id"]?.string == id.uuidString }
            press("l", 37, .command)
            try await wait("closed search prompt") { model.address.isEditing && window.firstResponder is NSTextView }
            try await enter("@closed " + style)
            // Deliberately send keys before the async lookup finishes.
            press("\u{f701}", 125, [])
            if prompt {
                try await wait("closed result") { model.listSelection.values.contains("ClosedMatches:" + id.uuidString) }
            }
            press("\r", 36, [])
            try await wait("restored by search") {
                model.focusedPageID == id && model.focusedPage?.webView.url == destination && !model.address.isEditing
            }
            print("✓ \(style) ⌘T, Return, bookmark, unpin, zoom, Find, close, reopen, History and @closed")
        }
        try await testMountedNotes(window: window, store: store) { press("n", 45) }
    }

    static func testOverlays(_ browser: BrowserState, tab: BrowserPage) async throws {
        let scripts = AddonRuntime.shared.detectorScripts
        try check(scripts["autofillDetector"] != nil && scripts["videoDetector"] != nil, "missing detectors")
        let document = LayoutStore.shared.document.pageOverlayDocument
        let web = tab.webView
        let bounds = web.bounds
        _ = try await web.evaluateJavaScript("""
            document.body.innerHTML = '<input type="password" autocomplete="new-password" style="width:300px;height:32px">' +
              '<video style="display:block;width:360px;height:220px"></video>';
            document.querySelector('input').focus(); true;
            """)
        try await wait("sign-up field detector") { browser.autofillOverlay?.rows.first?.kind == "generate" }
        try await wait("field target state") {
            browser.pageTargets["field"]?.state["isNewPassword"]?.bool == true
                && browser.pageTargets["field"]?.actions.contains(where: { $0.id == "toggleReveal" }) == true
        }
        let rect = browser.autofillOverlay!.rect
        let form = PageContentLayout.autofill(document, field: rect, page: bounds, window: bounds.size,
            rows: [["kind": "generate"]], natural: { _ in .zero })
        try check(form != nil && browser.autofillOverlay?.pageID == tab.id, "field anchor missing")
        _ = try await web.evaluateJavaScript("""
            document.querySelector('input').blur();
            document.dispatchEvent(new MouseEvent('mousemove', {clientX:100, clientY:100})); true;
            """)
        try await wait("video detector") { browser.videoOverlay?.pageID == tab.id && browser.autofillOverlay == nil }
        try await wait("video target state") {
            browser.pageTargets["video"]?.actions.contains(where: { $0.id == "mute" }) == true
        }
        guard let video = browser.videoOverlay, let placement = PageContentLayout.video(document, video: video.rect,
            page: bounds, window: bounds.size, natural: { _ in .zero }) else { throw Failure(description: "video placement") }
        browser.videoControl("faster")
        try await wait("faster") { browser.videoOverlay?.speed == 1.25 }
        let rate = try await web.evaluateJavaScript("document.querySelector('video').playbackRate")
        try check((rate as? Double) == 1.25, "playback rate did not change")
        browser.pageTargetAction(anchor: "video", action: "mute")
        try await wait("video target mute") { browser.pageTargets["video"]?.state["muted"]?.bool == true }
        let muted = try await web.evaluateJavaScript("document.querySelector('video').muted")
        try check((muted as? Bool) == true, "pageTargetAction did not mute video")
        let anchor = PageContentLayout.anchor(of: placement.panel)
        browser.pageContentOverlayHovered(anchor, true)
        _ = try await web.evaluateJavaScript("document.dispatchEvent(new MouseEvent('mousemove', {clientX:2,clientY:2}))")
        try await Task.sleep(for: .milliseconds(1150))
        try check(browser.videoOverlay != nil, "lost a hovered video control")
        browser.pageContentOverlayHovered(anchor, false)
        try await wait("video overlay exit") { browser.videoOverlay == nil }
        print("✓ isolated sign-up field, anchored overlay, playback speed, hover retention and exit")
    }

    // Inspect WebKit’s native modifier handling without allowing a real download.
    @MainActor final class ClickDelegate: NSObject, WKNavigationDelegate {
        var download: Bool?
        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                     decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void) {
            download = action.shouldPerformDownload
            decisionHandler(.cancel)
        }
    }

    static func testLinks(_ browser: BrowserState) async throws {
        let url = URL(string: CommandLine.arguments[1])!
        var events: [String] = []
        browser.onPageEvent = { component, name, _ in events.append(component + "." + name) }
        browser.updateComponentPageScripts([
            ComponentPageScript(id: "first", component: "First", matches: ["<all_urls>"], runAt: .documentEnd,
                                allFrames: false, code: "window.localProbe = 1; aria.emit('ready', 1)"),
            ComponentPageScript(id: "second", component: "Second", matches: ["<all_urls>"], runAt: .documentEnd,
                                allFrames: false, code: """
                if (!window.localProbe) aria.emit("separate", 2);
                window.webkit.messageHandlers.ariaPageEvent.postMessage(JSON.stringify({component:"First",name:"wrong"}));
                """)
        ])
        let source = browser.openKernelPage(url: url, background: false)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 840, height: 400),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let first = BrowserWebContainerView()
        first.isFocusedPane = true
        first.frame = NSRect(x: 0, y: 0, width: 420, height: 400)
        window.contentView!.addSubview(first)
        first.setWebView(source.webView)
        window.orderBack(nil)
        defer { window.close() }
        browser.webViewDidMount(for: source.id)
        try await wait("fixture load") { source.webView.url == url && !source.webView.isLoading }
        try await Task.sleep(for: .milliseconds(300))
        try check(Set(events) == ["First.ready", "Second.separate"], "script isolation \(events)")
        browser.onPageEvent = nil
        browser.updateComponentPageScripts([])
        let count = browser.pages.open.count
        // Unmounted pages defer their loads. Check the actual query destination without contacting a search engine.
        let query = "aria search probe"
        try check(browser.navigateAddress(query, openSearchInNewPage: true) &&
                  browser.pages.open.count == count + 1 && browser.focusedPageID != source.id &&
                  browser.focusedPage?.url == browser.searchEngine.searchURL(for: query) && source.url == url,
                  "panel search replaced the current page")
        let resultID = browser.focusedPageID!
        try check(browser.navigateAddress(url.absoluteString, openSearchInNewPage: true) &&
                  browser.focusedPageID == resultID && browser.focusedPage?.url == url, "direct address opened an extra page")
        try check(browser.navigateAddress(query) && browser.focusedPageID == resultID, "inline search opened an extra page")
        browser.closePage(id: resultID)
        browser.focusPage(id: source.id)
        func click(_ y: CGFloat, flags: NSEvent.ModifierFlags) {
            let web = source.webView
            let point = web.convert(NSPoint(x: 32, y: web.isFlipped ? y : web.bounds.height - y), to: nil)
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: flags,
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                    eventNumber: 1, clickCount: 1, pressure: 1)!
                // Exercise the full window path for ⌘-click. Deliver the other sequences to the
                // hit-tested view so the inactive test window does not swallow modified clicks.
                if flags == .command { window.sendEvent(event) }
                else {
                    let target = window.contentView!.hitTest(point) ?? web
                    if type == .leftMouseDown { target.mouseDown(with: event) } else { target.mouseUp(with: event) }
                }
            }
        }
        let detector = ClickDelegate()
        source.webView.navigationDelegate = detector
        click(40, flags: .option)
        try await wait("Option link observation") { detector.download != nil }
        try check(detector.download == false, "Option was treated as download")
        source.webView.navigationDelegate = source
        click(40, flags: .command)
        try await wait("command click") { browser.pages.open.count == count + 1 }
        let child = browser.pages.open[browser.pages.open.firstIndex { $0.id == source.id }! + 1]
        try check(browser.focusedPageID == source.id && child.url?.path == "/same" && browser.parentPage(of: child.id) == source.id, "background opener")
        click(120, flags: .command)
        try await wait("command click target blank") { browser.pages.open.count == count + 2 }
        try check(browser.focusedPageID == source.id && source.url == url, "source retained")
        let second = BrowserWebContainerView()
        second.frame = NSRect(x: 420, y: 0, width: 420, height: 400)
        window.contentView!.addSubview(second)
        second.setWebView(child.webView)
        browser.webViewDidMount(for: child.id)
        browser.pages.visible = [source.id, child.id]
        browser.pages.links = ["click": .adjacent, "opt": .adjacent]
        try await Task.sleep(for: .milliseconds(220))
        try check(!child.webView.isFocusedPane && source.webView.isFocusedPane, "second mount stole focus")
        click(200, flags: [])
        try await Task.sleep(for: .milliseconds(300))
        let frame = try await source.webView.evaluateJavaScript("document.querySelector('iframe').contentWindow.location.pathname")
        try check((frame as? String) == "/inside" && child.url?.path == "/same" && source.url == url, "frame hijack \(String(describing: frame))")
        browser.pages.links = ["opt": .adjacent]
        click(120, flags: .option)
        try await wait("adjacent routing") { child.webView.url?.path == "/blank" }
        try check(browser.pages.open.count == count + 2 && browser.focusedPageID == source.id, "adjacent tab")
        let plan = WorkspacePlan(panes: [.init(id: source.id, x: 0, y: 0, width: 0.5, height: 1),
                                         .init(id: child.id, x: 0.5, y: 0, width: 0.5, height: 1)], links: nil)
        let ids = Set(browser.openWebPages.map(\.id))
        try check(plan.validated(focused: source.id, available: ids) != nil &&
                  plan.validated(focused: UUID(), available: ids) == nil &&
                  WorkspacePlan(panes: plan.panes + plan.panes, links: nil).validated(focused: source.id, available: ids) == nil, "ownership")
        browser.pages.links = ["cmd+shift": .foreground]
        click(40, flags: [.command, .shift])
        try await wait("shift-command foreground link") { browser.pages.open.count == count + 3 }
        try check(browser.focusedPageID != source.id && browser.focusedPage?.url?.path == "/same" &&
                  browser.parentPage(of: browser.focusedPageID!) == source.id, "foreground link focus")
        browser.closePage(id: browser.focusedPageID!)
        browser.focusPage(id: source.id)
        browser.pages.links = [:]
        click(40, flags: [])
        try await wait("ordinary link") { source.webView.url?.path == "/same" }
        browser.pages.metadata["A"] = [child.id.uuidString: true]
        browser.closePage(id: child.id)
        try check(plan.validated(focused: source.id, available: Set(browser.openWebPages.map(\.id))) == nil &&
                  browser.pages.metadata["A"]?[child.id.uuidString] == nil, "close invalidates plan and metadata")
        print("✓ WebKit ⌘ and ⇧⌘ clicks, iframe, target blank, ⌥ adjacent pane, focus flags, stale plans, close")
    }
}
