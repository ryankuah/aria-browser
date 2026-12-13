<p align="center"><img src="docs/media/aria-icon.png" width="88" alt="Aria app icon"></p>

# Aria

A macOS browser where native functionality runs on editable JS add-ons, allowing users to bring their own coding agent to customize browser behavior on the fly. Built on SwiftUI and WebKit, it ships with a layout editor that connects custom sidebar, navigation, and password behaviors directly to app UI layouts.

[Download Aria for Mac](https://github.com/ryankuah/aria-browser/releases/latest) · [Build from source](docs/development.md) · [Report an issue](https://github.com/ryankuah/aria-browser/issues)

**macOS 15 or later · Apple Silicon and Intel · SwiftUI and WebKit**

![Moving the sidebar from the left edge to the right and docking it, adding a Home button to its toolbar, moving the notification list to the left, and snapping the WebView beside the sidebar.](docs/media/layout-editing.gif)

## How it fits together

- **A small native core.** Aria draws the window, the WebView and the basic controls (buttons, labels, the address and Find fields, pickers and dividers) itself, so a window works before any add-on is installed.
- **Features are add-ons.** Tabs, bookmarks, history, downloads, passwords and passkeys, address suggestions, storage, error pages and the rest are JavaScript files in your profile’s `Addons/` folder. They come from Aria’s [signed add-on catalog](Addons), and Aria never updates or overwrites them on its own.
- **Edit while it runs.** The folder is watched, so a saved change applies straight away. Point your coding agent at `Addons/` with the typed API in `aria.d.ts`, and it can change how the browser behaves without a rebuild.
- **Layouts connect it all.** The layout editor places what add-ons provide, such as the tab list, the suggestions list and the autofill panel, into the window’s panels.

## Choose features and a layout

The first time you open a profile, Aria asks which features it should have, then suggests a **Sidebar** or **Top Bar** layout that places them. Each feature’s add-ons download from the catalog as you finish. To change either choice later, choose **Features & Layout…** in **Settings → Layout**. To install, update or remove one feature, use **Settings → Add-ons**.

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

## Write an add-on

Save a JavaScript file in your profile’s `Addons/` folder and its controls become available in the layout editor. Save this as `Addons/DownloadCount.js`, then open the Downloads group in the layout editor and drag the component into a panel.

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

- **Components** (`defineComponent`) draw controls, provide lists, add shortcuts and internal pages, inject `pageScripts` into matching sites, and react to the browser with `on: { pageChanged, tabChanged }`.
- **Service add-ons** (`defineAddon`) provide contracts like `storage@1` or `history@1`. Swap one for another that provides the same contract, such as storage backed by a cloud database, and the add-ons built on it keep working.
- **Behavior is add-on code too.** In the address bar, the arrow keys fill in the highlighted suggestion, and the address closes when you go to another page or tab. Both come from [`Suggestions.js`](Addons/Suggestions.js) through its `highlight` and `on` handlers and `aria.address.preview`.
- **Replace a basic control.** A file named `Button.js`, `Text.js`, `Field.js`, `Picker.js` or `Divider.js` draws that control everywhere it’s placed. Remove the file and the native control comes back.

Password commands expose login metadata only, and secret handling stays inside Aria. [Typed API](Browser/Resources/PanelDefaults/aria.d.ts) · [Catalog add-ons](Addons) · [Add-on architecture](docs/addon-architecture.md)

## Connect Claude Code

Choose the **Claude Code** feature in setup or **Settings → Add-ons**, then open **browser://claude-code** and click **Copy Command**. Paste it in Terminal, and Claude Code can list and open tabs, read pages, click and type, run scripts and take screenshots in your browser. The whole MCP server is an add-on, [`ClaudeCode.js`](Addons/ClaudeCode.js), built on the kernel’s `kernel.http` and `kernel.browser`, so you (or Claude) can add your own tools. Only this Mac can connect, with your profile’s token, and Aria’s own pages such as saved passwords stay out of reach.

## Give each profile a different setup

| In Settings | What you can change |
| --- | --- |
| **General** | Search engine, window material and browser defaults. Open or reveal your downloads folder. |
| **Layout** | Window panels, triggers, buttons, fields, lists, row contents and placement, and **Features & Layout…** to set the profile up again. |
| **Pages** | Open built-in pages and pages supplied by your add-ons, including history. |
| **Add-ons** | Install, update or remove features from the catalog, choose which add-on provides each service, and turn on Safe Mode. |
| **Keybinds** | Reassign browser actions and commands provided by add-ons. |
| **Profiles** | Keep separate features, layouts, add-ons, shortcuts, browsing data and website sessions. Copy a setup into another profile as a starting point. |

For example, a reading profile can keep tabs behind a hover zone and show Find only on **⌘F**. A work profile can have an always-visible tab bar, bookmarks, and a Downloads panel anchored at the bottom. Switch between them from the **Profiles** menu.
