// @ts-check
/// <reference path="../aria.d.ts" />

// A button. Each one you place has its own settings: what it shows, what clicking it
// does, and how it looks. The library lists ready-made ones, like Back or Downloads,
// under their own names.

/** What each action does, and the icon it shows when the button doesn't name one. */
const ACTIONS = {
  none: { icon: "circle" },
  back: { icon: "chevron.left", label: "Back", run: () => sdk.page.back(), enabled: (s) => s.canGoBack },
  forward: { icon: "chevron.right", label: "Forward", run: () => sdk.page.forward(), enabled: (s) => s.canGoForward },
  reload: { icon: "arrow.clockwise", label: "Reload", run: () => sdk.page.reload(), enabled: (s) => s.hasPage },
  stop: { icon: "xmark", label: "Stop", run: () => sdk.page.stop(), enabled: (s) => s.isLoading },
  home: { icon: "house", label: "Home" },
  newTab: { icon: "plus", label: "New Tab", run: () => sdk.tabs.new() },
  reopenTab: { icon: "arrow.uturn.backward", label: "Reopen Closed Tab", run: () => sdk.tabs.reopen() },
  closeTab: { icon: "xmark", label: "Close Tab", run: () => sdk.tabs.close(), enabled: (s) => s.hasPage },
  editAddress: { icon: "magnifyingglass", label: "Open Location", run: () => sdk.page.editAddress() },
  copyLink: { icon: "link", label: "Copy Link", run: () => sdk.page.copyLink(), enabled: (s) => s.hasPage },
  bookmarkTab: { icon: "bookmark", label: "Bookmark Tab", run: () => sdk.tabs.bookmark(), enabled: (s) => s.hasPage },
  muteTab: { icon: "speaker.slash", label: "Mute Tab", run: () => sdk.tabs.mute(), enabled: (s) => s.hasPage },
  zoomIn: { icon: "plus.magnifyingglass", label: "Zoom In", run: () => sdk.page.zoomIn(), enabled: (s) => s.hasPage },
  zoomOut: { icon: "minus.magnifyingglass", label: "Zoom Out", run: () => sdk.page.zoomOut(), enabled: (s) => s.hasPage },
  resetZoom: { icon: "1.magnifyingglass", label: "Actual Size", run: () => sdk.page.resetZoom(), enabled: (s) => s.hasPage },
  find: { icon: "text.magnifyingglass", label: "Find in Page", run: () => sdk.page.find() },
  findNext: { icon: "chevron.down", label: "Next Match", run: () => sdk.page.findNext(), enabled: (s) => Boolean(s.page.find.query) },
  findPrevious: { icon: "chevron.up", label: "Previous Match", run: () => sdk.page.findPrevious(), enabled: (s) => Boolean(s.page.find.query) },
  history: { icon: "clock.arrow.circlepath", label: "History", run: () => sdk.history.open() },
  downloads: { icon: "arrow.down.circle", label: "Downloads", run: () => sdk.downloads.toggle() },
  downloadsFolder: { icon: "folder", label: "Downloads Folder", run: () => sdk.downloads.openFolder() },
  revealLatestDownload: {
    icon: "magnifyingglass.circle", label: "Show Latest Download in Finder",
    enabled: (s) => s.downloads.length > 0,
  },
  settings: { icon: "gearshape", label: "Settings", run: () => sdk.settings.open() },
  profiles: { icon: "person.2", label: "Profiles", run: () => sdk.profiles.open() },
  customize: { icon: "rectangle.3.group", label: "Customize Layout", run: () => sdk.window.customize() },
  makeDefaultBrowser: {
    icon: "star", label: "Make Aria Your Default Browser", run: () => sdk.settings.makeDefaultBrowser(),
    enabled: (s) => !s.settings.isDefaultBrowser,
  },
  console: { icon: "terminal", label: "Console", run: () => sdk.console.toggle() },
  camera: {
    icon: "video", label: "Camera", run: () => sdk.page.togglePermission("camera"),
    enabled: (s) => s.page.canSetPermissions, active: (s) => s.page.camera,
  },
  microphone: {
    icon: "mic", label: "Microphone", run: () => sdk.page.togglePermission("microphone"),
    enabled: (s) => s.page.canSetPermissions, active: (s) => s.page.microphone,
  },
  open: { icon: "rectangle.on.rectangle", label: "Open" },
  toggle: { icon: "rectangle.on.rectangle", label: "Open or Close" },
  close: { icon: "xmark", label: "Close" },
  navigate: { icon: "arrow.forward", label: "Go" },
  openTab: { icon: "plus.square", label: "Open in New Tab" },
};

