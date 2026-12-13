# Aria Add-on Kernel & Service Architecture

## Vision

Aria is a macOS WebKit browser structured as a **small native kernel** plus **editable JavaScript add-ons** in a single per-profile `Addons/` directory. Users (and their coding agents) can inspect, edit, disable, or swap out any browser feature—storage, history, bookmarks, suggestions, UI components, and future services—without rebuilding the app.

### Core Principles

1. **WebKit only (for now).** The kernel owns WebKit (`WKWebView`), AppKit windows, SwiftUI rendering primitives, OS integration, and security boundaries.
2. **One unified `Addons/` folder.** Existing `defineComponent(...)` UI files and new `defineAddon(...)` service files live together in `<profile>/Addons/`. Existing `Components/` folders are moved to `Addons/` once on upgrade without touching file contents.
3. **Features come from a signed catalog, never automatically.** No add-on ships inside the app. Every add-on lives in this repository's `Addons/` folder and is downloaded from its signed catalog only when the user picks a feature in setup or **Settings → Add-ons**. The basic controls (Button, Text, Field, Picker, Divider) are native, so a profile with no add-ons still draws a working window. Aria never automatically overwrites, patches, or re-installs user add-on files—updates are offered, never applied on their own.
4. **Contract-based dependency injection (`provides` / `requires`).** Feature add-ons depend on **contracts** (e.g. `storage: "^1"`), never on a specific implementation. Swapping `Storage.js` (SQLite) for `SupabaseStorage.js` or `ConvexStorage.js` keeps `History.js`, `Bookmarks.js`, and all dependent add-ons working unchanged as long as the replacement fulfills `storage@1`.
5. **Async document store contract (`storage@1`).** Built around collections, indexes, structured queries, and optional full-text/substring search—asynchronous from the start so local SQLite and remote cloud databases fit equally well. Add-ons that require raw SQL can depend on the optional `sql@1` contract.
6. **Invisible migration & Safe Mode.** Existing `browser.sqlite` tables (`history_visits`, `bookmarks`, `favicons`, `settings`, `addon_kv`) are adopted in place by `Storage.js` without destructive migration. Native Swift providers remain as automatic fallbacks when a service add-on is disabled or fails, and **Safe Mode** turns every service add-on off without modifying user files on disk.

---

## Layer Model

```
┌──────────────────────────────────────────────────────────────────────┐
│ 4. Layout (ui-config.json)                                           │
│    Positions, panels, lists, triggers, prop values (visual editor)   │
├──────────────────────────────────────────────────────────────────────┤
│ 3. UI Components (Addons/*.js — defineComponent)                     │
│    Buttons, fields, overlays, pages, list providers                  │
├──────────────────────────────────────────────────────────────────────┤
│ 2. Service Add-ons (Addons/*.js — defineAddon, JavaScriptCore)       │
│    Storage.js (storage@1, sql@1)                                     │
│    History.js (history@1 ← storage ^1)                               │
│    Bookmarks.js (bookmarks@1 ← storage ^1)                           │
│    [Future: Suggestions, Downloads, Tabs, Session, Detectors, ...]   │
├──────────────────────────────────────────────────────────────────────┤
│ 1. Native Kernel (Swift / WebKit / AppKit / CryptoKit)               │
│    AddonRuntime (JSContext pool, semver resolver, permissions)       │
│    Kernel bindings: sqlite, fs, fetch, events, log                   │
│    WebViews, windows, SwiftUI LayoutRenderer, Safe Mode, Auth/Crypto │
└──────────────────────────────────────────────────────────────────────┘
```

---

## `defineAddon(...)` Format

```js
// @ts-check
/// <reference path="../aria.d.ts" />

export default defineAddon({
  name: "History",
  version: "1.0.0",
  title: "History",
  icon: "clock",
  summary: "Records browsing visits and builds journey trees.",
  provides: { history: "1.0.0" },
  requires: { storage: "^1" },
  permissions: [],
  async setup({ deps, kernel }) {
    const storage = deps.storage;
    await storage.ensureCollection("history_visits", { ... });
    return {
      history: {
        async recordVisit(input) { ... },
        async loadSnapshot(options) { ... },
        async search(options) { ... },
        async deleteVisit(id) { ... },
        async clear() { ... },
      },
    };
  },
});
```

