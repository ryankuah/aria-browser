# Aria package architecture

This is the design and acceptance plan for the clean break after Aria 2.0. It specifies intended behavior. The [delivery ledger](delivery.md) records the tested subset, gaps and decisions that still require a native release. A package must work on a clean profile using published contracts. An installed, edited profile is never a prerequisite.

## 1. Product and ownership

The installer starts a small native application. On first launch people choose browser features, optional applications and a layout. Recommended defaults form a complete everyday browser. Starting blank, working offline after installation, moving any component, changing its implementation with a coding agent and sharing a setup are first-class workflows. The user can replace the browser experience without forking the app.

| Boundary | Owns | Does not decide |
| --- | --- | --- |
| Kernel | App and window lifecycle, WebKit handles and process recovery, native controls, rendering and hit testing, input origin, isolation, consent, protected storage, scoped IO, bootstrap and Safe Mode | Tab grouping, sidebar design, result ranking, desired link behavior or which apps to install |
| Packages | Services, page presentation and commands, policies, views, containers, templates, providers, optional web apps and complete shells | Access to a native capability or another profile by assertion |
| Composition | Instance tree, geometry, visibility, wiring, routing preferences and reusable defaults | Authoritative browser records |
| Editors | The visual editor, code and agents inspect the same declarations and edit the same versioned document | A parallel layout or a second copy of service state |

These are responsibility boundaries. Official, community and local packages use the same runtime. A platform package can offer services to another package. No business feature earns special authority by its filename. Require a native change only for a missing general primitive, an invariant that untrusted code cannot enforce, or a native host defect. Record that distinction in review. The trusted loader, permission decisions, atomic commits and minimal recovery surface must run before any add-on. Replaceable editor policies and orchestration should be expressible by packages even when the renderer and gesture capture are native.

## 2. Distribution and setup

1. Read the signed catalog snapshot for offline discovery. Fetch current metadata from the configured GitHub catalog and verify the signature before parsing executable entries. Ship zero feature scripts in the DMG.
2. Offer a blank starting point or a preset with recommended options, then let the user customize individual systems. Include packages marked `requiredForSetup` automatically with each catalog layout. Show only optional packages and their optional dependencies in the picker. Skip Setup opens the native recovery host. Features are packages with stable IDs, versions, titles, descriptions, an explicit file inventory and dependencies. A style is a package supplying a root template. Separate selecting a package from placing one of its exports. Offer one-file packages for small local experiments and manifests for multi-file projects. A signed catalog entry acts as the manifest for its files.
3. Resolve the transitive closure of selected packages and versioned service requirements, disallow missing dependencies and cycles, and never silently choose between competing providers. Validate paths, unique ownership, entry names, file sizes and hashes. Stage downloads before activation. A partial download must leave the active layout usable. Never reinstall over local edits during normal setup.
4. Keep installed code in the profile. Watch code and layout files, debounce reloads, reject invalid definitions with file-level diagnostics and invalidate stale async callbacks. Disable behavior, commands, subscriptions and executable surfaces when deselected. Keep user data and preserve compatible placements. Re-enabling a package must not duplicate nodes. A style switch is an explicit layout change.
5. Expose exports, stable identifiers, service schemas, allowed operations, dependencies, active providers, layout parts, areas, events, hooks and templates through capabilities.json. Never export secrets or browsing data there. Agent workflow starts with that file, the SDK and the current layout revision.

A shared setup identifies a base shell, package IDs and versions, a reproducible inventory, user overrides and wiring. Treat shared code as untrusted. Validate and preview changes, resolve against trusted local or signed packages, request permissions locally and refuse an unavailable base. Never transfer profiles, grants, sessions, service records, signing material or a credential store. Review arbitrary property strings before sharing. An executable fork must be explicitly distributed and reviewed separately. Local settings, an extension, a scoped override and a fork are different operations.

## 3. The public service model

