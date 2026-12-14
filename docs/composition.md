# Building an Aria add-on

A page belongs to the browser window. A tab, tree node, bookmark, and canvas pane can all refer to that page by ID. Removing a view leaves the page open. Closing the page invalidates every view of it.

Use **Settings → Add-ons** to find the active profile’s files. Components and services live together in `Addons/`. The layout editor and a coding agent both edit `ui-config.json`. Read `capabilities.json` to discover the current packages, events, commands, slots, templates, hooks and active service providers. The [typed API](../Browser/Resources/PanelDefaults/aria.d.ts) lives beside that file in the profile.

## Try the catalog

For an unpublished build, run [scripts/run-local.sh](../scripts/run-local.sh) with Node, Python 3 and Xcode installed. It uses this checkout’s signed catalog and a separate development profile. A fresh profile can start with an address field and a WebView. Choose a shell and features to download their files. The shipping resources contain discovery metadata, the worker prelude and the SDK declarations. Shells and feature scripts are separate downloads.

| Feature | How to try it |
| --- | --- |
| Page Layouts | ⌥⌘K lists installed workspaces. Choose Single page to leave one. Each workspace shortcut also toggles its own layout. |
| Split view | ⌥⌘S with two pages open. Click a pane to focus it. Option-click a link to navigate the opposite pane. |
| Reference desk | ⌥⌘A keeps the current page on the right. Focus another page to change the left side. Press ⌥⌘A on the reference to release it. |
| Adaptive panes | Drag the layout from the library into a panel. The wider axis determines whether its children sit side by side or stack. |
| Comparison grid | ⌥⌘G shows up to four pages in page order. |
| Link follower | ⌥⌘F, then follow a link. The first background child becomes the destination on the right. Following another link on the left reuses that page. |
| Link peek | ⌥⌘E, then Option-click. A new child appears over its parent. Click the parent to return or close the child with ⌘W. |
| Page canvas | ⌥⌘B, then drag page titles. ⌥⌘Z enlarges the focused page or returns to the arrangement. Option-click opens a background child. |
| Page Stacks | In Workbench, type a group name and pick **Add current page**. Filter by group, URL or title. Right-click a page to remove its group. The panel can also be placed from the editor. |
| Activity Cards | In Workbench, open two copies of a URL. Click the duplicate card to switch copies. Audio cards can mute or focus a page. The Activity panel is also available in the editor. |
| Page Tree | ⌥⌘T opens a searchable hierarchy of opener relationships. Right-click for copy and close actions. |
| Profile Switcher | ⌥⌘P switches the browser’s active profile or opens profile management. |
| Reading List | ⌥⌘R saves and reopens links. Each profile uses its own store. With Address Suggestions, type `@read` followed by a title or URL. |
| Search Closed Pages | With Address Suggestions, type `@closed` and an optional search term. Press ↓ and Return to restore the selected page. |
| Temporary Pages | ⌥⌘U excludes a page from session restore and recently closed. Repeat to undo. Activity Cards can also undo this. Browsing history and cookies remain. |
| Calculator and Units | Enable Address Suggestions. Try `(2 + 4) * 7` or `3 mi to km`. Use ↓ to highlight the answer, then Return to copy. Tab inserts a calculator result. |

⌘-click normally opens a background page immediately after its source. The Tabs package supplies ⇧⌘-click for a foreground page. An active workspace can choose a different policy.

## Choose the smallest contract

| Goal | Mechanism | Working example |
| --- | --- | --- |
| Own the window’s initial layout | A headless component exports a `shell` with a unique ID and editable nodes. It can contain zero, one or several WebView hosts. | [WorkbenchShell](../Addons/WorkbenchShell.js) |
| Supply a panel for another layout | A `blueprint` goes in the editor library. A `placement` inserts it automatically when the shell has the named slot. | [PageStacks](../Addons/PageStacks.js) |
| Define a layout algorithm | A headless component exports `arrange`. Panels refer to the provider by name. | [AdaptivePair](../Addons/AdaptivePair.js) |
| Change browser behavior | Declare a priority and matching hooks. Tag pages in a published channel to narrow the rule. | [TemporaryPages](../Addons/TemporaryPages.js), [TemporaryCards](../Addons/TemporaryCards.js) |
| Display live pages | A `workspace` maps page IDs to rectangles. The browser mounts the views. | [SplitView](../Addons/SplitView.js) |
| Add suggestions or cards | A host `accepts` a named versioned channel. A separate provider `contributes` items and their callbacks. | [Suggestions](../Addons/Suggestions.js), [HistoryMatches](../Addons/HistoryMatches.js), [ActivityFeed](../Addons/ActivityFeed.js), [SoundCards](../Addons/SoundCards.js) |
| Offer a reusable operation | A service declares a versioned contract. A component declares the range it understands and requests a method. | [ShelfStore](../Addons/ShelfStore.js), [ReadingShelf](../Addons/ReadingShelf.js) |
| Respond to a shortcut or another add-on | Declare `keys` or a namespaced command in `handles`. Use `aria.run` for commands and public services for replies. | [PageCanvas](../Addons/PageCanvas.js), [Console](../Addons/Console.js) |

