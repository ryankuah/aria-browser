# Extending Aria

Start with the [architecture](architecture.md), [editor cookbook](composition.md) and [service guide](services.md). This page separates working code from proposals. The test environment used disposable profiles, synthetic visits and local HTTP fixtures. It did not contact a real vault, run an external password CLI or upload personal history.

## How to choose an extension point

1. Start with a user action and its destination. If the action changes appearance, edit a placement, blueprint or row template. If it changes how an existing operation is chosen, use a rule, workspace or provider. Reuse the same page or record IDs.
2. Read the active profile's `capabilities.json`. Check version ranges, permissions, available actions, slots, services and providers. Consume a contract before introducing another storage owner. For a new domain, publish a contract and keep transferable state separate from private caches.
3. Choose the least access that allows the feature to work. A script that reads visits can ask for `read:browser.history`. A remote destination also needs its own host grant. Treat those grants together as permission to send data off the device. Inspect the code for filtering, consent and failure behavior.
4. For a new native operation, describe who authorizes it, how the host identifies the target and what happens when the profile or page changes. Keep vendor-specific behavior in a package or companion.

## Spatial research and alternative navigation

The [visual-browser example](https://www.reddit.com/r/SideProject/comments/1yi8sag/i_made_a_visual_browser_because_i_got_sick_of_tabs/) and its [r/browsers discussion](https://www.reddit.com/r/browsers/comments/1yhnevo/i_made_this_canvas_browser_because_i_got_sick_of/) motivated the canvas. Other users described [split-screen browsing](https://www.reddit.com/r/browsers/comments/1ib9m94/does_anyone_know_a_browser_with_splitscreen/) and [managing research across many tabs](https://www.reddit.com/r/browsers/comments/1v0mkc7/how_do_you_manage_lots_of_browser_tabs_when/). These are design prompts. The proof is what Aria can actually run.

| Working package | How to try it | What the host supplies |
| --- | --- | --- |
| [Page Canvas](../Addons/PageCanvas.js) | Install Page Layouts. Press ⌥⌘B, drag a title and press ⌥⌘Z to zoom the focused page. | Up to six live web pages in this add-on, normalized geometry, movement events and page metadata. Continuous pan and automatic off-screen eviction remain open. |
| [Split View](../Addons/SplitView.js) and [Compare Grid](../Addons/CompareGrid.js) | ⌥⌘S or ⌥⌘G. Click a different page, then press ⌘L. | One keyboard focus among several live pages. Zoom, Find and navigation follow that focus. |
| [Follower](../Addons/Follower.js), [Reference Desk](../Addons/ReferenceDesk.js) and [Link Peek](../Addons/LinkPeek.js) | Try ⌥⌘F, ⌥⌘A and ⌥⌘E separately. Follow links, hold one reference or inspect a child in an overlay. | Source IDs, link disposition, pane reuse, opener relationships and annotations. |
| [Page Tree](../Addons/PageTree.js), [Stacks](../Addons/PageStacks.js) and [Spaces](../Addons/Spaces.js) | Compare an opener tree, page tags and named sets. Replace Spaces with [Recent Spaces](../examples/services/RecentSpaces.js) using the [handoff walkthrough](services.md). | One page registry, private metadata and portable contract data. Closing a view leaves the page open. |
| [Reading List](../Addons/ReadingShelf.js), [address results](../Addons/ShelfMatches.js) and [calculator](../Addons/Calculator.js) | Save a page, type `@read` or an expression in the address field, then use the arrow keys, Tab or Return. | A shared query, provider-specific row templates, routed actions and service invalidations. |
| [Notes](../Addons/Notebook.js) and [clip button](../Addons/NoteButton.js) | Install Notes. Open a page with ⌥⌘N, place the app in a panel, save an edit or clip a page. | Isolated HTML documents, one [managed record](../Addons/NotesStore.js), separate mounts and a restricted bridge. No web server is needed. |

## Vault or CLI companion

[Vault Launcher](../examples/extensions/VaultLauncher/manifest.json) has two exports. Its [button](../examples/extensions/VaultLauncher/VaultButton.js) enables on an external HTTPS page. A user action sends the hostname to the [service](../examples/extensions/VaultLauncher/VaultLauncher.js). The service checks the action origin and host format, calls the configured endpoint and accepts an empty 204 response. Only a presentation acknowledgment enters the service record. The hostname is a UI hint. A companion must never treat that hint as proof that it can release a credential.

The [fixture](../tests/fixtures.py) accepts a synthetic host and starts a fixed, harmless subprocess. No browser-controlled text becomes executable input. This checks the service-to-companion boundary. The example URL uses `.invalid`. To build a real integration, a separate desktop application would authenticate requests, handle pairing, show its own trusted site and account selection, and use the vendor's supported authorization. See [1Password desktop authorization for the CLI](https://developer.1password.com/docs/cli/app-integration/) and [SDK options](https://developer.1password.com/docs/sdks/). No vendor integration is included.

Opening trusted companion UI can use this pattern today. Automatic fill from an external vault would require a host capability that binds a short-lived reference to the verified origin, frame, field, user action, profile and navigation generation. It would need a native confirmation and cancellation on navigation. Secrets must stay outside general JavaScript state, logs, setup exports and clipboard automation. Do not implement fill by giving a package shell or unrestricted page access.

## History replication over an API

[Research History](../examples/extensions/HistoryReplica/manifest.json) is an independent, manually triggered replica. The [sync control](../examples/extensions/HistoryReplica/SyncButton.js) calls the [service](../examples/extensions/HistoryReplica/HistoryReplica.js). It has read access to browser history and one network destination. The host remains authoritative for visits.

1. Select only URLs matching `https://research.example.invalid/articles/<id>` in the available history snapshot. Send the public article ID and most recent visit time. Omit titles, query strings, fragments and all other hosts.
2. Read the remote array and its entity tag. Validate entries, rebuild them from the two permitted fields, merge by ID and order deterministically. Refuse archives over 1,000 distinct entries.
3. Send a conditional PUT using `If-Match`. On a 412 conflict, fetch and merge again, for up to three attempts. See [HTTP conditional writes](https://www.rfc-editor.org/rfc/rfc9110.html#name-if-match).
4. Commit the returned revision only after success. A replay converges without adding duplicate articles. Remote entries appear in the replica and never become invented native visits.

The [service probe](../tests/ServiceProbe.swift) substitutes a loopback destination and verifies denied reads, redaction, a competing update, replay and repair of extra fields. A real cloud service needs account authentication, device revocation, data retention and deletion semantics, encryption, retry scheduling and a backend. A full bidirectional browser-history service also needs a native incremental change feed and an authorized import/delete API. The replica deliberately cannot restore or delete browser history.

## More designs to test

The following are design assessments unless a code example is linked above. Each includes a test that could disprove it.

| Idea | Smallest implementation | Decisive test or missing capability |
| --- | --- | --- |
| Research trail by question | Reading list service plus opener graph and notes | A page can belong to two trails without creating a second live WebView. |
| Search-specific split rules | A workspace with host rules, source tags and an adjacent pane | Opening a result from the target never nests a new follower. |
| Shopping comparison | Three panes and a list storing product URLs and user notes | Removing one tile keeps unrelated pages and their focus intact. |
| Pin a translation beside the original | Two pages, an explicit action and an allowlisted API | Ask before sending text. Native selection geometry is needed to anchor a bubble to arbitrary text. |
| Meeting dashboard | Grid, editable toolbar, local agenda app and a scoped calendar service | Revoking calendar access leaves the local agenda usable. Account login needs a provider or companion. |
| Shared reading queue | Replace a managed queue provider, keep the same sidebar and suggestions | Failed adoption preserves the original provider and entries. Remote writes need their own conflict protocol. |
| Privacy-preserving activity report | Read-only history service, local aggregation and offline charts | Verify no network permission and no titles in the aggregate. |
| Research citation helper | Button, focused URL and title, editable citation template | A background event cannot copy data without a user action. |
| Calculator with exchange rates | Suggestion contributor and a cached rate service | Typing does not send the query. An expired rate displays its date. |
| Project launchers | Named URL sets, a panel and explicit page-open actions | A lifecycle callback cannot open an unbounded set of pages. |
| Inbox for downloads and failed jobs | Multiple card providers for the same list | Disabling one source leaves other cards, focus and keyboard actions intact. |
| Audio mixer | Audio cards with mute and focus actions | Per-site volume ramps or simultaneous capture need additional media controls. |
| Branching session timeline | A service snapshots selected URL sets on demand | Opening saved URLs works. Full WebKit back stacks and crash checkpoints need a native API. |
| Assistance from a local model | Approved service with a fixed API destination and a panel | Only user-selected text leaves the browser. A native selection API may be required. |
| Collaborative whiteboard | Self-contained HTML app, service state and a networked provider | Two visible mounts converge. A remote relay and conflict handling are separate work. |
| Keyboard-only link hints | A page script and an overlay | Global single-key priority, protected pages and input methods require deeper key routing. |
| Ad filtering | Declarative rules package | Blocking subresources before load needs a native WebKit content-rule capability. |
| Hundreds of sleeping pages | A workspace storing coordinates and a thumbnail index | Requires explicit discard, restore and snapshot budgets. A six-page canvas does not establish this. |
| Two authenticated accounts side by side | Independent session partitions per pane | Needs separate WebKit data stores, permissions, routing and service lifetimes. Profiles currently switch together. |

## Reproduce locally

Run `node scripts/test-addons.mjs` for the worker and fork checks. Run `ARIA_SERVICES_ONLY=1 scripts/test-platform.sh` for the isolated service fixtures, then `scripts/test-platform.sh` for the full browser. See [development](development.md) for dependencies. Both example manifests can be copied into a profile's Addons folder for inspection. They stay inactive until locally approved and cannot reach a real destination as supplied.