A contract is the dependency, independent of its implementation language. Components declare the required version, services declare required and optional peers. One consistent contract client exposes state, named actions, events, describe, contribution queries and caller-scoped metadata. A UI worker returns a command and receives the result as a local snapshot. A service VM can await its declared dependencies. A synchronous render only reads a snapshot. Neither a request key nor a service name conveys authority.

| Function | Contract rule |
| --- | --- |
| State | Typed JSON snapshot with known schema, bounded size and scope. Protect credentials with opaque IDs. |
| Actions | Validate member, arguments, version, caller, window, profile generation, permissions, interaction origin and resource identity in the host. |
| Events | Publish invalidations after a successful change. Subscribers read fresh authorized state. Never broadcast secret payloads. |
| Hooks | Declare named extension points. Apply deterministic priority or explicit routing. Reject invalid results before commit. Synchronous WebKit decisions use prevalidated rules. |
| Metadata | Key by caller and object identity. Explicitly published channels are separate from private annotations. |
| Contributions | Hosts name a compatible point and define its allowed shape. Independent contributors supply values or UI templates. Instance settings select participants. |

A contract has one authority per profile. Pin a sole eligible provider. On ambiguity wait for an explicit selection. Installation cannot seize ownership. Changing provider checks version range, schema, members, top-level types, optional adoption validation and successful startup before committing owner and data atomically. Roll back a failed switch. Do not silently select another managed provider or copy private storage. Incompatible schemas require an explicit new contract. Remote side effects cannot be rolled back. A trusted host retains browser records. Expose validated policy transforms and high-level package services above those records. No replacement can bypass origin checks, erase hidden data or change credential targets.

Separate window focus, profile services, component instance state, transient interaction state and committed storage. Invalidate pending work on profile, package or window changes. Background components must not acquire interactive authority through service callbacks. Browser snapshots may be cached for fast rendering. Every public write must observe the same permission and hook semantics.

## 4. Window, pages and input

WebKit owns content processes. The kernel owns a unique live handle and stable ID per open page, durable associations, visibility, hit testing and resource limits. The Web Pages package supplies the editable host and navigation experience. Tabs are an optional view over IDs. Page existence, visible panes, single keyboard focus, selections in each view, opener and retained metadata are distinct. One live native host per ID, preview elsewhere. Removing a view never closes its underlying page. Workspace providers choose normalized geometry, overlays, target panes and movement. Validate finite bounds, uniqueness, membership and generation. Focus follows the clicked pane. Moving a canvas title must occlude its WebView. Commands, Find, address and zoom operate on the focused page.

Default Command-click opens a new background page beside its source. Shift-Command-click opens in front. Respect explicit downloads and embedded-frame navigation. A workspace can claim adjacent routing. A modal or editor gets its own input first. Then use the focused field, selected row, component, page and scoped shortcuts. Preserve IME composition and critical system shortcuts. Escape dismisses the innermost owner. Never synthesize a trusted gesture from a page event.

## 5. Layout editor

### Library, hierarchy and inspector

The library groups exports by installed package. Search by package or component. Expose independent views, compound blueprints, lists, containers and applications. Behaviors, services and data-only providers appear in discovery and wiring, without fake draggable rectangles. The hierarchy shows actual instances, nested parts, slot contents, repeated templates and named areas. The inspector derives fields from typed property declarations, sizing, constraints, action choices, visibility, child contracts, input bindings and routing. Preview and runtime use identical node definitions.

An add-on may contribute a button, panel, full page, save card, suggestions and commands independently. Place only the button if desired. A moved component keeps its stable ID, bindings and owner. A duplicate receives new IDs and scoped local state with internal references remapped. An editor drag never activates the live page. Undo and redo include nested template and wiring changes. Empty child areas are valid editing targets.

### Placement and extension

The parent controls free coordinates, horizontal or vertical flow, sizing, docking, grid, split and overlay. Children declare preferred and minimum sizes. Custom layout providers return validated geometry. Reject recursive placements, dangling required references and duplicate IDs. A container has multiple children. A slot takes a compatible child. A repeated template owns editable subparts and receives item data. A dynamic area accepts compatible contributions based on current state. Namespace automatic placements by owner and stable placement ID. Persist a user's deletion so a reload cannot bring it back.