### Add an omnibox result

Save this as `Addons/WordCount.js` with Address Suggestions installed. Type `words some text`. The editor generates a row for the new kind. Customize its parts under the Suggestions list. Disable the provider there to hide it for that list.

```js
export default defineComponent({
  name: "WordCount",
  title: "Word count",
  opensAs: "none",
  contributes: "omnibox@1",
  provides: {
    inputs: { query: "address" },
    kinds: { count: "Word count" },
    fields: { title: "text", icon: "symbol" },
  },
  items(_props, _state, { query = "" }) {
    const match = /^words\s+(.+)/i.exec(query.trim());
    if (!match) return [];
    const count = match[1].split(/\s+/).length;
    return [{ id: "answer", kind: "count", title: String(count), icon: "textformat", score: 250 }];
  },
  select(aria, _state, _local, item) {
    aria.copy(item.title);
  },
});
```

The field and host own selection, scrolling and fallback submission. Providers receive bound inputs and the state sections they declare. The renderer assigns a source, namespaces IDs and row kinds, and sends the original payload back to the owning provider for selection, highlight, dismissal, menu actions and eligible keys. The host explicitly opts into ranking, shared deduplication and best-match Tab completion. Ordinary lists keep independent result ordering. A provider can ship `templates` for individual kinds as [Calculator](../Addons/Calculator.js) does. A template becomes an editable Item when first placed.

### Place a panel

1. Give a Panel or WebView a unique `slot` name. Use `window` for a root placement. A contributed panel can expose further slots.
2. Choose free, vertical, horizontal, grid, split or overlay layout. To restrict a slot, specify `panel.capacity` and `panel.accepts`, then use the same `contract` in the placement. In a vertical flow, a child with a fixed height reserves that space. Flexible children split the remainder. Horizontal flow does the same with widths.
3. Give each new placement a stable local ID. Aria prefixes its nodes with the owner’s name. Names beginning with `$` on a field and its list bindings become local to each copy. A field's `linked` value can refer to a sibling list by ID. Copying a panel drops its public slot names.
4. Edit the resulting nodes in the layout editor. The profile owns those edits. The component file continues to define behavior and defaults for new instances. Saving in the editor does not rewrite arbitrary JavaScript.

Changing features on an installed shell reconciles the previous and next defaults by node ID. A deleted item kind or placement stays deleted while it remains known. Switching to a different shell starts from its defaults and backs up the old document. Valid external edits reload. If a pending edit conflicts with an external file, look for `ui-config.local-*.json` before merging. Invalid JSON requires repair or **Back Up & Replace**.

A custom layout provider receives the child IDs and preferred sizes, props, state, local state and the container’s measurements. Return one normalized rectangle per visible child. Out-of-bounds, missing or duplicate child IDs fall back to the panel’s ordinary flow. The [adaptive example](../Addons/AdaptivePair.js) is also an editable blueprint with two page hosts. Replace either with a panel in the editor to reuse the same arrangement algorithm.

### Present several pages

Declare `opensAs: "none"` and `uses: ["pages"]`. The registry exposes the open pages in `pages.all`, including ones presented as saved sites. The workspace callback receives only external pages. The focused ID is nullable. Internal settings and browser pages use the native single-page path. Return normalized rectangles inside the content area. Each page ID must be open, appear once at most, and the plan must include the focused page. Invalid or stale plans fall back to a single page. Fullscreen also uses one page.

Set `movable: true` and handle `paneMoved` to implement drag positioning. `aria.pages.metadata(id, value)` stores JSON for this component and page, up to 16 KiB per page and 256 KiB per component. Null clears the entry. The active workspace, opener relationships and annotations persist alongside the window session. Closing a page drops its annotations. Metadata is scoped for composition and should never hold secrets.

