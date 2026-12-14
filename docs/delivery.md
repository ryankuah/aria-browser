# Aria 3 implementation and evidence

[Architecture and acceptance plan](architecture.md) · [Build and test](development.md) · [Editor and packages](composition.md) · [Public services](services.md) · [Extension cases](extensions.md)

## Result

This checkout has one active platform. A new profile can start with a native address field and page surface, or install a shell and browser features from the signed catalog. Browser data and WebKit objects stay with the host. The user can change the installed code, layout, rules and supported service providers independently. This is a breaking refactor of the macOS application. Existing SwiftUI, WebKit and protected browser infrastructure were reused.

The application targets **3.0.0, build 50**. The new root is `Aria3` under the bundle's Application Support directory. Catalog and manifest schema 3, layout and database format 19, discovery format 4 and shared setup format 1 form the new baseline. There is no old-profile conversion. A different root, WebKit data-store identity and Keychain service keep the previous installation's data separate. Older profiles remain on disk. Aria 3 does not offer to import their saved sessions or credentials.

| Boundary | Implemented | Limit |
| --- | --- | --- |
| Installation | Catalog signature, digests, dependency resolution, staged file replacement, rollback on write errors, profile-bound approvals and review of expanded catalog access | Requires network or a local source to install uncached features. File rollback does not guarantee crash recovery midway through a multi-file update. |
| Browser | Page registry, focused page and visibility, native view placement, snapshots, navigation, records and protected operations | One live WebView per page. The selected profile applies across windows. |
| Add-ons | Local files, multi-entry manifests, signed features and shells, declared capabilities, rules, services and isolated page scripts | Trust is granted to code. The broad browser automation permission is powerful. An approval prompt cannot verify what arbitrary code will do. |
| Public services | Twelve native contracts, a shared client for installed services, managed state, actions, events, hooks, contributions, private annotations, dependency checks and provider handoff | The host accepts specific projections and policies over browser data. A package cannot replace a credential authority, open the browser database or impersonate a user gesture. |
| Editor | Package library, hierarchy, typed properties, shared defaults, per-instance overrides, compound copies, editable list kinds, slots, flow, custom geometry, wiring, external saves and draft recovery | Arbitrary JavaScript and the DOM are edited in source. Blueprint structure is copied on placement. Structural three-way upgrades of existing copies are not automated. |
| Applications | Self-contained Notes HTML in a page and a panel with distinct nonpersistent WebViews, shared managed state, a separate button and provider revocation | A document has one same-package contract. No arbitrary process execution, general web bridge or multi-file asset server. |
| Sharing | Setup export pinning signed packages, provider choices and layout. Import into a fresh profile. An authoring command creates unsigned local forks with base hashes, a change set and permission declarations. | A setup needs the exact catalog inventory and excludes executable edits. Review custom labels, URLs and field values. An unsigned fork requires independent review. |

## Default suite

The [catalog definition](../Addons/features.json) contains **27 feature packages, 3 shells and 60 executable files**. Each layout includes Web Pages automatically. Setup offers 26 optional features with 11 preselected. Selecting one feature can enable its dependencies. Skip Setup installs no packages. The table lists the 12 packages installed by default.

| Selection | Package responsibilities |
| --- | --- |
| Web Pages | Page surface and overlay slot, navigation controls, Find and zoom shortcuts, insertion and close rules, ⌘-click in the background and ⇧⌘-click in front |
| Tabs | Page ordering and successor policy, editable rows, drag, mute, close and numeric shortcuts |
| Session controls | Capture, restore and reopen decisions over native snapshots |
| Address Suggestions | Editable field, list and templates, search fallback, history, open pages and saved sites |
| Bookmarks | Stable saved-site pins, editable grid and commands over browser records |
| History | Visit recording policy, history view and search |
| Downloads | Progress, actions, cancel, retry, reveal and open requests |
| Passwords & Passkeys | Isolated detector, credential panel and commands. The browser retains secure storage, authentication, protected prompts and management operations. |
| Error Pages | Failure detail, navigation and retry UI |
| Quick Settings Panel | Browser setting controls |
| Profile Switcher | Profile picker and list |
| Activity Cards | Extensible list for notices, sound and duplicate-page cards |

Sidebar, Top Bar and Workbench consume the public exports. The optional packages include six workspaces, Spaces and its extension, a tree, stacks, calculations, reading list, temporary pages, video controls, Notes and an agent integration. The [example service replacement](../examples/services/RecentSpaces.js) and [integration fixtures](../examples/extensions) are separate from the default catalog.