/** @typedef {keyof typeof ACTIONS} ActionName */

const securityColor = { secure: "green", local: "blue", insecure: "orange", certificateError: "orange", none: "secondary" };

/** What clicking does. @param {Record<string, JSONValue>} props @param {BrowserState} state @returns {Action | undefined} */
const actionFor = (props, state) => {
  const name = /** @type {ActionName} */ (String(props.action));
  const target = String(props.target ?? "").trim();
  switch (name) {
    case "none": return undefined;
    case "home": {
      const address = target || "https://www.google.com";
      return state.hasPage ? sdk.page.navigate(address) : sdk.tabs.open(address);
    }
    case "revealLatestDownload":
      return state.downloads[0] ? sdk.downloads.reveal(state.downloads[0].id) : undefined;
    case "open": return target ? sdk.components.open(target) : undefined;
    case "toggle": return target ? sdk.components.toggle(target) : undefined;
    case "close": return sdk.components.close(target || undefined);
    case "navigate": return target ? sdk.page.navigate(target) : undefined;
    case "openTab": return target ? sdk.tabs.open(target) : undefined;
    default: {
      const entry = ACTIONS[name];
      return entry && "run" in entry ? entry.run() : undefined;
    }
  }
};

export default defineComponent({
  name: "Button",
  group: "Generic",
  icon: "button.horizontal",
  summary: "A button. Choose what it shows, what clicking it does, and how it looks.",
  instanced: true,
  uses: ["page", "downloads", "settings"],
  width: 28,
  height: 28,
  props: {
    content: prop.choice(["icon", "label", "icon and label", "address", "download count"], "icon", { label: "Shows" }),
    icon: prop.text("", { label: "Icon (SF Symbol; empty uses the action’s)" }),
    label: prop.text("", { label: "Label (empty uses the action’s)" }),
    action: prop.choice(/** @type {ActionName[]} */ (Object.keys(ACTIONS)), "none", { label: "Clicking it" }),
    target: prop.text("", { label: "Address, or component or panel name, for actions that need one" }),
    style: prop.choice(["plain", "pill", "address", "menu"], "plain", { label: "Style" }),
    size: prop.number(12, { min: 8, max: 24, step: 1, label: "Icon size" }),
  },
  presets: [
    { title: "Back", icon: "chevron.left", group: "Navigation", props: { action: "back" } },
    { title: "Forward", icon: "chevron.right", group: "Navigation", props: { action: "forward" } },
    { title: "Reload", icon: "arrow.clockwise", group: "Navigation", props: { action: "reload" } },
    { title: "Home", icon: "house", group: "Navigation", props: { action: "home", size: 13 } },
    { title: "Address button", icon: "magnifyingglass", group: "Navigation", width: 216, height: 34,
      summary: "Shows the page’s address. Clicking it opens the address field’s panel, like ⌘L.",
      props: { content: "address", action: "editAddress", style: "address" } },
    { title: "Copy link", icon: "link", group: "Navigation", props: { action: "copyLink" } },
    { title: "New tab", icon: "plus", group: "Tabs", props: { action: "newTab" } },
    { title: "Reopen closed tab", icon: "arrow.uturn.backward", group: "Tabs", props: { action: "reopenTab" } },
    { title: "Bookmark tab", icon: "bookmark", group: "Bookmarks", props: { action: "bookmarkTab" } },
    { title: "Zoom in", icon: "plus.magnifyingglass", group: "Find & zoom", props: { action: "zoomIn" } },
    { title: "Zoom out", icon: "minus.magnifyingglass", group: "Find & zoom", props: { action: "zoomOut" } },
    { title: "Actual size", icon: "1.magnifyingglass", group: "Find & zoom", props: { action: "resetZoom" } },
    { title: "Next match", icon: "chevron.down", group: "Find & zoom", props: { action: "findNext", size: 11 } },
    { title: "Previous match", icon: "chevron.up", group: "Find & zoom", props: { action: "findPrevious", size: 11 } },
    { title: "Downloads", icon: "arrow.down.circle", group: "Downloads",
      summary: "Opens the panel holding the downloads list, with a count of active downloads.",
      props: { content: "download count", action: "downloads" } },
    { title: "Downloads folder", icon: "folder", group: "Downloads", props: { action: "downloadsFolder", size: 11 } },
    { title: "Latest download", icon: "magnifyingglass.circle", group: "Downloads",
      summary: "Show the latest download in Finder.",
      props: { action: "revealLatestDownload", size: 11 } },
    { title: "History", icon: "clock.arrow.circlepath", group: "History", props: { action: "history" } },
    { title: "Settings", icon: "gearshape", group: "Settings", props: { action: "settings" } },
    { title: "Profiles", icon: "person.2", group: "Settings", props: { action: "profiles" } },
    { title: "Customize layout", icon: "rectangle.3.group", group: "Settings", props: { action: "customize" } },
    { title: "Make default browser", icon: "star", group: "Settings", width: 240, height: 28,
      props: { content: "icon and label", action: "makeDefaultBrowser", style: "pill" } },
    { title: "Camera", icon: "video", group: "Settings", width: 120, height: 28,
      props: { content: "icon and label", action: "camera", style: "pill" } },
    { title: "Microphone", icon: "mic", group: "Settings", width: 120, height: 28,
      props: { content: "icon and label", action: "microphone", style: "pill" } },
    { title: "Console", icon: "terminal", group: "Window", props: { action: "console" } },
    { title: "Close panel", icon: "xmark", group: "Generic", props: { action: "close", size: 11 } },
    { title: "Menu item", icon: "list.bullet", group: "Generic", width: 240, height: 28,
      summary: "A full-width row for a menu in a panel. Pick its action.",
      props: { content: "icon and label", style: "menu" } },
  ],
  render: (props, state) => {
    const name = /** @type {ActionName} */ (String(props.action));
    /** @type {{ icon: string; label?: string; run?: () => ActionValue; enabled?: (s: BrowserState) => boolean; active?: (s: BrowserState) => boolean }} */
    const entry = ACTIONS[name] ?? ACTIONS.none;
    const action = actionFor(props, state);
    const enabled = action != null && (!entry.enabled || entry.enabled(state));
    const active = entry.active ? entry.active(state) : false;
    let iconName = String(props.icon || "") || entry.icon;
    if (name === "reload" && state.isLoading && !props.icon) iconName = "xmark";
    const label = String(props.label || "") || (entry.label ?? "");
    const content = String(props.content);
    const size = Number(props.size ?? 12);
    const help = label || undefined;

    if (props.style === "address" || content === "address") {
      const address = state.url.replace(/^https?:\/\//, "").replace(/\/$/, "");
      const warn = state.page.security === "insecure" || state.page.security === "certificateError";
      return row([
        warn ? icon(state.page.securityIcon, { size: 12, color: securityColor[state.page.security], help: state.page.securityLabel }) : null,
        text(address || "Search or enter website", {
          size: 13, lineLimit: 1, truncate: "middle", grow: true, color: address ? "primary" : "secondary",
        }),
      ], {
        spacing: 8, padding: [12, 8], grow: true, cornerRadius: 8,
        background: "primary/0.06", border: "secondary/0.22", hoverBackground: "primary/0.09",
        help: state.url || "Search or enter website", action,
      });
    }

    const showsIcon = content !== "label";
    const showsLabel = content === "label" || content === "icon and label";
    const badge = content === "download count" ? state.activeDownloadCount : undefined;

    if (props.style === "menu") {
      return row([
        showsIcon ? icon(iconName, { size, color: enabled ? "secondary" : "tertiary", width: 18 }) : null,
        text(label, { size: 12, color: enabled ? "primary" : "secondary", grow: true, lineLimit: 1 }),
      ], {
        spacing: 8, padding: [8, 6], grow: true, cornerRadius: 6,
        hoverBackground: enabled ? "primary/0.08" : undefined, opacity: enabled ? 1 : 0.45,
        action: enabled ? action : undefined,
      });
    }

    return button({
      icon: showsIcon ? iconName : undefined,
      label: showsLabel ? label : undefined,
      size,
      help,
      badge,
      active,
      action,
      enabled,
      grow: props.style === "pill",
      background: props.style === "pill" ? (active ? "accent/0.28" : "primary/0.06") : undefined,
      cornerRadius: props.style === "pill" ? 6 : undefined,
    });
  },
});
