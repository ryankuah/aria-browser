<p align="center">
  <img src="docs/media/aria-icon.png" width="100" alt="Aria app icon">
</p>

<h1 align="center">Aria</h1>

<p align="center">A minimal, native browser for macOS.</p>

<p align="center">
  <strong><a href="https://github.com/ryankuah/aria-browser/releases">Download for Mac</a></strong>
  &nbsp; · &nbsp;
  <a href="https://github.com/ryankuah/aria-browser/issues">Report an issue</a>
  &nbsp; · &nbsp;
  <a href="docs/development.md">Build from source</a>
</p>

<p align="center"><sub>macOS 15+ &nbsp; · &nbsp; Apple Silicon & Intel &nbsp; · &nbsp; SwiftUI + WebKit</sub></p>

> [!WARNING]
> **Under active development.** Aria is experimental and not yet polished. Features may be incomplete, and bugs may affect browsing, downloads, or saved data. Use it as a secondary browser, keep backups of important data, and avoid relying on it for sensitive or critical tasks.

![Aria displaying NASA’s Webb website with its sidebar hidden and a thin frame around the page.](docs/media/aria-browser.png)

<p align="center"><sub>Captured in Aria 1.5.4, the current development build. Public releases may differ.</sub></p>

## More room for the web

Aria gives almost the entire window to the page. A thin bezel frames what you’re reading, watching, or working on.

New profiles start with the Arc layout and its edge-hover sidebar. In **Settings → Layout**, you can switch to Chrome style, with tabs, an editable address bar and a bookmarks bar along the top, or start with an empty layout.

## A new tab, without losing your place

In Arc style, press **⌘ T** and a floating search field appears over your current page. Type a website or search query, then press **Return** to open it. Your page stays in view until you’re ready to go.

Suggestions help you return to visited pages and switch to tabs you already have open.

![Aria’s floating new-tab prompt with swift.org entered, followed by the Swift website opening.](docs/media/new-tab.gif)

## Familiar controls. A lighter interface.

Swipe with two fingers to move back and forward through your browsing history. Adjust page zoom from the keyboard. In the standard layout, use **⌘ F** to find text and **⌘ G** to step through matches.

Built with **SwiftUI and WebKit**, Aria uses the web engine supplied with macOS.

![Aria’s compact find panel searching for Webb and stepping through matches on the page.](docs/media/find-in-page.gif)

## The everyday details

| Feature | What you can do |
| --- | --- |
| **Tabs & bookmarks** | Drag to reorder tabs, keep favourite sites in the bookmark shelf, and mute tabs playing audio. |
| **Session restore** | Return to your open tabs after relaunching, or reopen a tab you just closed. |
| **Downloads** | See progress and transfer speed, open completed files, and reveal them in Finder. |
| **Your choice of search** | Choose Google, DuckDuckGo, or Brave. |
| **Saved passwords** | Save website passwords in the macOS Keychain. They're offered and filled only on the exact site they were saved for. |
| **Profiles** | Keep separate profiles, each with its own layout, components, keybinds, history, passwords and cookies. Switch from the **Profiles** menu. |
| **Components** | Every control around the page is a JavaScript component you can edit, replace or remove. |
| **Site permissions** | Control camera and microphone access for the current website. |
| **Appearance** | Choose a simple bezel, or Liquid Glass on macOS 26 and later. |

## Settings

Open **Aria → Settings…** to manage the active profile.

- **General** includes the default browser, search, window material, downloads and storage.
- **Layout** includes the visual editor and the Arc and Chrome style presets. Drag a component from the component strip onto the canvas.
- **Pages** lists Settings, History and the pages your components add. Select a row to open it, or use **Source File** to edit it.
- **Keybinds** groups browser and component shortcuts by function, using the same groups as the layout editor's component tabs. Browser defaults cover navigation and tabs.
- **Profiles** lets you create, rename, switch and delete profiles, or copy a profile’s layout, components and keybinds.

To switch between Arc and Chrome, open **Settings → Layout → Layout Style…**, choose a preset and press **Save** to apply the draft. To recover a missing page area, choose **Aria → Reset Layout to Default**.

## Customize the layout