### Fields

- `name`: Unique PascalCase identifier.
- `version`: Semver string (`"1.0.0"`).
- `title`, `icon`, `summary`: Display metadata shown in **Settings → Add-ons**.
- `provides`: Map of `{ [contractName]: semverVersion }`, e.g. `{ storage: "1.0.0", sql: "1.0.0" }`.
- `requires`: Map of `{ [contractName]: versionRange }`, e.g. `{ storage: "^1" }` (supports `"*"`, `"1"`, `"^1"`, `"^1.2"`, `">=1.0.0"`, exact versions).
- `optionalRequires`: Optional contract dependencies passed as `null` when unavailable.
- `permissions`: Explicit kernel capabilities requested by the add-on:
  - `"sqlite"`: Open profile-scoped SQLite databases via `kernel.sqlite` (secret tables `login_credentials`, `passkeys`, `password_never_save` are always denied at the SQLite authorizer level).
  - `"fs"`: Read/write files inside `<profile>/AddonData/<addonName>/`.
  - `"net:<host-pattern>"` (e.g. `"net:*.supabase.co"`, `"net:localhost"`, `"net:*"`): Outbound HTTP(S) `kernel.fetch`.
  - `"events"`: Subscribe/emit on the kernel event bus (also always available for basic notifications).
  - `"browser"`: List, open, navigate and close tabs, run scripts in pages and take screenshots via `kernel.browser`. Aria's own `browser://` pages stay out of reach.
  - `"serve:<port>"` (or `"serve:*"` for any port from 1024 up): Serve HTTP on `127.0.0.1:<port>` via `kernel.http.serve`.
- `setup({ deps, kernel, addon })`: Async function returning an object keyed by each provided contract name (`{ [contract]: ServiceObject }`), with optional `teardown()` hook.

---

## Kernel Bindings (`ctx.kernel`)

| Binding | Permission | API |
|---|---|---|
| `kernel.sqlite` | `"sqlite"` | `open(name)` → `{ query(sql, params?, limit?), exec(sql, params?), transaction(ops), tables(), close() }`. `"browser"` opens the active profile's `browser.sqlite`; other names open `<profile>/AddonData/<addonName>/<name>.sqlite`. Secret tables (`login_credentials`, `passkeys`, `password_never_save`) are strictly blocked via `sqlite3_set_authorizer`. |
| `kernel.fs` | `"fs"` | `readText(path)`, `writeText(path, text)`, `readJSON(path)`, `writeJSON(path, value)`, `exists(path)`, `remove(path)`, `list(path?)`. Strictly jailed inside `<profile>/AddonData/<addonName>/` with path-traversal rejection. |
| `kernel.fetch` | `"net:<pattern>"` | `fetch(url, { method?, headers?, body?, timeoutMs? })` → `{ ok, status, statusText, headers, text, json }`. Only `http`/`https` URLs matching a declared `net:` permission are permitted. |
| `kernel.events` | *(always)* | `emit(name, payload?)`, `on(name, handler)` → unsubscribe fn. |
| `kernel.browser` | `"browser"` | `tabs()`, `open({ url, background? })`, `navigate({ url, tabId? })`, `back`/`forward`/`reload({ tabId? })`, `select({ tabId })`, `close({ tabId })`, `waitForLoad({ tabId? })`, `eval({ code, args?, world?, tabId? })` (code is an async function body; runs in an isolated script world unless `world: "page"`), `screenshot({ tabId?, maxWidth? })` → base64 JPEG, `console({ level?, limit? })`. Only http(s) addresses; `browser://` pages can't be opened, read, scripted or captured. A background tab loads offscreen so it can be read. |
| `kernel.http` | `"serve:<port>"` | `serve({ port }, handler)` → `{ port, close() }`. Listens on the loopback interface only, one request per connection. `handler(request)` gets `{ method, path, query, headers (lowercase names), body (text) }` and returns `{ status?, headers?, body? }` or just a body; a non-string body is sent as JSON. Answer within 150 s. Servers close when the add-on reloads. Anything on the Mac, web pages included, can reach the port, so the add-on checks `Origin` and its own token. |
| `kernel.log` | *(always)* | `info(msg)`, `warn(msg)`, `error(msg)` routed to add-on diagnostics. |
| `kernel.uuid()` | *(always)* | Returns a lowercase UUIDv4 string. |
| `kernel.now()` | *(always)* | Returns Unix timestamp in seconds (`number`). |