* A collapsible sidebar exposes header, body and footer. Its own hover, resize and animation policy survives replacing a bookmark grid with a tree or moving the whole container.
* Each omnibox instance binds its field and list through local names. The host owns query, focus, selection, scrolling, submission and dismissal. History, bookmarks, tabs, calculator and other providers only receive declared input. Namespace row identities. Only a selected row can claim a key. Route highlight, clear, select, drop and menu actions to its source. A user can redesign each template or disable one provider without editing the others.
* A notification area owns presentation. Downloads, notes or credential packages supply cards. Only the protected host can confirm sensitive actions. Provide a trusted fallback when an essential prompt lacks a display area.
* A canvas, split view, tree, thumbnail strip and address bar can independently read the same pages. Keep drag positions in package metadata. No canvas class belongs in the browser.

### Edit scopes and synchronization

An instance edit changes only that placement. A shared component edit changes its reusable defaults and updates linked instances while preserving explicit overrides. A package edit changes source or publishes a fork. An HTML app exposes a movable region plus any separately declared widgets. Arbitrary DOM and JavaScript cannot round-trip through a visual tree. Code and agents can change them directly.

Use one canonical layout per profile with stable IDs, package ownership, common defaults, instance differences, routing and row templates. Decode, validate and atomically write against the observed revision. On external conflict preserve the local draft separately, reload the external document and report both. Never overwrite invalid input during recovery without an explicit backup. A missing package leaves a recoverable placement and retained data. No legacy importer or second renderer.

## 6. Installed applications

A package can supply HTML, CSS and JavaScript as self-contained local content with declared routes alongside its native-rendered widgets and services. Build a frontend into a self-contained document for distribution. Use an isolated WebKit instance, a nonpersistent data store, restrictive content policy and a separate bridge from the public web. Do not start an HTTP server. Block external and subframe navigation, native popups, file access and undeclared network or bridge calls. Bind requests to the actual active main frame, package instance, window and profile generation. Tear down handlers on removal. Default to no capabilities. Local application state can use a scoped host store. A general browser API, credentials or arbitrary process execution must never leak through the bridge. A companion package component can use authorized service contracts.

Example acceptance case is a Notes app usable offline in a page and in a panel, with independent toolbar access and persistent local notes. An ordinary website cannot request its storage. Cloud collaboration needs an explicit backend and separate authorization.

## 7. Essential packages and acceptance

| Package | Interactions to preserve |
| --- | --- |
| Web Pages, navigation and address | Editable page surface, open, focus, back, forward, reload, stop, address submission, zoom, Find and error recovery |
| Tabs and link behavior | Open, close, drag, pin, numeric shortcuts, adjacent background and foreground opening, successor choice |
| Session | Capture, restore, reopen recently closed, temporary exclusions |
| Omnibox and providers | Keyboard selection, preview, Tab completion, Escape, submit and independently editable result rows |
| Bookmarks and History | Stable pin by ID, edits and removal, ordered saved views, history recording and search, full page |
| Downloads | Progress, failure, retry, reveal and open under gesture checks |
| Passwords and passkeys | Detector, anchored suggestions, save and management controls using protected operations |
| Profiles, settings and notifications | Scoped profile switching, permission controls, visible notices and recovery |
| Shells | Optional Sidebar and Top Bar presets, plus a native starting point with no shell |

## 8. Delivery gates

1. Review this plan with Opus and Neon before editing the implementation. Record disagreements and decisions.
2. Cut over formats and distribution. Use a distinct profile root. Reject incompatible manifests and documents. Leave existing files untouched. Delete old migration logic, fallback importers and compatibility fixtures. Maintain one build target.
3. Implement the shared API, ownership and editor changes. Test shared services with Spaces, a consumer, a third extension, an alternate provider and rejected adoption. Exercise missing packages, nested placements and conflicts.
4. Run the installed app probe with real WebKit and isolated profiles. Test allowed storage and denied navigation. Assemble the essentials from a fresh signed local catalog. Assert no feature code in the native bundle.
5. Have Opus and Neon audit implementation against this document. Address findings and record unimplemented requirements without redefining the target.
6. Exercise independent applications and integrations using only packages. Identify missing native primitives separately. Use synthetic credentials and loopback fixtures. No real credential retrieval, personal history upload, publishing or deployment. Verify Debug, Release, catalog, worker and hosted browser tests.

