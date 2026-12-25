import AppKit
import WebKit
@testable import Aria

extension Probe {
    static func testMountedNotes(window: NSWindow, store: LayoutStore, open: () -> Void) async throws {
        let original = store.document
        var layout = original
        var settings = PanelSettings(title: "Notes")
        settings.alwaysShowing = true
        let panel = LayoutNode(id: "notebook-panel", type: "Panel",
            layout: Placement(left: 20, top: 60, width: 360, height: 310), panel: settings,
            children: [LayoutNode(id: "notebook-inset", type: "Notebook", layout: Placement(left: 0, top: 0, right: 0, bottom: 0))])
        layout.root.append(panel)
        try store.save(layout)
        defer { try? store.save(original) }
        func mounts(_ view: NSView?) -> [WKWebView] {
            guard let view else { return [] }
            if let web = view as? WKWebView, web.url?.scheme == "aria-app", !web.isLoading { return [web] }
            return view.subviews.flatMap { mounts($0) }
        }
        try await wait("embedded Notes panel") { mounts(window.contentView).count == 1 }
        open()
        try await wait("simultaneous page and panel") { mounts(window.contentView).count == 2 }
        let views = mounts(window.contentView)
        try check(views[0].url != views[1].url, "mount origins")
        AddonRuntime.shared.setAddonEnabled("NotesStore", enabled: false)
        await AddonRuntime.shared.waitUntilReady()
        try await wait("unmounted revoked app") { mounts(window.contentView).isEmpty }
        try check(store.document.node("notebook-inset") != nil, "provider removed its placement")
        AddonRuntime.shared.setAddonEnabled("NotesStore", enabled: true)
        await AddonRuntime.shared.waitUntilReady()
        try await wait("restored page and panel") { mounts(window.contentView).count == 2 }
        print("✓ live Notes in page and panel, provider revocation and remount")
    }

    static func checkSetupChoices(_ catalog: AddonCatalog) throws {
        var draft = SetupSelection(catalog: catalog, initial: [])
        try check(draft.systems.count == 10 && draft.enabled.isEmpty, "empty systems")
        let address = draft.systems.first { $0.id == "address" }!
        let organization = draft.systems.first { $0.id == "organize" }!
        draft.toggle(address)
        try check(draft.enabled == ["address"] && draft.selected.contains("openMatches"), "install one system")
        draft.toggle(catalog.feature("openMatches")!)
        draft.toggle(catalog.feature("units")!)
        draft.toggle(address)
        try check(draft.enabled.isEmpty && draft.selected.isEmpty, "disable last system and its dependencies")
        draft.toggle(address)
        try check(draft.selected.contains("units") && draft.selected.isDisjoint(with: ["instantAnswers", "openMatches"]),
                  "keep fine tuning after leaving and re-enabling")
        draft.toggle(catalog.feature("recentSearch")!)
        try check(draft.enabled == ["address", "visits"] && draft.selected.contains("session"), "cross-system dependency")
        draft.toggle(catalog.feature("session")!)
        try check(!draft.selected.contains("recentSearch"), "remove dependent")
        draft.toggle(organization)
        draft.toggle(catalog.feature("spaceTemplates")!)
        try check(draft.selected.contains("spaces"), "include nested parent")
        draft.toggle(catalog.feature("spaces")!)
        try check(!draft.selected.contains("spaceTemplates"), "nested option followed parent")
        var basic = SetupSelection(catalog: catalog, initial: catalog.starterFeatureIDs(for: "sidebar"))
        basic.toggle(catalog.feature("bookmarkOrder")!)
        let preference = "aria.bookmarkOrder:AlphabeticalBookmarks"
        try check(basic.providerChanges["browser.bookmarks"] == preference, "explicit alphabetical sorting")
        var reopened = SetupSelection(catalog: catalog, initial: basic.selected, providers: basic.providerChanges)
        try check(reopened.providerChanges.isEmpty, "opening options did not change a provider")
        reopened.toggle(catalog.feature("bookmarkOrder")!)
        try check(reopened.providerChanges["browser.bookmarks"] == ServiceContract.native, "restore browser sorting")
        var legacy = AddonStateFile()
        legacy.hasSeparateChoices = nil
        legacy.selectedFeatures = ["suggestions", "instantAnswers", "workspaces", "session"]
        var old = try JSONDecoder().decode(AddonStateFile.self, from: JSONEncoder().encode(legacy))
        old.expandChoices(in: catalog)
        try check(Set(old.selectedFeatures ?? []).isSuperset(of: ["restore", "units", "openMatches", "reference", "canvas"]),
                  "preserve previously bundled choices")
        old.selectedFeatures = ["suggestions"]
        old.expandChoices(in: catalog)
        try check(old.selectedFeatures == ["suggestions"], "respect later opt-outs")
        print("✓ system defaults, independent options, dependency changes and previous bundle selections")
    }

