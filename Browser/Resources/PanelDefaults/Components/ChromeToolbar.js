// @ts-check
/// <reference path="../aria.d.ts" />

// Chrome-style navigation toolbar with Back/Forward/Reload, rounded capsule
// address bar (Site Info popover, zoom badge, bookmark star), pinned script
// actions, Extensions popover, Downloads popover, and the 3-dot Chrome menu.
// Double-click in Customize Layout to rearrange parts.

const securityColor = {
  secure: "green",
  local: "blue",
  insecure: "orange",
  certificateError: "orange",
  none: "secondary",
};

/** @param {string} label @param {boolean} selected @param {Action} action */
const segment = (label, selected, action) =>
  button({
    label,
    active: selected,
    action,
    grow: true,
    background: selected ? "accent/0.28" : "primary/0.06",
    cornerRadius: 6,
  });

/** @param {string} iconName @param {string} label @param {Action} action @param {string=} shortcutHint @param {boolean=} enabled */
const menuRow = (iconName, label, action, shortcutHint, enabled = true) =>
  row([
    icon(iconName, { size: 12, color: enabled ? "secondary" : "tertiary", width: 18 }),
    text(label, { size: 12, color: enabled ? "primary" : "secondary", grow: true }),
    shortcutHint ? text(shortcutHint, { size: 11, color: "secondary" }) : null,
  ], {
    spacing: 8,
    padding: [8, 6],
    cornerRadius: 6,
    hoverBackground: enabled ? "primary/0.08" : undefined,
    opacity: enabled ? 1 : 0.45,
    action: enabled ? action : undefined,
  });

/** @param {BrowserState} state */
const siteInfoPopover = (state) =>
  column([
    row([
      icon(state.page.securityIcon, { size: 14, color: securityColor[state.page.security] }),
      column([
        text(state.page.securityLabel || "Page Info", { size: 12, weight: "semibold", lineLimit: 1 }),
        state.host ? text(state.host, { size: 11, color: "secondary", lineLimit: 1, truncate: "middle" }) : null,
      ], { spacing: 1, grow: true }),
    ], { spacing: 8, padding: [6, 4] }),
    state.page.canSetPermissions ? divider() : null,
    state.page.canSetPermissions
      ? column([
          text("Site Permissions", { size: 11, weight: "medium", color: "secondary", padding: [6, 0] }),
          row([
            icon("video", { size: 12, color: "secondary", width: 18 }),
            text("Camera", { size: 12, grow: true }),
            switchControl({ on: state.page.camera, action: sdk.page.togglePermission("camera") }),
          ], { spacing: 8, padding: [6, 3] }),
          row([
            icon("mic", { size: 12, color: "secondary", width: 18 }),
            text("Microphone", { size: 12, grow: true }),
            switchControl({ on: state.page.microphone, action: sdk.page.togglePermission("microphone") }),
          ], { spacing: 8, padding: [6, 3] }),
        ], { spacing: 4 })
      : null,
    divider(),
    menuRow("link", "Copy Page URL", sdk.page.copyLink(), undefined, Boolean(state.url)),
    menuRow("magnifyingglass", "Find in Page…", sdk.page.find(), "⌘F", state.hasPage),
    menuRow("terminal", "Developer Console", sdk.console.toggle()),
  ], { spacing: 4, width: 256 });

/** @param {BrowserState} state */
const zoomPopover = (state) =>
  column([
    row([
      text("Page Zoom", { size: 12, weight: "semibold", grow: true }),
      text(state.page.zoomText, { size: 12, weight: "semibold", monospaced: true, color: "secondary" }),
    ], { padding: [4, 2] }),
    row([
      button({ icon: "minus", help: "Zoom Out", action: sdk.page.zoomOut(), enabled: state.hasPage, background: "primary/0.07", grow: true }),
      button({ label: "Reset", help: "Actual Size", action: sdk.page.resetZoom(), enabled: state.hasPage, background: "primary/0.07", grow: true }),
      button({ icon: "plus", help: "Zoom In", action: sdk.page.zoomIn(), enabled: state.hasPage, background: "primary/0.07", grow: true }),
    ], { spacing: 6 }),
  ], { spacing: 8, width: 200 });