## 9. Review decisions and trust model

### Code approval

Signing proves provenance. The user chooses the signed inventory during setup. A profile-local approval binds an executable entry to its package ID, version, relative path and content digest. Catalog installation records the verified hash after selection. Local, edited and forked entries need explicit local approval before classification or execution. Changing bytes invalidates approval, including when a dependency is edited. A disabled package stays disabled. Safe Mode suspends all approvals. A setup export cannot authorize executable code. Display permission changes before accepting an upgrade. Treat approval of UI scripts as trust in code with access to the declared browser sections and page injections. Treat all code in an enabled package as potentially able to cooperate.

An unsigned fork has a new ID, its own version, origin package and base digest, a manifest with file digests, requested permissions and a reviewable change set. It is installed as local code. It never inherits the parent's grants, update channel or hidden state. The layout exporter transports no executable files.

### Host policy

Browser records for pages, visits, bookmarks, downloads, credentials, profiles and sessions have one native storage authority. An installed package owns the high-level rules and presentation. Services use private SQLite files. The native browser database cannot be opened through a service handle. Filesystem access is scoped. Network access is host-specific. Secret storage and event delivery are distinct grants. A conventional UI package cannot use an installed application's storage API to reach browser data.

Loopback HTTP serving and browser automation are optional high-trust service capabilities. The agent integration requires explicit selection, a loopback-only listener and authenticated requests. Exclude internal pages and installed applications. Automation cannot manufacture a trusted UI gesture. The application's offline WebKit host has no loopback service access. Inspect network-enabled and injection-capable code before enabling it.

Kernel page operations are create, navigate, step, reload, stop, find, zoom, close, focus and present a verified handle. A minimal recovery document exposes a field and host for blank and Safe Mode. The installable Web Pages package supplies the normal editable page placement and command policies. A catalog snapshot contains metadata and hashes only.

## 10. Implementation seams and review checklist

| Boundary in this checkout | Change | Proof |
| --- | --- | --- |
| ProfileStore, BrowserDatabase, LayoutStore | Fresh roots and WebKit stores, one schema, reject unknown formats in place | Seed an obsolete database and document. Their bytes must remain intact. |
| AddonCatalog, AddonStateFile | Versioned package manifest, dependency closure, digest-based activation and revocation | Tamper with an entry, remove one dependency, try a duplicate ID and select a different shell. |
| PublicServices, worker prelude, SDK | Resolve a declared contract and dispatch the same operation regardless of source | Read native bookmarks and a third-party service through the same component client. Check consumer identity, denied gestures and late replies. |
| Composition, LayoutEditor, LayoutRenderer | Package and instance identity, nested templates, inspector scope and import/export | Duplicate a compound view, change one property and a shared property. Exercise a second clean profile. |
| ComponentCatalog, BrowserInternalPage, WebKit host | App document as a declared export. Distinguish active runtime from editor preview | Read after remount, revoke, check blocked navigation, reject oversize data and switch profiles. |
| Catalog sources | Web Pages, controls, workflows and applications | Launch every shell, exercise keyboard and pointer paths in real windows, inspect a bare bundle. |
| Extension fixtures | Independently authored clients for canvas, secret broker and history destinations | Run against synthetic state. Record which integrations require a user-installed companion or remote backend. |

A normal request goes from the declaring component instance through the host dispatcher to the selected provider. The provider validates state and commits a new snapshot. An invalidation returns to subscribed consumers. The UI requests fresh state and renders. A shortcut may change local UI state without a round trip. A service cannot pass its authority to a web document.