    static func checkFeatureChanges(_ store: LayoutStore, recommended: [String]) async throws {
        try checkSetupChoices(AddonCatalogStore.shared.catalog!)
        let initial = store.document
        let previousSelection = store.currentFeatures
        var edited = initial
        edited.update("tabs") { $0.title = "My pages" }
        try store.save(edited)
        let existing = try Data(contentsOf: store.configURL)
        do {
            try await store.applyFeatureSetup(features: recommended + ["missing-feature"], styleID: "sidebar")
            throw Failure(description: "Unresolvable setup succeeded")
        } catch AddonCatalogError.invalidName {}
        try check(store.document == edited && (try? Data(contentsOf: store.configURL)) == existing &&
                  store.currentFeatures == previousSelection, "failed setup changed active selection")
        let platform = AddonCatalogStore.shared
        var cyclic = platform.catalog!
        cyclic.features[0].dependencies = [cyclic.features[0].id]
        try check((try? cyclic.resolve([cyclic.features[0].id])) == nil, "cycle resolved")
        try check(Set(platform.packageIDs(for: ["spaceTemplates"])) == ["pages", "spaces", "spaceTemplates"],
                  "transitive dependencies missing")
        for video in [true, false, true, false] {
            try await store.applyFeatureSetup(features: recommended + (video ? ["video"] : []), styleID: "sidebar")
            await AddonRuntime.shared.waitUntilReady()
            try check(store.document.node("tabs")?.title == "My pages", "feature change reset edited layout")
            try check(store.document.pagePanels.count == (video ? 2 : 1), "overlay removal or duplication")
            try store.document.validate()
        }
        try store.save(initial)
        print("✓ failed feature changes preserve live state, transitive resolution, overlay disable and re-enable")
    }

    static func testSharedSetup(_ store: LayoutStore) async throws {
        var layout = store.document
        guard let stack = store.definition(for: "PageStacks")?.blueprint else {
            throw Failure(description: "independent stacks panel missing")
        }
        layout.root.append(stack.instantiated(as: "custom-stack"))
        if let stack = layout.node("custom-stack") {
            let clip = LayoutClipboardItem(layer: stack, document: layout, profileID: "test", size: .zero)
            var example = layout
            guard let id = clip.paste(into: &example, parent: nil, placement: Placement(), profileID: "test"),
                  let copy = example.node(id), let list = copy.flattened.first(where: \.isList),
                  let field = copy.flattened.first(where: { $0.type == "Field" }),
                  let key = field.props?["input"]?.string else { throw Failure(description: "copy compound") }
            try check(list.listSettings.inputs.values.contains(key) &&
                      !stack.flattened.contains(where: { $0.props?["input"]?.string == key }) &&
                      field.props?["linked"]?.string == list.id, "coupled copied inputs")
        }
        layout.props["NoteButton"] = ["label": "Shared"]
        let linked = LayoutNode(type: "NoteButton", props: [:])
        let override = LayoutNode(type: "NoteButton", props: ["label": "Local"])
        layout.root += [linked, override]
        try layout.validate()
        try check(layout.values(for: linked)["label"]?.string == "Shared" &&
                  layout.values(for: override)["label"]?.string == "Local", "editor scopes")
        let original = store.document
        try store.save(layout)
        defer { try? store.save(original) }
        let runtime = AddonRuntime.shared
        let previous = runtime.stateFile.preferredProviders
        runtime.updateState { $0.preferredProviders["browser.bookmarks"] = "Obsolete" }
        let data = try SharedSetup.export(from: store)
        runtime.updateState { $0.preferredProviders = previous }
        let profile = ProfileStore.shared
        let copy = try profile.createProfile(name: "Duplicate", copyConfigurationFrom: profile.activeProfile, switchToNew: false)
        let copied = AddonStateFile.load(from: profile.directory(for: copy))
        try check(copied.approvals.isEmpty && copied.catalogInstalls["WebPages.js"] != nil, "duplicate trusted local edits or lost signed code")
        var wider = AddonCatalogStore.shared.catalog!.file(named: "WebPages.js")!
        wider.permissions.append("net:example.invalid")
        try check(copied.catalogInstalls["WebPages.js"]?.additions(for: wider) == ["net:example.invalid"], "permission preview")
        try check(!String(decoding: data, as: UTF8.self).contains("Obsolete"), "export used stale preference")
        let text = String(decoding: data, as: UTF8.self)
        try check(!["Page clip", "First note", "approvals", "defineComponent(", "catalogInstalls"].contains(where: text.contains), "private state leaked")
        let setup = try SharedSetup.read(data)
        var bad = setup
        bad.inventory["../Injected.js"] = "0"
        try check((try? bad.validate()) == nil, "accepted extra executable")
        bad = setup
        bad.providers["notebook"] = "Other"
        try check((try? bad.validate()) == nil, "accepted wrong provider")
        bad = setup
        bad.packages["pages"] = "9.0.0"
        try check((try? bad.validate()) == nil, "accepted wrong version")
        let imported = try await setup.install(name: "Shared", cache: store.addonsURL, activate: false)
        let dir = ProfileStore.shared.directory(for: imported)
        let settings = AddonStateFile.load(from: dir)
        let sharedLayout = try LayoutDocument.read(from: dir.appendingPathComponent("ui-config.json"))
        try check(settings.approvals.isEmpty && settings.catalogInstalls.count == setup.inventory.count &&
                  settings.preferredProviders["notebook"] == "aria.notes:NotesStore" &&
                  settings.selectedFeatures == setup.packages.keys.sorted() && sharedLayout == layout &&
                  !FileManager.default.fileExists(atPath: dir.appendingPathComponent("browser.sqlite").path),
                  "shared profile changed layout or copied private data")
        print("✓ shared and local edits, signed setup reproduction, fresh profile, rejected injected file, provider and version")
    }