## Review record

Opus and Neon reviewed the plan before implementation. Both then examined the implementation against it. Their reviews were design and code reviews. The build and runtime checks below were run separately after corrections.

| Review | Findings and action |
| --- | --- |
| Opus, plan | Defined grants, scoped storage, high-trust automation, executable fork provenance and the boundary between an editable host placement and native page operations. |
| Neon, plan | Specified offline recovery, stable instance ownership, shared app data, provenance, replacement state and validation boundaries. |
| Opus, implementation | Removed interactive authority from background service dependencies. Preflight consumer ranges and roll back a failed switch. Recheck signed bytes when duplicating a profile, export active providers and review widened access before replacing catalog entries. |
| Neon, implementation | Made application placements live and revocable, repaired shortcut coexistence, flow editing, property inheritance, copied input links, overlay reconciliation and setup validation. |
| Follow-up tests | Safe Mode uses a temporary recovery document and refuses to write it over the saved file. Provider choices and private service stores now include the package ID. A different package with the same export needs explicit selection. Duplicate service names cannot win through load order. |

The platform changed during implementation where the reviews exposed missing primitives. The main changes were package identity, approval and activation, service scope, private stores, the offline app host, revision handling and recovery. [The kernel check](../scripts/check-core.mjs) records the resulting source baseline and rejects dependencies on optional feature names or removed APIs. This check detects future drift. It does not establish that the platform was unchanged throughout the refactor.

## Verification on this checkout

| Check | Result |
| --- | --- |
| Xcode macOS arm64 | Debug and Release succeeded with signing disabled. The isolated Aria Local build also succeeded. |
| Distribution contents | Inspected all three built resource directories. Only the sandbox prelude shipped as JavaScript. The SDK, prelude, catalog snapshot and signature matched the checkout byte for byte. |
| Catalog and source guard | Signature and all 60 file hashes verified. The kernel and SDK matched [the recorded hash](../tests/core.sha256). |
| JavaScript | TypeScript `--allowJs --checkJs` succeeded for the catalog and both example packages. [Worker and authoring checks](../scripts/test-addons.mjs) passed all 14 groups, including the in-memory agent transport, extension controls and fork generation. |
| Native | Core-only, service and full runs passed. The full run logged 30 groups using the built app module, disposable profiles, AppKit events, WKWebView and local fixtures. |

* [Platform probe](../tests/PlatformProbe.swift) covered an empty profile, unsupported formats, scoped local package discovery, recovery, link routing, pane focus, the 12 default packages and all three shells. Hosted windows exercised keyboard navigation, calculation completion, Escape, bookmarks, reopen, history, profile changes, canvas dragging, comparison panes, reference and follower behavior, downloads and retries, sign-up overlays and video controls.
* [Package probe](../tests/PackageProbe.swift) exercised failed setup, a dependency cycle and transitive selection, repeated video overlay removal and reinstallation while preserving an edited tab label, copied bindings, shared and local settings, setup round trips, wrong versions and unauthorized files. Notes opened simultaneously in a browser page and a panel. Edits propagated, navigation and unauthorized bridge calls were denied, and disabling then restoring its provider removed and remounted the views.
* [Service probe](../tests/ServiceProbe.swift) covered an independent contract, a separate consumer, a third-party extension, selection, handoff, incompatible consumers, rejection, handback, persistence, private namespace isolation and external write conflicts. It also exercised a browser collection projection, a denied credential override, a filtered research replica and a vault presentation request against [loopback fixtures](../tests/fixtures.py).

## Remaining limits and release checks

* The browser integration run omitted the optional live agent server. The worker test exercised its tool listing in memory. No external agent was connected. No live password vault, cloud account or real user history was used.
* The CLI companion and history examples demonstrate an integration protocol. They are not production integrations. External autofill needs a protected handoff primitive. Complete multi-device history needs account, deletion and conflict semantics plus a native change feed and write interface. See [extension decisions](extensions.md).
* Automated tests cover selected layout operations and interactions. Physical trackpad gestures, input methods, multiple monitors, all editor drag/resize and undo combinations, live consent dialogs, Keychain prompts, real passkey sites and prolonged use remain manual release checks.
* The GitHub catalog was not published. No signed universal build, DMG, notarization, Sparkle update, installed application replacement or live profile migration was performed. Run [Aria Local](../scripts/run-local.sh) to use this checkout and its local catalog.