A package upgrade compares the old declared default, the new default and the saved instance. Preserve explicit user values. Incompatible overrides stay visible as repairable errors. A shared document references IDs rather than display titles. A provider can disappear while a panel is open. Remove its interactive surface immediately, cancel pending work and keep the placement. Restore it only after a valid provider is active.

### Additional review resolutions

* The active profile is application-wide. Focus, editing, field text, selected rows, app mounts, workspace and gesture origin remain window-local. The recovery host owns native dialogs, file selection and security prompts. An offline first launch can use recovery and retry installation when connected.
* Use a package ID plus export name for provenance and diagnostics. Reject colliding global export names at activation. Stable part IDs within blueprints are local to each instance. Shared properties are sparse defaults and a placement overrides only keys it sets.
* A web app declares one managed contract for its document. Its bridge may read that contract and invoke its declared actions only. Verify same-package ownership. Other packages and native services stay inaccessible through the bridge. Page and panel mounts have separate WebViews and subscribe to the same record. A self-contained bundle needs no relative imports. Enforce content restrictions at the host.
* Setup schema 1 records shell ID, packages, exact versions, file hashes and layout. Reject local code divergence and unresolved providers. Revalidate digests immediately before applying. Treat user-entered text and actions in the document as reviewable content.
* The portable service record has a 2 MiB limit. Keep private caches and remote effects outside the handoff guarantee. A service's adoption callback is responsible for validating its nested invariants. A successful rollback preserves committed data. VM-local state and external effects cannot be recovered from that data alone.

## 11. Implementation map

There is one macOS application target and one public package catalog. The following boundaries let an agent identify the smallest change that delivers a feature.

| Change | Edit first | Verify at the boundary |
| --- | --- | --- |
| Display a second view of existing pages | [A workspace](../Addons/SplitView.js), [page registry and composition](../Browser/Composition.swift) | Correct pane has focus. Duplicate page requests cannot steal a live WebView. |
| Change a shortcut, link policy or session rule | [Web Pages](../Addons/WebPages.js), [link gestures](../Addons/LinkGestures.js), [session](../Addons/Session.js) | [Rule resolution](../Browser/Behavior.swift) accepts the declaration. Unsupported or conflicting behavior has a predictable result. |
| Add an omnibox row or notification | [Suggestions](../Addons/Suggestions.js), [calculator](../Addons/Calculator.js), [activity host](../Addons/ActivityFeed.js) | The editor exposes that row kind, a disabled contributor stops receiving input and the correct owner receives selection. |
| Add shared domain state | [Spaces](../Addons/Spaces.js), [Space Switcher](../Addons/SpaceSwitcher.js), [Space Templates](../Addons/SpaceTemplates.js) | [Public services](../Browser/PublicServices.swift) resolves the contract and commits once. [An alternate implementation](../examples/services/RecentSpaces.js) works with the old consumer unchanged. |
| Ship an application | [Notes app](../Addons/Notebook.js), [service](../Addons/NotesStore.js), [button](../Addons/NoteButton.js) | [App host](../Browser/ApplicationSurface.swift) revokes the document when the service or package disappears. |
| Add a distribution unit | [Package index](../Addons/features.json), [catalog builder](../scripts/addon-catalog.mjs) or a local manifest | [Loader](../Browser/Packages.swift) checks ownership, [catalog](../Browser/Addons/AddonCatalog.swift) verifies selected bytes and [setup exchange](../Browser/SharedSetup.swift) reproduces signed references only. |
| Expose a genuinely new native capability | [SDK](../Browser/AriaSDK.swift), [types](../Browser/Resources/PanelDefaults/aria.d.ts), [public client](../Browser/Resources/PanelDefaults/sandbox-prelude.js), [runtime](../Browser/Addons/AddonRuntime.swift) | Add origin, denial, invalidation and recovery tests before making any package depend on it. |

### Package, export and instance identity

A local package may have this exact [manifest](../examples/extensions/HistoryReplica/manifest.json). Paths are relative to its own folder. All entries share an approval digest. Services and UI components still have separate runtimes.

