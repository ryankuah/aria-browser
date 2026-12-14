# Public services

A service name and a semantic version connect packages independently of their filenames. A UI component declares `services`. A service add-on declares `requires` or `optionalRequires`. The same requests work for browser data and for services invented in JavaScript. The browser retains ownership of WebKit, native data, authentication and recovery.

## Try a replacement

Run [the development build](../scripts/run-local.sh) and install **Spaces**, **Space Templates**, **Bookmarks** and **Alphabetical Bookmarks** from Settings → Add-ons.

1. Press **⌥⌘X**. Create a space and add the current page. Create a second space and switch back. Right-click a space to remove it. Removing it leaves the web pages open.
2. The [switcher](../Addons/SpaceSwitcher.js) depends only on `spaces@^1` and the pages section. The [service](../Addons/Spaces.js) records membership by page ID. [Space Templates](../Addons/SpaceTemplates.js) contributes unused names and normalizes whitespace before create and rename. Disabling that extension leaves existing spaces intact.
3. Copy [RecentSpaces.js](../examples/services/RecentSpaces.js) to the active profile’s Addons folder. Review the source and approve the digest under **Settings → Add-ons**. Choose **RecentSpaces** under **Service Contracts → spaces**. The most recently selected space now moves to the top. The same switcher, membership, metadata and extensions continue working. Select **Spaces** again to return to insertion behavior. Each provider inherits the order left by its predecessor.
4. Choose **AlphabeticalBookmarks** for `browser.bookmarks`. [The provider](../Addons/AlphabeticalBookmarks.js) returns a permutation of the original IDs. Tab shortcuts and saved-site rows receive the selected order. Select **Aria** to restore the stored order.

Spaces groups references to open pages. It does not create profiles or cookie partitions. The switcher shows group members open in the current window. Closing a page removes it from that view. A saved ID can remain in the group until the membership or group is removed.

## Discover the interface

Open **Layout Editor → Behavior → Service contracts**, inspect the profile’s `capabilities.json`, or declare `uses: ["platform"]` and read `state.platform.contracts`. Discovery format 4 describes the active provider, candidates, version, schema, state fields, actions, events, hooks, metadata, contributions, extensions and replacement scope. Native entries include the required state section and an SDK type reference. Discovery omits state values. Consumers can also request `describe` on a compatible contract.

A service owner declares its public surface alongside its implementation. The following complete example uses a profile-scoped counter.

```js
export default defineAddon({
  name: "Counter",
  provides: { counter: "1.0.0" },
  contracts: { counter: {
    schema: "counter/1",
    initial: { count: 0 },
    actions: ["increment"],
    events: ["incremented"],
    hooks: ["increment"],
    contributions: ["presets"],
    metadata: true,
  } },
  setup() {
    return { counter: {
      increment(amount, { state }) {
        if (!Number.isFinite(amount)) throw Error("Expected a number.");
        return { state: { count: state.count + amount }, event: "incremented" };
      },
    } };
  },
});
```

A separate component can also read native bookmarks through the same interface.

```js
export default defineComponent({
  name: "CounterPanel", title: "Counter", opensAs: "overlay",
  activate: [shortcut("cmd+opt+9")],
  uses: ["bookmarks"],
  services: { counter: "^1", "browser.bookmarks": "^1" },
  onOpen(aria) {
    aria.service("counter").state(null, "counter");
    aria.service("browser.bookmarks").state(null, "saved");
  },
  on: {
    serviceChanged(aria, _state, _local, event) {
      const key = event.contract === "counter" ? "counter" : "saved";
      aria.service(event.contract).state(null, key);
    },
  },
  render(_props, _state, local) {
    return column([
      text(String(local.counter?.count ?? 0)),
      text(String(local.saved?.length ?? 0) + " bookmarks"),
      button({ label: "Add", action: sdk.service("counter").increment(1, "counter") }),
    ]);
  },
});
```

The fourth argument names the component-local key for the result. A newer request to that key supersedes an older reply. UI lifecycle, page-event and input-change callbacks can read state and contributions. Mutations need user interaction. Native actions also pass through the existing command and pointer checks.