    static func testApplications(_ store: LayoutStore) async throws {
        let runtime = AddonRuntime.shared
        await runtime.waitUntilReady()
        guard let component = store.definition(for: "Notebook"), let document = component.application,
              let owner = component.identity, owner.id == "aria.notes" else {
            throw Failure(description: "Missing application export")
        }
        let surface = ApplicationSurface(document: document, owner: owner, export: component.type, range: "^1")
        let first = ApplicationSurface.Host(surface), second = ApplicationSurface.Host(surface)
        let a = first.mount(), b = second.mount()
        defer { first.stop(); second.stop() }
        func expect(_ web: WKWebView, _ expression: String, _ message: String) async throws {
            for _ in 0..<120 {
                if (try? await web.evaluateJavaScript(expression)) as? Bool == true { return }
                try await Task.sleep(for: .milliseconds(35))
            }
            let debug = try? await web.evaluateJavaScript("document.body.innerText.slice(0,160)")
            throw Failure(description: "\(message) — \(String(describing: debug))")
        }
        try await expect(a, "document.querySelector('textarea')?.disabled === false", "app bridge")
        try await expect(b, "document.querySelector('textarea')?.disabled === false", "panel bridge")
        try check(a.url != b.url && !a.configuration.websiteDataStore.isPersistent, "shared app origin")
        _ = try await a.evaluateJavaScript("""
        note.value='First note';note.dispatchEvent(new Event('input'));document.querySelector('#save').click()
        """)
        try await expect(b, "note.value==='First note'", "live update across app instances")
        _ = try await runtime.callFromComponent("NoteButton", windowID: "notes", profile: runtime.profileID,
            contract: "notebook", range: "^1", method: "append", payload: "Page clip", origin: .userAction)
        try await expect(a, "note.value.includes('Page clip')", "component to application")
        try await expect(b, "note.value.includes('Page clip')", "component to panel")
        let blocked = try await a.callAsyncJavaScript("""
        const denied=await aria.service().fillPassword('x').then(()=>false,()=>true);
        const network=await fetch('https://example.invalid/').then(()=>false,()=>true);
        return denied && network && !window.open('https://example.invalid/');
        """, arguments: [:], in: nil, contentWorld: .page)
        try check(blocked as? Bool == true, "unauthorized app operation")
        _ = try await a.evaluateJavaScript("location.href='https://example.invalid/'; void 0")
        try await Task.sleep(for: .milliseconds(175))
        try check(a.url == first.url, "external navigation left application")
        second.stop()
        try await expect(b, "!window.webkit?.messageHandlers?.contract", "unmounted app handler")
        let third = ApplicationSurface.Host(surface)
        let c = third.mount()
        defer { third.stop() }
        try await expect(c, "note.value.includes('Page clip')", "state after remount")
        print("✓ offline app and panel, shared service, live updates, remount, operation and navigation isolation")
    }
}
