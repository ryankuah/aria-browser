# Aria 3 package guide

The [architecture plan](architecture.md) sets the boundaries. The [delivery ledger](delivery.md) lists implementation evidence and remaining work.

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

The [Tabs](../Addons/Tabs.js) component sets page ordering and successor rules. [Bookmarks](../Addons/Bookmarks.js) binds pages to saved-site IDs through `pins@1`. [PageTabs](../Addons/PageTabs.js) and [SavedSites](../Addons/SavedSites.js) read that channel. [Session](../Addons/Session.js) chooses restore behavior and implements reopen. Sessions, bookmarks and history each have a single native store. Package choices govern presentation, retention and navigation behavior.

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
  "schema": 3,
  "id": "research",
  "version": "1.0.0",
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

[ShelfStore](../Addons/ShelfStore.js) supplies one reading-list record to [ReadingShelf](../Addons/ReadingShelf.js) and [ShelfMatches](../Addons/ShelfMatches.js). [Public services](services.md) walks through creating a contract, extending it and replacing a provider.

## Permissions and lifecycle

* A signed declaration includes its version, file hashes, UI sections, service dependencies and host permissions. Confirm new access before replacing installed code. A top-level script or multi-entry local package waits for review of its exact digest. The package runs with the trust you grant it. Inspect the source of all entries. Editing an entry requires approval again. Safe Mode suspends package execution.
* A service can request `read:browser.history` and `net:sync.example.invalid:443` for a specific export. The broader `browser` permission exposes page control and scripts. The external-page automation API addresses a `pageId`. Its loopback server is separately permissioned. Keep its token private.
* File and SQLite storage are private to service identities. `kernel.sqlite.open("browser")` is rejected. Keep private caches outside replacement state. Secrets use a per-service derived key. A detector runs in a separate WebKit world and must request its site-script capability. Passkey and credential decisions belong to the host.
* A local application is one self-contained HTML document under `application: { contract, html }`. It opens as a browser page, as an editor placement, or both. Listen for `ariachange` and call `await aria.service().state()` to refresh. The bridge exposes only the declared actions of its own managed provider. A provider disappearing unmounts the app. See [Notebook](../Addons/Notebook.js).

## Installation and recovery

Use **Settings → Add-ons → Setups** to share a reproducible configuration based on the signed inventory. Validate a setup in a separate profile. A different hash or unavailable version requires the corresponding catalog. A copied local configuration must reauthorize local scripts. Missing providers keep their data for later recovery.

A fresh root under `Aria3` keeps previous profiles separate. Layout and database versions must match the current schema. Aria refuses incompatible files. The recovery layout provides native navigation and Settings without downloaded code. The application does not include feature scripts. Its signed snapshot lists the choices available for download.