| Request | Input | Result |
| --- | --- | --- |
| `state` | `null` | Current public state |
| Declared action | JSON payload | The state after the action. Asynchronous native operations publish subsequent changes separately. |
| `describe` | `null` | Capability description |
| `metadata` | `{id}` | The caller’s annotation or null |
| `setMetadata` | `{id, value}` | New value. Null removes it. |
| `contributions` | Point name | Array of `{source, value}` entries in extension-name order |

Extensions can require a service, publish further contracts of their own and provide named callbacks.

```js
export default defineAddon({
  name: "CounterTools",
  requires: { counter: "^1" },
  extends: { counter: { hooks: ["increment"], contributions: ["presets"] } },
  permissions: ["events"],
  setup({ deps, kernel }) {
    const stop = kernel.events.on("service.counter", change => kernel.log.info(change.event));
    return {
      teardown: stop,
      counter: {
        increment(amount) { return Math.min(10, amount); },
        async presets() {
          const { count } = await deps.counter.state();
          return count > 50 ? [1] : [1, 5, 10];
        },
      },
    };
  },
});
```

The runtime checks each extension point against its required contract. Hooks run in ascending add-on name order and pass their return value to the next hook. A thrown error cancels the update. A callback receives the input and a second argument containing the pre-action state and host-supplied caller identity. State changes generate one invalidation bearing the declared event name or `changed`. Components receive `serviceChanged`. Service listeners need an appropriate dependency and the events permission. Events identify the contract, version, provider and originating window where relevant. Consumers request fresh data through the contract.

## Data and authority

- The profile’s `service-state.json` stores the selected owner (package ID and service export), contract, committed state and per-caller annotations for managed services. Changing the provider keeps the same record. Native service records remain in their existing browser stores. Native annotations use the shared metadata mechanism.
- A first installation with competing providers requires an explicit choice. Installing another candidate later keeps the selected provider. When a managed provider disappears, its data stays on disk and the service remains unavailable until the owner returns or the user chooses a compatible replacement. Browser services can recover through the native implementation. Two competing exports with the same service name are rejected. A different package reusing a removed service name must be chosen explicitly before adopting the managed record. Files, SQLite stores and service key derivation use the package and export identity.
- The runtime checks the schema identifier, major version, public members, state keys and top-level value types. A null initial field accepts any JSON value. An optional `adopt(state)` callback must return true to accept existing data. It can validate nested invariants. A rejected selection restarts the previous graph. Incompatible data schemas require an explicit migration outside this switch.
- A fresh managed service initializes its record from the declared initial state. A change of provider checks each active required consumer range, including UI declarations, before committing the owner and state.
- Background service dependencies are read-only for public contracts. Timers, VM setup, a query and an event handler have no user gesture. Mutate a contract from an authorized component action. App documents can write only their own selected managed service. Use `packageQueries` or `packageActions` for an ephemeral response limited to sibling UI exports. Never return a credential value there.
- The host writes state and ownership atomically and refuses to overwrite a file changed outside the runtime. Mutations to a busy contract return an error. Managed state and metadata are limited to 2 MiB each per contract, with 16 KiB per annotation. Use this store for bounded JSON data. It is a plain profile file, unsuitable for secrets.
- Browser collection providers can replace ordering for bookmarks, history visits, recent pages, downloads and profiles. Their `state(rows)` function returns every record ID exactly once. A bookmark hook can change the proposed title while the host preserves the original URL. Page lifetime, credential operations, authentication prompts, permissions and the actual storage engines remain native. Browser replacement providers and browser extensions require the browser permission. A service dependency can use a narrow permission such as `read:browser.history` to read one supported collection. The other supported read scopes are bookmarks, downloads, profiles and settings. They cannot synthesize native user gestures.
- Private kernel helpers such as SQLite, detector scripts and storage adapters expose VM dependencies via `provides` alone. These have no public worker methods or automatic data migration. Service authors are responsible for external systems and any side effects of setup or callbacks. A managed state rollback cannot undo network requests, remote database writes or other independent effects.

The [native integration probe](../tests/ServiceProbe.swift) exercises Spaces, provider rejection and switching, scoped metadata, event delivery, native bookmark ordering and hooks, credential guards, conflict detection and persistence. The [worker tests](../scripts/test-addons.mjs) check the independent switcher’s declared commands and controls.