/** @param {BrowserState} state */
const extensionsPopover = (state) =>
  column([
    row([
      text("Extensions & Scripts", { size: 12, weight: "semibold", grow: true }),
      button({ icon: "arrow.clockwise", size: 11, help: "Reload Scripts", action: sdk.scripts.reload() }),
      button({ icon: "folder", size: 11, help: "Open Scripts Folder", action: sdk.scripts.openFolder() }),
    ], { padding: [6, 2] }),
    divider(),
    state.scripts.length === 0
      ? column([
          text("No user scripts installed.", { size: 12, color: "secondary" }),
          button({
            label: "Open Scripts Folder",
            icon: "folder",
            action: sdk.scripts.openFolder(),
            background: "primary/0.07",
            cornerRadius: 6,
          }),
        ], { spacing: 8, padding: [6, 8] })
      : scroll(
          state.scripts.map((script) =>
            row([
              icon(script.button?.icon || "curlybraces", { size: 13, color: script.enabled ? "accent" : "secondary", width: 18 }),
              text(script.name, { size: 12, lineLimit: 1, grow: true }),
              script.button
                ? button({ icon: "play.fill", size: 10, help: script.button.label || "Run Script", action: sdk.scripts.run(script.id) })
                : null,
              switchControl({
                on: script.enabled,
                action: (aria, s, l, on) => aria.scripts.setEnabled(script.id, Boolean(on)),
              }),
            ], { spacing: 8, padding: [6, 5], cornerRadius: 6, hoverBackground: "primary/0.06" })
          ),
          { spacing: 2, maxHeight: 240 }
        ),
  ], { spacing: 4, width: 270 });

/** @param {Download} download */
const downloadStatusIcon = (download) =>
  download.status === "failed"
    ? icon("exclamationmark.circle.fill", { color: "red" })
    : download.status === "finished"
      ? icon("doc.fill", { color: "secondary" })
      : icon("arrow.down.circle", { color: "accent" });

/** @param {Download} download */
const downloadItemRow = (download) =>
  row([
    downloadStatusIcon(download),
    column([
      text(download.name, { size: 12, weight: "medium", lineLimit: 1, truncate: "middle" }),
      download.status === "downloading" ? progress(download.progress) : null,
      text(download.detail, { size: 10, color: "secondary", lineLimit: 1, truncate: "middle" }),
    ], { spacing: 3, grow: true }),
    download.canCancel
      ? button({ icon: "xmark.circle.fill", size: 12, help: "Cancel", action: sdk.downloads.cancel(download.id) })
      : download.canRetry
        ? button({ icon: "arrow.clockwise", size: 12, help: "Retry", action: sdk.downloads.retry(download.id) })
        : button({ icon: "folder", size: 11, help: "Show in Finder", action: sdk.downloads.reveal(download.id) }),
  ], {
    spacing: 8,
    padding: [8, 6],
    cornerRadius: 6,
    hoverBackground: "primary/0.07",
    action: download.status === "finished" ? sdk.downloads.open(download.id) : undefined,
    help: download.status === "finished" ? "Open File" : undefined,
    menu: [
      download.canCancel ? { label: "Cancel", action: sdk.downloads.cancel(download.id) } : null,
      download.canRetry ? { label: "Retry", action: sdk.downloads.retry(download.id) } : null,
      { label: "Open", enabled: download.status === "finished", action: sdk.downloads.open(download.id) },
      { label: "Show in Finder", icon: "folder", action: sdk.downloads.reveal(download.id) },
      "divider",
      { label: "Copy File Path", action: sdk.downloads.copyPath(download.id) },
      { label: "Copy Source URL", enabled: download.source != null, action: sdk.downloads.copySource(download.id) },
    ],
  });

/** @param {BrowserState} state */
const downloadsPopover = (state) =>
  column([
    row([
      text("Recent Downloads", { size: 12, weight: "semibold", grow: true }),
      button({ icon: "folder", size: 11, help: "Open Downloads Folder", action: sdk.downloads.openFolder() }),
    ], { padding: [6, 2] }),
    divider(),
    state.downloads.length === 0
      ? text("No recent downloads", { size: 12, color: "secondary", padding: [6, 12] })
      : scroll(state.downloads.slice(0, 20).map(downloadItemRow), { spacing: 2, maxHeight: 280 }),
  ], { spacing: 4, width: 300 });