---

## Service Contracts

### 1. `storage@1` (Async Document Store)

Every method returns a `Promise`.

```ts
interface StorageCollectionSchema {
  keyPath?: string; // defaults to "id"
  indexes?: Array<{
    name: string;
    fields: string[];
    unique?: boolean;
  }>;
  textFields?: string[]; // fields searched by `search`
}

interface StorageQueryOptions {
  where?: Record<string, JSONData | {
    eq?: JSONData;
    ne?: JSONData;
    gt?: number | string;
    gte?: number | string;
    lt?: number | string;
    lte?: number | string;
    in?: JSONData[];
    prefix?: string;
    contains?: string;
  }>;
  search?: string;
  orderBy?: Array<{ field: string; dir?: "asc" | "desc" }>;
  limit?: number;
  offset?: number;
}

interface StorageService {
  ensureCollection(name: string, schema?: StorageCollectionSchema): Promise<void>;
  get(collection: string, id: string): Promise<Record<string, JSONData> | null>;
  put(collection: string, doc: Record<string, JSONData>): Promise<Record<string, JSONData>>;
  putMany(collection: string, docs: Record<string, JSONData>[]): Promise<Record<string, JSONData>[]>;
  delete(collection: string, id: string): Promise<boolean>;
  deleteWhere(collection: string, where: Record<string, JSONData>): Promise<number>;
  query(collection: string, options?: StorageQueryOptions): Promise<{
    items: Record<string, JSONData>[];
    total?: number;
    nextOffset?: number | null;
  }>;
  count(collection: string, where?: Record<string, JSONData>): Promise<number>;
  clear(collection: string): Promise<number>;
  collections(): Promise<string[]>;
}
```

#### Legacy SQLite Table Adoption in Bundled `Storage.js`

To make the shift invisible for existing users, `Storage.js` adopts existing `browser.sqlite` tables directly when accessed by these well-known collection names:
- `"history_visits"` ↔ SQLite `history_visits` table
- `"bookmarks"` ↔ SQLite `bookmarks` table
- `"favicons"` ↔ SQLite `favicons` table (with base64 BLOB encoding for `imageData`)
- `"settings"` ↔ SQLite `settings` table
- All other collections ↔ `addon_documents (collection, id, data, created_at, updated_at)` table in `browser.sqlite`

Any alternative `storage@1` provider (e.g. Supabase, Convex, Indexed JSON files) simply stores all collections uniformly—`History.js` and `Bookmarks.js` require zero changes.

### 2. `sql@1` (Optional Raw SQL Contract)

Provided alongside `storage@1` by SQLite-backed storage add-ons:
- `query(sql, params?, limit?)` → `{ columns, rows, rowCount, truncated }`
- `exec(sql, params?)` → `{ changes, lastInsertRowId }`
- `tables()` → `[{ name, columns, rowCount }]`

### 3. `history@1` (Requires `storage@^1`)

- `recordVisit({ url, title, tabId?, journeyId?, parentVisitId?, origin? })` → `{ id: string, numericId?: number }`
- `loadSnapshot({ limit? })` → `{ visits, treeNodes, faviconsByOrigin }`
- `search({ query, limit? })` → `{ visits }`
- `deleteVisit(id)` → `boolean`
- `clear()` → `number`

### 4. `bookmarks@1` (Requires `storage@^1`)