A WebView node can bind to `workspace`, `focused`, `auto` or a specific page UUID. Explicit page bindings get first claim. Aria mounts a page in at most one live host and can draw a preview for a duplicate. The window reconciles stale plans and keeps a host available for focus if the layout has a visible WebView.

Active workspace plans can change plain clicks. A separate `link.route` rule for unmodified clicks needs an explicit choice under **Behavior**. Components using `pages` can also supply modifier rules. Automatic selection uses priority, then stable component name. The permitted dispositions are `source`, `foreground`, `background` and `adjacent`. A plan can identify a specific adjacent page.

### Connect services and UI

Declare a compatible range in `services`, then call `aria.services.request(contract, method, payload, key)`. The reply replaces `local[key]`. Read with `state` and refresh on `serviceChanged`. A component can read service state automatically. Mutations require user input. Native contracts also require their matching `uses` section.

[Spaces](../Addons/Spaces.js), [its separate consumer](../Addons/SpaceSwitcher.js) and [a third-party extension example](../Addons/SpaceTemplates.js) demonstrate a service with hooks and contributions. See [public services](services.md) for a working example, permissions and replacement semantics. A name beginning with `ui.` grants no access by itself.

## Verification and design limits

The [visual browser project](https://www.reddit.com/r/SideProject/comments/1yi8sag/i_made_a_visual_browser_because_i_got_sick_of_tabs/) inspired the spatial workspace. A [discussion in r/browsers](https://www.reddit.com/r/browsers/comments/1vrnufd/which_browser_feature_feels_like_this_to_you_even/) suggested keeping a source page beside a second page that follows its links. The examples explore those interactions using ordinary public APIs.

Opus and Neon reviewed the core. The reviews identified issues around ownership of placements, conflicting edits, isolation of page scripts and services, one live view per page, protected session storage and credential migration. The current design and the [native probe](../tests/PlatformProbe.swift) address those areas. The [JavaScript suite](../scripts/test-addons.mjs) exercises the same worker prelude as the app. Test instructions are in [development](development.md).

The [baseline](../tests/core.sha256) covers the browser, SDK, project and catalog builder before package migration. The [check](../scripts/check-core.mjs) reconstructs it using the [corrections](../tests/core-corrections.json). Generated catalog metadata is excluded. The subsequent [service upgrade](../tests/service-upgrade.json) is tracked separately. The check reconstructs both stages and the original baseline.

- Migrating the classic packages exposed a metadata bug. Clearing a value could leave a JSON null and keep its page tag active. The registry now removes the key explicitly.
- The optional packages ran on that corrected baseline. The temporary-page experiment also exposed a general callback bug. A list provider's global JavaScript shortcut had no render job under its base name. The package uses a separate behavior component and card provider connected by a channel and command. A subsequent platform correction independently resolves named handlers and keeps anonymous callbacks tied to displayed controls.
- Review of that callback path led to one origin policy for direct page actions and routed commands, including address submission, permission changes and recovery commands. The changes apply to all packages. The native renderer has no dependencies on particular workspace or suggestion packages.
- Repeated native input runs exposed a timing bug between typing and selecting an asynchronous result. A list now defers selection and completion until its rendered inputs match. Typing again or switching profiles cancels pending keys.
- Tests of movable panes exposed unreliable pointer delivery over live views. The native renderer reserves the handle region and routes drag input through AppKit. The workspace still owns the placement and stores the resulting coordinates.

### Constraints to consider when designing a package

- One workspace plan is active per window. Additional nested hosts can independently show pages. Internal pages, fullscreen and anchored site controls have native presentation constraints. The current canvas positions up to six live panes at a time. Infinite pan, continuous zoom, suspended-page thumbnails and explicit page eviction would need more native resource controls.
- A profile switch changes all windows. Simultaneous independent profile windows and separate cookie jars per pane would require separate service and data-store lifetimes.
- A field, template, blueprint or shell declared in the layout can be edited visually. An arbitrary JavaScript function generating a view can expose editable properties, but the editor cannot reconstruct that function from a picture of its output.
- Page, field and video anchors are supported. A custom DOM range anchor needs a new geometry contract. Arbitrary request interception and focus-aware plain-key modes for web pages also need additional host APIs.
- Password and passkey management, confirmation and recovery contain native UI. Ordinary presentation, detector scripts, credential panels, activity cards and custom messages can come from packages. An add-on cannot replace the system authentication step.
- Session and history hooks are synchronous rules. A general service that replaces native browser storage, including durable handoff between local and remote owners, is outside the current contract.
