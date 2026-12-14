# Aria 2.0 architecture

Open pages and browser data belong to the profile and its windows. Packages choose what users see and how actions are interpreted. Replacing a sidebar, a shortcut or the entire window layout must leave the underlying pages available.

For a working example start with the [composition guide](composition.md). The public API is in [aria.d.ts](../Browser/Resources/PanelDefaults/aria.d.ts). A running profile exports a description of its installed capabilities to `capabilities.json`.

## The four layers

| Layer | Responsibility | Entry points |
| --- | --- | --- |
| Native browser | WebKit page lifetime, focus, navigation, security, profiles, browser data, input and rendering | [BrowserPage](../Browser/BrowserPage.swift), [BrowserState](../Browser/BrowserState.swift), [SDK](../Browser/AriaSDK.swift), [persistence](../Browser/Persistence) |
| Add-ons | Commands, hooks, presentation, components, data providers, services and site integration | [BehaviorGraph](../Browser/Behavior.swift), [ComponentCatalog](../Browser/ComponentCatalog.swift), [service runtime](../Browser/Addons/AddonRuntime.swift) |
| Layout | Recursive nodes, slots, placement, repeated rows, connections, live hosts and editor previews | [Composition](../Browser/Composition.swift), [LayoutModel](../Browser/LayoutModel.swift), [LayoutRenderer](../Browser/LayoutRenderer.swift) |
| Editing | Library, hierarchy, inspector, undo, import, validation, file observation and recovery | [LayoutEditor](../Browser/LayoutEditor.swift), [LayoutStore](../Browser/LayoutStore.swift) |

## Ownership and dispatch

A window's `PageRegistry` owns ordered pages, focus, visible IDs, opener relationships, workspace selection and per-component metadata. A browser page owns a native view. WebKit manages its content processes. A window can have many visible pages and one keyboard focus. Per-list highlights, named groups, pins and other selections are independent of keyboard focus. A list can disappear without a navigation, a page close or a transfer of WebKit ownership.

A component declares the state it reads with `uses`. The base state includes current-page information such as URL and title. Treat an installed component as trusted code. The section list controls additional information and gates operations. These declarations alone cannot guarantee privacy. The host reduces the page annotations map to the caller's private `pages.metadata` and the explicitly published `pages.channels`. The service runtime does not receive native view objects.

A typical user action travels through all four layers.

1. The menu, key, field or row supplies an action and origin. The SDK checks the origin and the declared state sections. Critical host commands have protected entry points.
2. A routed `handles` entry can implement the command. `aria.run(name, arg)` can invoke another command. A handler calling its own command reaches the native operation when available. The router tracks the commands already handled.
3. Swift validates page IDs, destination URLs, prompt context and protected operations. An operation updates the authoritative browser state.
4. Relevant components receive updated snapshots. List contributions run with the input bindings and local state of that particular list. Consumers can also handle declared events, such as `pageCreated`, `pageFocused`, `bookmarksChanged` or `serviceChanged`.

The [Tabs](../Addons/Tabs.js) component sets page ordering and successor rules. [Bookmarks](../Addons/Bookmarks.js) binds pages to saved-site IDs through `pins@1`. [PageTabs](../Addons/PageTabs.js) and [SavedSites](../Addons/SavedSites.js) read that channel. [Session](../Addons/Session.js) chooses restore behavior and implements reopen. Sessions, bookmarks and history each have a single native store. Database table names retained for profile upgrades do not define UI semantics.

## Synchronous behavior

Native navigation delegates, focus changes and persistence need immediate decisions. Components declare rules as data. A rule can match the URL host, workspace, published metadata tag or focus status. Link rules can also match a modifier chord and cross-origin navigation. Within a component, the first matching declaration wins.

| Hook | Return values |
| --- | --- |
| `link.route` | `source`, `foreground`, `background`, `adjacent` |
| `page.insert` | `afterSource`, `beforeSource`, `first`, `last` |
| `page.afterClose` | `opener`, `previous`, `next`, `first`, `last`, `lastFocused` |
| `page.remember`, `session.capture`, `session.restore`, `history.record` | `allow`, `skip` |
| `session.focus` | `saved`, `first`, `last` |

The **Behavior** menu in the layout editor persists provider choices in `ui-config.json` under `routing`. Keys are hook names, `command.<name>`, `link.<chord>` or published channel names. With automatic routing the highest matching priority wins, then component type in ascending order. Priorities are clamped to −100 through 100. An explicit provider selection disables competing rules for that key while that provider exists. `$native` bypasses those providers. A global `link.route` rule taking ordinary clicks and unscoped session exclusion rules require an explicit choice. An active workspace may also return link destinations in its plan.