- `list()` → `StoredBookmarkDoc[]` (ordered by `position ASC`)
- `save({ id, position, title, url })` → `StoredBookmarkDoc`
- `remove({ id, remaining? })` → `boolean`

### Example: the Claude Code add-on (MCP server)

The **Claude Code** feature shows how far an add-on can go with generic kernel bindings. `ClaudeCode.js` is the whole [Model Context Protocol](https://modelcontextprotocol.io) server. It listens with `kernel.http.serve` on `127.0.0.1:47823/mcp`, answers JSON-RPC (`initialize`, `ping`, `tools/list`, `tools/call`) over Streamable HTTP with JSON responses, rejects non-local `Origin`s, and checks a bearer token. Its tools are built on `kernel.browser`. It keeps the token and server status in `addon_kv` (namespace `claudeCode`) through `kernel.sqlite`. `ClaudeCodePage.js` reads them from `state.db.kv` to show the `claude mcp add` command at `browser://claude-code`, and replaces the token with `aria.db.set`. None of this is MCP-specific in Swift.

---

## Phased Rollout Roadmap

| Phase | Scope | Status |
|---|---|---|
| **Phase 1** | Unified `Addons/` folder, zero auto-updates (`addons-state.json`), `JavaScriptCore` `AddonRuntime`, semver `provides`/`requires` resolver, kernel bindings (`sqlite`, `fs`, `fetch`, `events`), Safe Mode, Settings → Add-ons UI | **Complete** |
| **Phase 2** | Bundled `Storage.js` (`storage@1`, `sql@1` adopting `browser.sqlite`), `History.js` (`history@1`), `Bookmarks.js` (`bookmarks@1`), wired into `BrowserState` with transparent native fallback | **Complete** |
| **Phase 3** | Downloads (`downloads@1` in `Downloads.js`) and Settings/Preferences (`settings@1` in `Settings.js`) on `storage@1` | **Complete** |
| **Phase 4** | Extracted autofill & video page detectors (`AutofillDetector.js`, `VideoDetector.js`) from `PageContentScripts.swift` with live reload and dynamic anchor registration | **Complete** |
| **Phase 5** | Engine-neutral `webview()` render primitive, per-WebView `tabId` command targeting, Session (`session@1` in `Session.js`) & extensible Tabs (`tabs@1` in `Tabs.js`) add-ons | **Complete** |
| **Phase 6** | Kernel `crypto`/`auth`/`vault` (`"secrets"` permission) + Passwords (`passwords@1` in `Passwords.js`) and Passkeys (`passkeys@1` in `Passkeys.js`) storing kernel-sealed ciphertext in `storage@1` | **Complete** |
| **Phase 7** | Open extensible `PanelSettings.PageAnchor` and dynamic anchor discovery in `LayoutEditor` reading add-on-registered anchors while preserving legacy `ui-config.json` compatibility | **Complete** |
| **Phase 10** | `kernel.browser` (`"browser"`) and `kernel.http` (`"serve:<port>"`) bindings, and the Claude Code feature: an MCP server written entirely as add-ons (`ClaudeCode.js`, `ClaudeCodePage.js`) | **Complete** |
| **Phase 8** | Feature setup and the add-on catalog: feature add-ons move out of the app bundle into the repo's `Addons/` folder, published as a signed `catalog.json`; first-run setup picks features, then a layout style that places them; Settings → Add-ons installs, updates and removes features | **Complete** |

---

## Features, Catalog & Layout Styles (Phase 8)

### Repository layout

```
Addons/
  features.json        hand-edited: the features setup offers, and the files each needs
  catalog.json         generated and signed: every file's version, sha256, size, contracts, permissions
  catalog.json.sig     Ed25519 signature of catalog.json (base64)
  *.js                 the add-on and component files themselves
scripts/addon-catalog.mjs   keygen | build | verify
Browser/Resources/PanelDefaults/
  catalog-snapshot.json(.sig)  copy of the signed catalog, so setup can list features offline
  Styles/styles.json           layout styles and which template nodes belong to each feature
  Styles/sidebar.json, topbar.json   the templates, with every feature placed
```

After changing anything in `Addons/`, run `node scripts/addon-catalog.mjs build` (needs the private key at `signing/addon-catalog-ed25519.key` or `$ARIA_ADDON_CATALOG_KEY`) and commit the regenerated catalog, signature and snapshot together with the files. `node scripts/addon-catalog.mjs verify` checks that everything matches the public key in `Info.plist`.

### How the app uses the catalog

- `AddonCatalogStore` fetches `catalog.json` and its signature from `AriaAddonCatalogURL` (`https://raw.githubusercontent.com/ryankuah/aria-browser/main/Addons/`, overridable with `ARIA_ADDON_CATALOG_URL`, which may be a `file://` URL for local testing). A catalog whose signature doesn't verify against `AriaAddonCatalogPublicKey` is ignored; the snapshot shipped with the app is used until a valid one arrives.
- Each downloaded file must match the catalog's size and sha256, and its `minAppVersion` must be at or below the running app's version.
- Choosing a feature installs its files plus any catalog file providing a contract they `require` (for example Tabs pulls in Session, and History pulls in Storage).
- `addons-state.json` records what was installed (`catalogInstalls` with each file's hash), the chosen `selectedFeatures` and `layoutStyle`, whether a new profile still needs setup (`featureSetupPending`), and files setup couldn't download (`pendingCatalogFiles`, retried at launch and from Settings).
- A file is **Update available** when it is unchanged since install and the catalog has a different hash, and **Customized** when it differs from both. Setup never overwrites an existing file; replacing a customized file asks first.

### Layout styles

A style is a template with every feature placed, plus a map from feature id to the template node ids that belong to it. `LayoutComposer` removes the nodes of unchosen features (and the buttons and hover areas of any panel it removes), closes the gaps they leave inside panels (right-pinned rows slide right, top-pinned stacks move up, adjacent dividers merge, fixed-height panels shrink), then applies the style's `rules` (`with`/`without` conditions that remove nodes or set edges, such as moving the page up when the Top Bar loses its bookmarks bar). With every feature chosen the result is identical to the template. `recommendedWhen` lets setup suggest a style for the chosen features.

Features that aren't installed keep working through the native Swift fallbacks where they exist (history and bookmarks storage, sessions); not choosing a feature removes its add-ons and its controls from the layout.


---

## Native Controls & Behavior Hooks (Phase 9)

### Native basic controls

`NativeControls` (Swift) defines and draws `Button`, `Text`, `Field`, `Picker` and `Divider` with the same props, presets, roles and previews their former JS files had. They render through the same piece trees as component files: `LayoutStore.sources` holds an `aria-native:<Type>` marker for each, so instances, list rows and prop resolution are unchanged, and `ComponentRuntime` draws them in Swift instead of sending them to the sandbox. A component file whose `name` matches a native control replaces it; if the file is removed or fails to load, the native control returns.

On upgrade, `LayoutStore.adoptPreviouslyBundledFiles` runs once per profile: copies of the five controls whose SHA-256 matches a version Aria once shipped move to `Addons.backup.<time>/`, and unedited copies of files now in the catalog are recorded in `catalogInstalls` so updates show for them. Edited files are never touched.

### Hooks for add-ons

| Hook | Where | What it does |
|---|---|---|
| `on: { pageChanged, tabChanged }` | `defineComponent` | Runs while the component is active when the active tab commits a navigation (`{ tabId, url }`) or another tab becomes active (`{ tabId }`). A provider runs it once. |
| `highlight(aria, state, local, item, props, input)` | provider | Runs when ↑/↓ move onto a row (`item`) or off every row (`null`). |
| `aria.address.preview(text?)` | SDK | Shows text in the address field without changing what was typed (`state.address.query`), so lists filtering by the address keep their rows. Typing continues from the shown text. |
| `state.address.tabId` | state | The tab that was active when address editing started. |

The omnibox behavior is built from these in `Addons/Suggestions.js`: `highlight` previews the row's `fill`, and `on` ends address editing on a page or tab change (keeping a just-opened new tab's address open).