```json
{
  "schema": 3,
  "id": "history-replica",
  "version": "1.0.0",
  "title": "Research history",
  "files": ["HistoryReplica.js", "SyncButton.js"]
}
```

| Identifier | Scope and purpose | Changes on |
| --- | --- | --- |
| `aria.notes`, `shell.sidebar`, `local.history-replica` | Package identity from the loader | Fork or different package |
| `aria.notes:NotesStore` | Service authority and private storage owner | Package or service export change |
| `notebook` with range `^1` | Dependency visible to clients | Breaking public change |
| `Notebook` or `NoteButton` | Globally addressable export in this profile | Explicit export rename |
| A layout node ID and its child IDs | Placement, geometry, props, trigger targets and undo | Duplicate or paste, retained on move |
| A page UUID | Live web resource, opener and annotations | Creation of a different page |
| An app mount | Isolated origin and message handler | Remount, package revocation or profile switch |

An edited component keeps its existing connections when the public names stay stable. A change to executable bytes requires fresh local approval. A distinct fork can expose the same public contract. It needs distinct export names to run alongside the parent. A new service with the same name cannot take the previous package's place automatically. A user may select it to adopt the contract record. The private filesystem, database and secret namespace remain separate.

### Editor walkthrough from installation to sharing

1. Start with a native address field and page, or select a shell. A shell defines a root tree with named slots, geometric constraints and feature placements. The [layout store](../Browser/LayoutStore.swift) expands installed blueprints, resolves nested slots and composes the chosen features. The result becomes the editable document. Reopening the editor reads that document.
2. Open the add-on library. Select a package, then one of its exports. Drag a blueprint into a parent or add a compatible list provider. The [model](../Browser/LayoutModel.swift) validates the resulting hierarchy. The [editor](../Browser/LayoutEditor.swift) edits that hierarchy and the [renderer](../Browser/LayoutRenderer.swift) draws it.
3. Move a sidebar from left to right as one container. Choose header, body or footer to reorganize its children. The parent controls available space. In a flow, reordering changes child order. Fix a length to claim space or release it with **Use Flexible Size**. Free placement stores offsets and constraints. A custom arrangement provider computes bounds for declared children.
4. Move the [address prompt](../Addons/Omnibox.js) to another edge. Expand the panel, list, header and field. The field targets a list. The list receives a query and owns the selected row. History, bookmarks, open pages and calculator results each supply their own item kinds and callbacks through `omnibox@1`. The list controls which sources participate. Edit the icon and title of one template to change all rows of that kind.
5. While typing, keep the actual query separate from the highlighted preview. Resolve a key against the field, list policy and row owner. Tab can complete a URL or insert a calculation. Return selects or submits. Escape cancels the interaction. Copying a compound view remaps its internal links and custom input keys. A browser-level address session has a single active field owner per window.
6. Use a shared property to change linked copies. An explicit instance value wins over the shared value, followed by the export default. Editing the structure of a placed blueprint changes that copy. To change future blueprint instances, edit its source. Structural merges of arbitrary existing copies are outside automatic property inheritance.
7. Save or undo the change. An external editor reads the latest layout, preserves IDs, validates and replaces it atomically. An invalid external file cannot authorize overwriting it. A conflicting draft is saved separately. The visual editor does not rewrite JavaScript or infer a DOM tree.
8. Export a setup based on the signed inventory. It contains versioned references, provider choices, layout and wiring. Import resolves those references and creates a separate profile. Use the [fork workflow](development.md#share-an-edited-package) for executable edits.

### Extension decision sequence

First try a property, placement or wiring change. Next try a contributor, service extension, behavior rule or alternate provider. If a feature requires another application or remote state, specify an authenticated companion or API with a clear failure path. Add native code only after identifying an unavailable operation or trusted boundary. A new vendor, site, sidebar, result kind or visual workspace should never introduce a branch named after that feature in the host.

The [delivery record](delivery.md) distinguishes implemented behavior from the acceptance targets above. [Extension cases](extensions.md) exercise these boundaries and list native gaps.