Loading a package can change what gets saved. A capture rule returning `skip` omits matching pages from the next snapshot. A page skipped during restore can disappear on the next save. Treat these rules as data retention choices. [TemporaryPages](../Addons/TemporaryPages.js) applies them only after the user marks a page. It does not provide private browsing.

## Packages, contracts and services

A top-level `.js` file can declare a component with `defineComponent` or a service with `defineAddon`. To keep several local entry points together, create a directory such as `Addons/Research/` with this `manifest.json` and the files it names.

```json
{
  "schema": 1,
  "title": "Research",
  "files": ["ui/ReadingList.js", "ui/ReadingMatches.js", "services/Library.js"]
}
```

The manifest enumerates the files to load. Each component has a globally unique stable name. The editor groups package components and exposes their declared structures. Catalog distribution uses the flat file inventory and feature groups in [features.json](../Addons/features.json).

| Connection | Example and lifetime |
| --- | --- |
| Local interaction | `aria.set` writes component-local state. A list provider gets a distinct instance for each host list. |
| Public page metadata | `publishes: "pins@1"` shares a page-to-value map through `pages.channels`. Other components read the elected publisher. |
| UI contributions | A host `accepts` a named channel. Contributors join that exact channel and supply their own rows, templates and callbacks. |
| Commands | Declare `handles` for named actions. Use specific names such as `temporary.keep` for custom operations. |
| Service requests | A service exports semantic versions in `provides`. Services declare `requires` or `optionalRequires`. Components declare ranges in `services`. |
| Invalidation | A successful state change triggers `serviceChanged` on compatible UI consumers and `service.<contract>` on subscribed dependencies. |

UI jobs run in disposable Web Workers. Services run in JavaScriptCore with declared kernel permissions. [Public services](services.md) use one versioned contract registry for the browser and independent add-ons. The [runtime](../Browser/PublicServices.swift) resolves declarations, checks access and commits managed data. A bare `provides` declaration exposes a VM dependency. A `contracts` declaration adds the public state, actions, events, hooks, metadata and contribution points.

[ShelfStore](../Addons/ShelfStore.js) imports earlier reading-list data once. [ReadingShelf](../Addons/ReadingShelf.js) and [ShelfMatches](../Addons/ShelfMatches.js) use the same `shelf@1` contract. Late responses from a replaced request, profile or provider are discarded. Aria owns the records independently of the active service implementation.

Service access includes scoped filesystem storage, SQLite, secret wrapping, events, host-scoped network requests, loopback HTTP and browser automation. Check the declarations in [aria.d.ts](../Browser/Resources/PanelDefaults/aria.d.ts) before granting access.

- `kernel.browser.pages()` enumerates external pages. The automation API retains `tabId` as its target parameter for existing clients. Internal pages such as the vault are excluded. Services with both `browser` and `events` can receive `browser.*` notifications with a window ID.
- `kernel.sqlite.open("browser")` is powerful. The host protects browser tables against writes and blocks sessions and vault tables. Add-on documents and add-on key/value storage are shared by services with sufficient access. Keep sensitive material out of shared collections. Use a named private database for an independent service.
- Passwords, passkeys, owner authentication, permission prompts and operations involving secrets remain native. Page scripts use a separate WebKit content world for each component. Any injected script that can observe a form must be trusted.
- UI lifecycle events, input changes and website events have restricted authority. Opening, closing, moving and focusing pages through UI commands require an interactive origin. Service-level browser automation requires separate permission.
- The optional [Claude Code integration](../Addons/ClaudeCode.js) uses the local HTTP and browser APIs. Its token authenticates a local client. Treat access as control of your web pages.

## Installation, migration and recovery

Aria bundles a minimal recovery window, the runtime, SDK declarations and signed discovery metadata. The [catalog](../Addons/catalog.json) supplies the window shells and selected feature files. The installer resolves required service providers, verifies the catalog signature, checks file hashes and enforces minimum app versions. Local edits are preserved. Use Safe Mode to disable add-on execution.

The current layout schema is v18. A supported old document is converted on disk. Aria moves unedited catalog copies to an `Addons.v1-…` backup on upgrade and asks for compatible packages. An edited v1 script may require a manual port. Use `pages.all`, `pages.focused`, `aria.pages` and `pageFocused` in place of the former tab interface. Old service providers for native tables must be ported to consume the public state or to implement independent services.

Database schema v15 stores session presentation along with the open-page snapshot. Earlier credential documents are staged separately from schema migration. They cannot automatically replace or delete existing native records. Review entries in **browser://passwords** and authenticate before importing or discarding them. Invalid records may remain pending. The new service secret keys are derived per profile and service. Earlier third-party ciphertext made with the old shared key may require a separate migration.

See [development and verification](development.md) for local builds, tests and catalog generation.
