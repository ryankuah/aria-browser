<p align="center"><img src="docs/media/aria-icon.png" width="88" alt="Aria app icon"></p>

# Aria

Aria is a browser that can take on any personality. Start with a Chrome-style or Arc-style layout, then customize every part of the interface to your preference.

[Download Aria for Mac](https://github.com/ryankuah/aria-browser/releases/latest) · [Build from source](docs/development.md) · [Report an issue](https://github.com/ryankuah/aria-browser/issues)

**macOS 15 or later · Apple Silicon and Intel · SwiftUI and WebKit**

## Build your window

Open **Aria → Settings → Layout**. Choose **Layout Style…** to try the Arc or Chrome preset. Select a layer to see where it appears and drag it on the canvas — every change applies live, with **⌘Z** / **⇧⌘Z** to undo or redo.

![Expanding the notification list in Layers, selecting the permission and dialog cards, and inspecting the parts of the permission card.](docs/media/window-layout.gif)

[Watch the window layout demo as an MP4](docs/media/window-layout.mp4)

- **Give controls a home.** Dock a sidebar beside the page, float the address field over it, or place Downloads and Quick Settings in the same spot. Give each panel its own button, hover zone or shortcut so it appears when you need it. Layers start collapsed, and the eye lets you hold a panel open while you edit.
- **Design the contents.** Open a panel to arrange its controls. Lists have editable item templates and sections. Choose which parts belong in a tab, a download, a suggestion or a notification. A list can grow up from its bottom edge or down from its top edge. Select a notification item in Layers to work on that card in isolation.
- **Make room for the page.** Move and resize the WebView and the window controls. Docked panels can give their space back to the page when they close. Use **⇧** while dragging to snap. Every change applies as you make it: **⌘Z** undoes it and **⇧⌘Z** redoes it.

![Moving the Arc sidebar from the left edge to the right and docking it, adding a Home button to its toolbar, moving the notification list to the left, and snapping the WebView beside the sidebar.](docs/media/layout-editing.gif)

[Watch the layout editing demo as an MP4](docs/media/layout-editing.mp4)

## Customize what appears on websites

In the layout editor, the WebView shows an example page with a sign-in form and a video. Double-click the WebView to edit what Aria draws over pages. Select the WebView to choose whether Aria fills and saves passwords, uses passkeys, and shows the video control.

**Autofill list.** Drag it to place it against the sample field, or pick **Below field** or **Above field**. On a real page it hangs from the field being typed in. Double-click a row, such as a saved login or a generated password, to arrange its parts from the **Parts** tab.

**Video control.** Drag it anywhere on the sample video, or pick a corner. The live control keeps its distance from the nearest video corner as the player resizes. Double-click its row to add or move the speed, skip and Picture in Picture parts. **Reset to Standard Layout** puts either one back.

Saved logins and passkeys are on their own page, **browser://passwords**, where you can also import logins from CSV.

## Give each profile a different setup

| In Settings | What you can change |
| --- | --- |
| **General** | Search engine, window material and browser defaults. Open or reveal your downloads folder. |
| **Layout** | Window panels, triggers, buttons, fields, lists, row contents and placement. The WebView's settings cover password filling and saving, strong password suggestions, profile-local passkeys, and video controls. |
| **Pages** | Open built-in pages and pages supplied by your components, including history. |
| **Keybinds** | Reassign browser actions and commands provided by components. |
| **Profiles** | Keep separate layouts, components, shortcuts, browsing data, and website sessions. Copy a setup into another profile as a starting point. |

For example, a reading profile can keep tabs behind a hover zone and show Find only on **⌘F**. A work profile can have an always-visible tab bar, bookmarks, and a Downloads panel anchored at the bottom. Switch between them from the **Profiles** menu.

## Write a component

Every profile has a watched `Components/` folder. Save a JavaScript file there and its controls become available in the editor. Components can render native controls, add keyboard commands, respond to browser state, and attach scripts to matching pages.

Save this as `Components/DownloadCount.js`, then open the Downloads group in the layout editor and drag the component into a panel.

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

Declare the data a component uses, such as `uses: ["tabs", "downloads"]`. A component can also provide an internal page, a shortcut, or a site script with `pageScripts`. Password commands expose login metadata and keep secret handling inside Aria. [Typed component API](Browser/Resources/PanelDefaults/aria.d.ts) · [Bundled examples](Browser/Resources/PanelDefaults/Components)

## Browsing and credentials

- **Navigate.** Use **⌘T** for a new tab, **⌘L** to edit the address, **⌘F** to find text, and **⇧⌘T** to reopen a closed tab. Aria restores tabs and keeps bookmarks and history in the active profile. [New tab demo](docs/media/new-tab.gif) · [Find in page demo](docs/media/find-in-page.gif)
- **Download.** Follow progress, retry supported transfers, and reveal completed files in Finder. Aria leaves macOS quarantine metadata in place so downloaded apps go through the usual first-open checks.
- **Passwords.** Aria offers saved logins on the matching scheme, hostname and port. Revealing or copying a password asks macOS to verify you. Passwords and passkey private keys are encrypted in the profile database with a key held in the Mac’s Keychain.
- **Passkeys.** On a site that supports ES256, register a passkey from Aria and use Touch ID or your Mac login password when prompted. These credentials stay in that Aria profile on this Mac. An existing passkey in Apple Passwords remains available through Apple’s providers. On sites that support multiple passkeys, you can add a separate Aria passkey to the same account.

## Install or upgrade

Download the universal DMG, quit Aria if it’s running, and drag **Aria** into **Applications**. Releases are signed with Developer ID and notarized by Apple. [Latest release](https://github.com/ryankuah/aria-browser/releases/latest)

Starting with 1.6.1, choose **Aria → Check for Updates…** or **Settings → General → Software Updates** to install a new release and relaunch. You can also enable automatic update checks in Settings. If you’re using 1.6.0 or earlier, install the latest DMG once to get the updater.

**Upgrading from 1.5.4.** The default profile continues to use the existing database and WebKit data store. An older window layout is backed up as `ui-config.backup.<time>.json`, and its components as `Components.backup.<time>/`, before Aria installs the current Arc layout. Choose Chrome again or rebuild a custom arrangement in Settings. Legacy `Userscripts/` files need to be ported to a component’s `pageScripts`. Readable saved logins are copied from the Keychain into encrypted profile storage. The original Keychain entries are retained during migration.

The first profile lives in `~/Library/Application Support/com.ryankuah.browser/`. Other profiles live under `Profiles/`. Each profile keeps its window and page-overlay layout in `ui-config.json`, shortcuts in `keybinds.json`, and browsing data in `browser.sqlite`.

[Build and release guide](docs/development.md) · [Demo capture details](docs/media/SOURCES.md)