/** @param {BrowserState} state */
const chromeMenuPopover = (state) =>
  column([
    menuRow("plus.square", "New Tab", sdk.tabs.new(), "⌘T"),
    menuRow("arrow.uturn.backward", "Reopen Closed Tab", sdk.tabs.reopen(), "⇧⌘T"),
    divider(),
    row([
      icon("magnifyingglass", { size: 12, color: "secondary", width: 18 }),
      text("Zoom", { size: 12, grow: true }),
      button({ icon: "minus", size: 10, help: "Zoom Out", action: sdk.page.zoomOut(), enabled: state.hasPage }),
      text(state.page.zoomText, { size: 11, weight: "semibold", monospaced: true, width: 40 }),
      button({ icon: "plus", size: 10, help: "Zoom In", action: sdk.page.zoomIn(), enabled: state.hasPage }),
      button({ icon: "arrow.counterclockwise", size: 10, help: "Actual Size", action: sdk.page.resetZoom(), enabled: state.hasPage }),
    ], { spacing: 4, padding: [8, 2] }),
    divider(),
    menuRow("clock.arrow.circlepath", "History", sdk.history.open(), "⌘Y"),
    menuRow("arrow.down.circle", "Downloads Folder", sdk.downloads.openFolder()),
    menuRow("text.magnifyingglass", "Find in Page…", sdk.page.find(), "⌘F", state.hasPage),
    menuRow("terminal", "Developer Console", sdk.console.toggle()),
    divider(),
    column([
      text("Bezel Style", { size: 11, weight: "medium", color: "secondary" }),
      row(
        state.settings.bezelStyles.map((style) =>
          segment(style.label, style.id === state.settings.bezelStyle, sdk.settings.setBezelStyle(style.id))
        ),
        { spacing: 6 }
      ),
    ], { spacing: 6, padding: [8, 4] }),
    state.settings.isDefaultBrowser
      ? null
      : menuRow("star", "Make Aria Default Browser", sdk.settings.makeDefaultBrowser()),
    divider(),
    menuRow("rectangle.3.group", "Customize Layout…", sdk.window.customize()),
    menuRow("gearshape", "Settings", sdk.settings.open(), "⌘,"),
  ], { spacing: 2, width: 264 });