Aria ships the browser controls, Find in Page, Page Zoom, Developer Console, Password Manager and Page Accent as editable files. Each profile receives its own copies in `Components/`.

### The layout editor

Open **Settings → Layout**. Everything is placed freely: there are no rows, columns or spacers. It has four parts:
- **Layers** takes over the left sidebar when you open Layout. Choose **Back to Settings** at the top to see the settings pages while keeping the editor open. Choose **Layout** again to return to Layers. Layers start collapsed. Each panel groups its trigger (Button or Hover zone) and Panel body. Select either to edit its position and size.
- **The component tabs** above the preview group available items by function, including Sidebar, Navigation, Downloads and Notifications. You can place the **WebView**, the **Traffic lights** (the window's close, minimize and zoom buttons), a **Panel**, and the individual placeable components. Panel triggers are configured on their panel.
- **The preview**, in the middle, is drawn with the real controls.
- **Notification area** is the outlined region where notifications slide in and stack. Move or resize it on the canvas, and choose which edge new cards arrive at, the spacing, how many show at once, and the slide. It holds a **Download**, **Permission** and **Notice** card, each with its own example. Select a card in Layers to preview it at the arrival edge. Double-click the selected card to drag its parts: icon, source, title, message, progress bar, buttons and close button. Each kind of card keeps its own arrangement, height and look. Add parts from the Notifications tab while a card is open.
- **Find in Page** and **Page Zoom** are ordinary panels with keybind triggers, listed in Layers like the sidebar.
- **The inspector**, on the right, shows trigger controls when you select a panel’s main layer. Other components show their settings or content, such as the links saved in Bookmarks.

How placing works:
- **Placing.** Drag anything from the strip onto the window. Click an item to select it, then drag to move it or use its handles to resize it. Clicking outside clears the selection. ⌘C copies the selected item, ⌘V pastes into the current editing level, and ⌘Z undoes one edit or drag. Hold ⇧ to snap to edges and neighbours.
- **Panels.** A panel is a box that holds components, like the Arc-style sidebar or the Chrome-style toolbar. Enable **Always showing** to keep it visible. Otherwise choose **Button** or **Hover zone** under **Triggered by**. The trigger and panel body have independent positions. A Downloads or Quick settings button can sit inside the sidebar while its panel opens anywhere in the window. Double-click a panel to zoom in on it, then drag things into it and place them inside it. Click outside it, press Esc or choose **Done** to zoom back out.
- **Traffic lights.** Place them anywhere, in the window or inside a panel. When they aren't placed, macOS shows its own in the top-left corner.
- **Docking.** Drag the WebView's edges to make room. Drop a component or panel beside it and it fills the gap; dragging its inner edge resizes both. Hold ⌥ to place it freely instead. When a docked item closes, the WebView grows back into the space, unless you turn off **Fill gaps of closed components**.
- **What shows.** Components and panels that something opens are hidden until you select them, so the window looks as it does when they're closed. Use the eye beside a hidden panel to keep it visible while selecting another. Hover areas are drawn in orange. Double-click a hover area to show what it opens. Double-clicking a component opens its file.

Press **Save** (⌘S) to apply the layout, or **Revert** to discard your changes. Unsaved changes are kept if you switch to another Settings section and come back.

### Component files

Aria watches your profile's `Components/` folder, so adding, editing or deleting a `.js` file reloads it straight away.

Each profile keeps its components in `Components/`, their type declarations in `aria.d.ts`, the window layout in `ui-config.json`, shortcuts in `keybinds.json` and its data in `browser.sqlite`. The first profile lives in `~/Library/Application Support/com.ryankuah.browser/`; others live under its `Profiles/` folder. When a profile's `ui-config.json` is from another layout version, Aria starts that profile over with the Arc layout and fresh components. It keeps the old files as `ui-config.backup.<time>.json` and `Components.backup.<time>/`.

For example, save this as `Components/DownloadCount.js` and Aria detects it immediately — then drag **DownloadCount** from the editor strip into the window (or use `opensAs: "overlay"` to activate it right away).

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

`group` names the layout editor tab and Keybinds section the component is listed under. Any name other than the built-in ones gets its own tab.

A component can draw where it is placed, open as an overlay, or provide only key bindings and command handlers with `opensAs: "none"`. Use `hover({ edge, size, closeDelay })`, `shortcut(keys)` or `when(test)` to control visibility. A component with `alwaysOpen: false` can be opened by another component. A panel opens the same way, by its name: `open("panel:sidebar")`.

`render(props, state, local)` returns a tree of native controls. Choose from rows, columns, layers, scrolling areas, text, icons, favicons, buttons, switches, progress bars, text fields and drag regions. Pieces can have tap actions, context menus, drag payloads, drop handlers and hover styles.

Keep each component to one thing, like a button, the address bar or the tab list, and arrange them with panels in the layout editor. `width` and `height` give a component's size when it's first placed. A component that leaves out `height` fits its content, up to the space it's placed in, so a popup like quick settings grows from the edge it's pinned to.

Any piece takes `grow`, `width`, `height` and `padding`. A `false` or `null` child is skipped, so `state.isLoading && text("Loading")` works.

Use a command name for simple actions or supply an argument, such as `run("selectTab", tab.id)`. A function action receives `(aria, state, local, event)`. It can update local state, open or close components, navigate, open tabs and run commands. Use `keys` to bind an action and `handles` to supply its behavior when invoked from a menu, shortcut or another component. Local state resets when the component closes.

Every component receives the active page address, navigation availability, appearance, tab count and active download count. Declare additional data in `uses`, for example `uses: ["tabs", "downloads"]`. The sections are `tabs`, `bookmarks`, `downloads`, `history`, `page`, `settings`, `profiles`, `db`, `passwords`, `console` and `notices`. Database and password commands only work for a component that declares the matching section.

- **Page code.** `pageScripts` injects code into matching pages. Page code calls `aria.emit(name, data)` and the component's `onPageEvent` handler receives it, along with the page's real origin.
- **Notifications.** Any component can show a notice with `sdk.notices.show(...)`. Camera and microphone requests also appear as notices. They appear as cards in the layout's notification area. Answering one needs a real click. If the layout has no notification area and no active component uses `notices`, WebKit shows its own prompt instead.
- **Database.** `sdk.db` runs SQL on the profile's `browser.sqlite`. Queries are read-only, writes can't touch the core browser tables, and other database files can't be attached. Each component also gets its own key-value namespace.
- **Passwords.** Passwords stay in the macOS Keychain. Components see only the site and username. Filling or copying a password needs a direct user action, and filling is refused on any other site.

See the [typed component API](Browser/Resources/PanelDefaults/aria.d.ts) for all controls, state fields and commands. The [bundled components](Browser/Resources/PanelDefaults/Components) include working examples of suggestions, drag-and-drop, keyboard bindings and conditional panels. Files run in disposable WebKit workers with a one-second time limit. The editor reports load and render errors.

## Get Aria

1. Download the DMG from [GitHub Releases](https://github.com/ryankuah/aria-browser/releases).
2. Open it and drag **Aria** into **Applications**.
3. Launch Aria and press **⌘ T** to start browsing.

Requires **macOS 15 or later**. Install updates from the releases page.

<details>
<summary><strong>Keyboard shortcuts</strong></summary>

| Action | Shortcut |
| --- | --- |
| Open a new tab | ⌘ T |
| Edit the address | ⌘ L |
| Close the current tab | ⌘ W |
| Reopen a closed tab | ⇧ ⌘ T |
| Find in page | ⌘ F |
| Next / previous match | ⌘ G / ⇧ ⌘ G |
| Show history | ⌘ Y |
| Zoom in / out / reset | ⌘ + / ⌘ − / ⌘ 0 |

Rebind any of these in **Settings → Keybinds**. Components can add their own, such as ⇧ ⌘ P for the password manager.

</details>

<details>
<summary><strong>Build and release</strong></summary>

Open `Browser.xcodeproj` in **Xcode 26 or newer**, select the `Browser` scheme and your development signing team, then run.

See the [development guide](docs/development.md) for DMG packaging, signing, and notarisation.

</details>

---

Made by [Ryan Kuah](https://ryankuah.com). Website content shown in the demos belongs to [NASA](https://science.nasa.gov/mission/webb/) and [Swift.org](https://www.swift.org/).
