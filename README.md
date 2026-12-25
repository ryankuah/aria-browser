<p align="center"><img src="docs/media/aria-icon.png" width="88" alt="Aria app icon"></p>

# Aria

Aria is a macOS browser with an editable interface. Visual edits and code share the same layout document. Add-ons decide how pages appear, how shortcuts work and which suggestions and notifications you see.

Aria 3.0 uses a new profile directory (`Aria3`); data from earlier versions stays untouched.

[Download Aria for Mac](https://github.com/ryankuah/aria-browser/releases/latest) · [Build from source](docs/development.md) · [Report an issue](https://github.com/ryankuah/aria-browser/issues)

**macOS 15 or later · Apple Silicon and Intel · SwiftUI and WebKit**

![Moving the sidebar from the left edge to the right and docking it, adding a Home button to its toolbar, moving the notification list to the left, and snapping the WebView beside the sidebar.](docs/media/layout-editing.gif)

## How it fits together

- Swift and WebKit manage live pages, navigation, profiles, sessions, permissions, downloads, credentials, history and saved sites. A recovery layout works with no packages.
- Install a window layout and optional features from the [signed catalog](Addons). Tabs, pinned sites, page arrangements, session rules, suggestions and activity cards use the public add-on API.
- Edit the recursive layout, its templates and behavior connections in Settings. A coding agent can read `capabilities.json` in your profile, edit the same `ui-config.json` or add a script under `Addons/`. The [typed API](Browser/Resources/PanelDefaults/aria.d.ts) is also copied into the profile.
- A page can appear in a sidebar, a tree and a canvas at once. Aria owns its native view and routes input to the focused pane. Removing a tab list leaves the pages open.

## Choose features and a layout

Choose a starting point before installing add-ons.

- **Start from scratch** begins with only the native address field and page. No preset or add-ons are required. Pick systems individually, then choose **Open Layout Editor** to arrange their controls or **Finish Setup** to start browsing.
- **Sidebar** puts vertical tabs and a bookmark grid in a panel at the left edge. **Top Bar** keeps the tab strip, toolbar and bookmarks above the page. Both presets start with the recommended options for tabs, the address bar, bookmarks, history and sessions, downloads, passwords and passkeys, and profiles.

On the add-ons screen, click **Install** beside a system and **Options** to adjust it. **All Systems** returns to the list. You can turn off any preset system or change its options. Enabling Space Templates also enables Spaces. Developer Tools starts with the console. Connecting an agent is a separate choice.

Each option shows what it adds and how to use it, including any keyboard shortcuts. Tips update as you change your selection. With **Standard tabs** and **Split View** enabled, drop a web tab on the center of another tab to view both pages side by side. Drop between tabs to reorder them.

**Starting Point** lets you switch between drafts before finishing. **Skip Setup** or **Cancel** leaves the active layout unchanged and keeps files already downloaded. Reopen **Features & Layout…** from **Settings → Add-ons** or **Settings → Layout** to manage the current layout or choose **Change Layout**.

Each catalog layout automatically includes **Web Pages** for its page surface and common shortcuts. **Tabs**, **History**, **Bookmarks** and **Session** can be chosen separately. **Notes** supplies an offline application, a shared document service and a clip button. Press **⌥⌘N** to open it or place it in a panel.

In **Settings → Add-ons → Setups**, export a signed-package setup or import one into a new profile. Review custom property strings before sharing. A setup includes the layout, package versions, file hashes and provider choices. Use the [fork command](docs/development.md#share-an-edited-package) to distribute edited code for separate review.

[Architecture plan](docs/architecture.md) · [Implementation and evidence](docs/delivery.md) · [Extension tests and ideas](docs/extensions.md)

## Edit the layout

Open **Aria → Settings → Layout**. Select a layer to see where it appears and drag it on the canvas. Every change applies live, and **⌘Z** / **⇧⌘Z** undo and redo.

![Expanding the notification list in Layers, selecting the permission and dialog cards, and inspecting the parts of the permission card.](docs/media/window-layout.gif)

- **Give controls a home.** Dock a sidebar beside the page, float the address field over it, or place Downloads and Quick Settings in the same spot. Give each panel its own button, hover zone or shortcut so it appears when you need it. A panel that slides in appears inside its own frame instead of travelling across the window.
- **Design the contents.** Open a panel to arrange its controls. Lists have editable item templates and sections. Choose which parts belong in a tab, a download, a suggestion or a notification. Select a notification item in Layers to work on that card in isolation.
- **Make room for the page.** Move and resize the WebView and the window controls. Docked panels can give their space back to the page when they close. Hold **⇧** while dragging to snap.

## Customize what appears on websites

In the layout editor, the WebView shows an example page with a sign-in form and a video. Double-click the WebView to edit what Aria draws over pages.

- **Autofill list.** Drag it to place it against the sample field, or pick **Below field** or **Above field**. On a real page it hangs from the field being typed in. Double-click a row, such as a saved login or a generated password, to arrange its parts.
- **Video control.** Drag it anywhere on the sample video, or pick a corner. The live control keeps its distance from the nearest video corner as the player resizes.

Saved logins and passkeys are on their own page, **browser://passwords**, where you can also import logins from CSV.

## Try the optional add-ons

- In **Tabs & Workspaces**, choose layouts such as Split View, Comparison Grid, Link Follower, Link Peek and Page Canvas. Press **⌥⌘K** to switch between them. Enable **Reference page** in **Productivity** to keep a page beside the others with **⌥⌘A**. **⌘-click** opens a link in a new background tab even without a Tabs package.
- Enable **Spaces** and press **⌥⌘X** to group open pages. **Space Templates** adds suggested names. Choose a provider in **Settings → Add-ons → Service Contracts**. See [public services](docs/services.md) for a replacement that keeps your data.
- Enable **Page Stacks** and add its panel in **Settings → Layout**. Type a group name and choose **Add current page**. **Page Tree** opens with **⌥⌘T**.
- In **Address Bar**, enable **Calculator** and **Unit conversions** independently. Type `6 * 7` or `10 ft to m`, highlight the answer and press Return to copy it. Tab inserts a calculation result.
- **⌥⌘P** opens the profile switcher and **⌥⌘R** opens the reading list when their features are installed. With Address Suggestions, try `@read` for the reading list or enable Search Closed Pages and try `@closed`.

The [composition guide](docs/composition.md) covers shell slots, editable row templates, services, permissions and current limits.

## Write an add-on

Save the following file as `Addons/DownloadCount.js` in your profile. Review and approve its exact version in **Settings → Add-ons**. Search for DownloadCount in the layout editor and drag it into a panel.

```js
// @ts-check
/// <reference path="../aria.d.ts" />

export default defineComponent({
  name: "DownloadCount",
  group: "Downloads",
  icon: "arrow.down.circle",
  width: 36,
  height: 30,
  render: (props, state) => button({
    icon: "arrow.down.circle",
    badge: state.activeDownloadCount,
    help: "Open Downloads Folder",
    action: "openDownloadsFolder",
  }),
});
```

- **Components** (`defineComponent`) draw controls, provide lists, add shortcuts and internal pages, inject `pageScripts` into matching sites, and react to the browser with `on: { pageChanged, pageFocused }`.
- **Service add-ons** (`defineAddon`) can introduce versioned services such as `spaces@1` and `shelf@1`. The [public API](docs/services.md) also exposes native services such as `browser.bookmarks@1`. Consumers declare the version they understand. A replacement uses the same profile records.
- **Behavior is add-on code too.** In the address bar, the arrow keys fill in the highlighted suggestion, and the address closes when you go to another page or tab. Both come from [`Suggestions.js`](Addons/Suggestions.js) through its `highlight` and `on` handlers and `aria.address.preview`.
- **Replace a basic control.** A file named `Button.js`, `Text.js`, `Field.js`, `Picker.js` or `Divider.js` draws that control everywhere it’s placed. Remove the file and the native control comes back.

Password components request native operations. Ordinary component state contains login metadata. Only the browser can authorize a fill or a passkey operation. [Typed API](Browser/Resources/PanelDefaults/aria.d.ts) · [Catalog add-ons](Addons) · [Add-on architecture](docs/addon-architecture.md)

## Connect MCP clients

Enable **Developer Tools → MCP Server** in setup or **Settings → Add-ons**. Open **browser://mcp**, choose **Set Up** beside a client and click **Create Token**. Copy the configuration for Codex, Claude Code, Cursor or VS Code. For T3 Code and other Streamable HTTP clients, copy the server URL and the value for the `Authorization` header separately.

Each client can run alongside the others. **Manage** lets you replace or revoke a token independently. Clients configured before this update can continue using the existing shared token. Move each to its own token before revoking the shared one.

The server listens on this Mac at `http://127.0.0.1:47823/mcp`. Anyone with a valid token on this Mac can read and control web pages, run scripts and take screenshots. Keep copied configurations out of shared files and source control. Aria’s internal pages stay private.

## Give each profile a different setup

| In Settings | What you can change |
| --- | --- |
| **General** | Search engine, window material and browser defaults. Open or reveal your downloads folder. |
| **Layout** | Window panels, triggers, buttons, fields, lists, row contents and placement, and **Features & Layout…** to set the profile up again. |
| **Pages** | Open built-in pages and pages supplied by your add-ons, including history. |
| **Add-ons** | Install, update or remove features from the catalog, choose which add-on provides each service, and turn on Safe Mode. |
| **Keybinds** | Reassign browser actions and commands provided by add-ons. |
| **Profiles** | Keep separate features, layouts, add-ons, shortcuts, browsing data and website sessions. Copy a setup into another profile as a starting point. |

For example, a reading profile can keep tabs behind a hover zone and show Find only on **⌘F**. A work profile can have an always-visible tab bar, bookmarks, and a Downloads panel anchored at the bottom. Switch between them from the **Profiles** menu. A profile change affects all Aria windows.