export default defineComponent({
  name: "ChromeToolbar",
  title: "Chrome toolbar",
  icon: "menubar.rectangle",
  summary: "Chrome-style navigation controls, capsule omnibox with Site Info and bookmark star, Extensions, Downloads, and overflow menu.",
  uses: ["tabs", "bookmarks", "page", "downloads", "scripts", "settings"],
  height: 44,
  background: "glass",
  cornerRadius: 0,
  border: "bottom",
  paddingY: 6,
  props: {
    showHomeButton: prop.toggle(false, { label: "Show home button" }),
    homeUrl: prop.text("https://www.google.com", { label: "Home URL" }),
    showExtensionsButton: prop.toggle(true, { label: "Show extensions button" }),
  },
  parts: {
    back: {
      title: "Back",
      icon: "arrow.left",
      render: (props, state) =>
        button({ icon: "arrow.left", size: 13, help: "Back", action: sdk.page.back(), enabled: state.canGoBack }),
    },
    forward: {
      title: "Forward",
      icon: "arrow.right",
      render: (props, state) =>
        button({ icon: "arrow.right", size: 13, help: "Forward", action: sdk.page.forward(), enabled: state.canGoForward }),
    },
    reload: {
      title: "Reload",
      icon: "arrow.clockwise",
      render: (props, state) =>
        button({
          icon: state.isLoading ? "xmark" : "arrow.clockwise",
          size: 13,
          help: state.isLoading ? "Stop Loading" : "Reload This Page",
          action: sdk.page.reload(),
          enabled: state.hasPage,
        }),
    },
    home: {
      title: "Home",
      icon: "house",
      render: (props, state) => {
        if (!props.showHomeButton) return null;
        const target = String(props.homeUrl || "https://www.google.com");
        return button({
          icon: "house",
          size: 13,
          help: "Home",
          action: state.hasPage ? sdk.page.navigate(target) : sdk.tabs.open(target),
        });
      },
    },
    address: {
      title: "Omnibox",
      icon: "magnifyingglass",
      render: (props, state) => {
        const displayAddress = state.url.replace(/^https?:\/\//, "").replace(/\/$/, "");
        const activeBookmark = state.bookmarks.find((bookmark) => bookmark.isActive) ?? null;
        const activeTab = state.tabs.find((tab) => tab.isActive) ?? null;
        const isBookmarked = Boolean(activeBookmark || activeTab?.isBookmarked);
        const canBookmark = Boolean(
          activeBookmark || (activeTab && state.url && !state.url.startsWith("browser://"))
        );
        const toggleBookmarkAction = activeBookmark
          ? (activeBookmark.tabId ? sdk.tabs.unpin(activeBookmark.tabId) : sdk.bookmarks.remove(activeBookmark.id))
          : activeTab?.isBookmarked
            ? sdk.tabs.unpin(activeTab.id)
            : activeTab
              ? sdk.tabs.bookmark(activeTab.id)
              : undefined;
        const showZoom = state.hasPage && Math.abs(state.page.zoom - 1) > 0.001;
        const warn = state.page.security === "insecure" || state.page.security === "certificateError";

        return row([
          button({
            icon: state.page.securityIcon || "globe",
            size: 12,
            color: securityColor[state.page.security] || "secondary",
            cornerRadius: 12,
            help: state.page.securityLabel || "View site information",
            popover: siteInfoPopover(state),
          }),
          row([
            text(displayAddress || "Search or type a URL", {
              size: 13,
              lineLimit: 1,
              truncate: "middle",
              grow: true,
              color: warn ? "orange" : displayAddress ? "primary" : "secondary",
            }),
          ], {
            grow: true,
            height: 30,
            padding: [4, 0],
            help: state.url || "Search or type a URL (⌘L)",
            action: sdk.page.editAddress(),
            menu: [
              { label: "Edit Address…", icon: "pencil", action: sdk.page.editAddress() },
              { label: "Copy URL", icon: "link", action: sdk.page.copyLink(), enabled: Boolean(state.url) },
              "divider",
              { label: state.isLoading ? "Stop" : "Reload", icon: "arrow.clockwise", action: sdk.page.reload(), enabled: state.hasPage },
              toggleBookmarkAction
                ? { label: isBookmarked ? "Remove Bookmark" : "Bookmark This Page", icon: isBookmarked ? "star.slash" : "star", action: toggleBookmarkAction }
                : null,
            ],
          }),
          showZoom
            ? button({
                label: state.page.zoomText,
                size: 11,
                cornerRadius: 10,
                background: "primary/0.09",
                help: "Page Zoom",
                popover: zoomPopover(state),
              })
            : null,
          canBookmark && toggleBookmarkAction
            ? button({
                icon: isBookmarked ? "star.fill" : "star",
                size: 12,
                color: isBookmarked ? "accent" : "secondary",
                cornerRadius: 12,
                help: isBookmarked ? "Remove Bookmark" : "Bookmark This Tab",
                action: toggleBookmarkAction,
              })
            : null,
        ], {
          spacing: 2,
          padding: [4, 0],
          height: 32,
          grow: true,
          cornerRadius: 16,
          background: "primary/0.07",
          hoverBackground: "primary/0.1",
          border: warn ? "orange/0.45" : "primary/0.12",
        });
      },
    },
    extensions: {
      title: "Extensions",
      icon: "puzzlepiece.extension",
      render: (props, state) => {
        if (!props.showExtensionsButton) return null;
        const pinnedScripts = state.scripts.filter((script) => script.enabled && script.button);
        return row([
          ...pinnedScripts.map((script) =>
            button({
              icon: script.button?.icon,
              size: 13,
              help: script.button?.label || script.name,
              action: sdk.scripts.run(script.id),
            })
          ),
          button({
            icon: "puzzlepiece.extension",
            size: 13,
            help: "Extensions & User Scripts",
            popover: extensionsPopover(state),
          }),
        ], { spacing: 2 });
      },
    },
    downloads: {
      title: "Downloads",
      icon: "arrow.down.circle",
      render: (props, state) =>
        button({
          icon: "arrow.down.circle",
          size: 13,
          badge: state.activeDownloadCount,
          help: "Downloads",
          popover: downloadsPopover(state),
        }),
    },
    menu: {
      title: "Chrome menu",
      icon: "ellipsis",
      render: (props, state) =>
        button({
          icon: "ellipsis",
          size: 13,
          help: "Customize and control Aria",
          popover: chromeMenuPopover(state),
        }),
    },
  },
  // <aria:layout> Customize Layout rewrites the lines up to the closing marker.
  layout: row([
    part("back"),
    part("forward"),
    part("reload"),
    part("home"),
    part("address", { grow: true }),
    slot("actions", { spacing: 4 }),
    part("extensions"),
    part("downloads"),
    part("menu"),
  ], { spacing: 6, padding: [10, 0] }),
  // </aria:layout>
});
