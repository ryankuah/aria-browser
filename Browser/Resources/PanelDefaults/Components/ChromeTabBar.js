// @ts-check
/// <reference path="../aria.d.ts" />

// Chrome-style top tab strip with integrated macOS window controls, pinned
// bookmark tabs, horizontal scrollable tabs, drag-to-reorder, and Tab Search.
// Double-click in Customize Layout to rearrange parts.

/** @param {Bookmark} bookmark */
const pinnedTab = (bookmark) =>
  layers([favicon(bookmark.favicon, { size: 15 })], {
    align: "center",
    width: 34,
    height: 30,
    cornerRadius: 8,
    background: bookmark.isActive ? "primary/0.16" : "primary/0.05",
    hoverBackground: bookmark.isActive ? "primary/0.2" : "primary/0.1",
    border: bookmark.isActive ? "accent/0.55" : "primary/0.08",
    help: bookmark.title || bookmark.host || bookmark.url,
    action: sdk.bookmarks.open(bookmark.id),
    menu: [
      { label: "Open Bookmark", action: sdk.bookmarks.open(bookmark.id) },
      "divider",
      { label: "Edit URL…", icon: "pencil", action: sdk.bookmarks.edit(bookmark.id) },
      { label: "Copy URL", icon: "link", action: sdk.bookmarks.copy(bookmark.id) },
      "divider",
      bookmark.tabId ? { label: "Close Tab", icon: "xmark", action: sdk.tabs.close(bookmark.tabId) } : null,
      { label: "Remove Bookmark", icon: "trash", destructive: true, action: sdk.bookmarks.remove(bookmark.id) },
    ],
  });

/** @param {Tab} tab @param {number} width */
const chromeTab = (tab, width) =>
  row([
    favicon(tab.favicon, { size: 14, color: tab.isLoading ? "accent" : undefined }),
    text(tab.title || "New Tab", {
      size: 12,
      weight: tab.isActive ? "medium" : "regular",
      color: tab.isActive ? "primary" : "secondary",
      lineLimit: 1,
      grow: true,
    }),
    tab.isAudible || tab.isMuted
      ? button({
          icon: tab.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill",
          size: 10,
          help: tab.isMuted ? "Unmute Tab" : "Mute Tab",
          action: sdk.tabs.mute(tab.id),
        })
      : null,
    button({
      icon: "xmark",
      size: 9,
      help: "Close Tab",
      action: sdk.tabs.close(tab.id),
      showOnHover: !tab.isActive,
    }),
  ], {
    spacing: 6,
    padding: [8, 0],
    width,
    height: 30,
    cornerRadius: 8,
    background: tab.isActive ? "primary/0.15" : "primary/0.04",
    hoverBackground: tab.isActive ? "primary/0.17" : "primary/0.09",
    border: tab.isActive ? "primary/0.16" : undefined,
    hoverGroup: true,
    help: tab.url ? `${tab.title}\n${tab.url}` : tab.title,
    action: sdk.tabs.select(tab.id),
    drag: "tab:" + tab.id,
    onDrop: (aria, state, local, dropped) => {
      if (typeof dropped === "string" && dropped.startsWith("tab:")) {
        aria.tabs.move(dropped.slice(4), tab.id);
      }
    },
    menu: [
      { label: "New Tab", icon: "plus", action: sdk.tabs.new() },
      "divider",
      tab.isBookmarked
        ? { label: "Unpin Tab", icon: "pin.slash", action: sdk.tabs.unpin(tab.id) }
        : { label: "Pin / Bookmark Tab", icon: "bookmark", action: sdk.tabs.bookmark(tab.id) },
      tab.isAudible || tab.isMuted
        ? { label: tab.isMuted ? "Unmute Tab" : "Mute Tab", action: sdk.tabs.mute(tab.id) }
        : null,
      { label: "Copy Link", icon: "link", action: sdk.clipboard.copy(tab.url), enabled: Boolean(tab.url) },
      "divider",
      { label: "Reopen Closed Tab", icon: "arrow.uturn.backward", action: sdk.tabs.reopen() },
      { label: "Close Tab", icon: "xmark", action: sdk.tabs.close(tab.id) },
    ],
  });

/**
 * @typedef {{ id: string; title: string; subtitle: string; favicon: FaviconToken; isActive: boolean; tabId: string | null; openAction: ActionValue }} OpenTabItem
 */

/** @param {BrowserState} state @param {Local} local */
const tabSearchPopover = (state, local) => {
  const query = String(local.tabSearch ?? "").trim().toLowerCase();
  /** @type {OpenTabItem[]} */
  const pinned = state.bookmarks
    .filter((bookmark) => bookmark.isOpen)
    .map((bookmark) => ({
      id: "bookmark:" + bookmark.id,
      title: bookmark.title || bookmark.host || bookmark.url,
      subtitle: bookmark.host || bookmark.url,
      favicon: bookmark.favicon,
      isActive: bookmark.isActive,
      tabId: bookmark.tabId,
      openAction: sdk.bookmarks.open(bookmark.id),
    }));
  /** @type {OpenTabItem[]} */
  const regular = state.tabs.map((tab) => ({
    id: "tab:" + tab.id,
    title: tab.title || "New Tab",
    subtitle: tab.host || tab.url,
    favicon: tab.favicon,
    isActive: tab.isActive,
    tabId: tab.id,
    openAction: sdk.tabs.select(tab.id),
  }));
  const all = [...pinned, ...regular];
  const filtered = query
    ? all.filter((item) => item.title.toLowerCase().includes(query) || item.subtitle.toLowerCase().includes(query))
    : all;

  return column([
    row([
      icon("magnifyingglass", { size: 12, color: "secondary" }),
      textField({
        bind: "tabSearch",
        placeholder: "Search open tabs…",
        size: 12,
        autofocus: true,
        grow: true,
        onKey: { escape: set("tabSearch", "") },
      }),
      query ? button({ icon: "xmark.circle.fill", size: 11, help: "Clear Search", action: set("tabSearch", "") }) : null,
    ], {
      spacing: 6,
      padding: [8, 4],
      cornerRadius: 8,
      background: "primary/0.06",
      border: "primary/0.1",
    }),
    row([
      text(`Open Tabs (${filtered.length})`, { size: 11, weight: "semibold", color: "secondary", grow: true }),
      button({ icon: "plus", size: 11, help: "New Tab", action: sdk.tabs.new() }),
    ], { padding: [4, 2] }),
    filtered.length === 0
      ? text(query ? "No matching tabs" : "No open tabs", { size: 12, color: "secondary", padding: [6, 10] })
      : scroll(
          filtered.map((item) =>
            row([
              favicon(item.favicon, { size: 15 }),
              column([
                text(item.title, { size: 12, weight: item.isActive ? "semibold" : "regular", lineLimit: 1 }),
                item.subtitle ? text(item.subtitle, { size: 10, color: "secondary", lineLimit: 1, truncate: "middle" }) : null,
              ], { spacing: 1, grow: true }),
              item.isActive ? icon("checkmark", { size: 10, color: "accent" }) : null,
              item.tabId
                ? button({ icon: "xmark", size: 10, help: "Close Tab", action: sdk.tabs.close(item.tabId), showOnHover: !item.isActive })
                : null,
            ], {
              spacing: 8,
              padding: [8, 6],
              cornerRadius: 6,
              background: item.isActive ? "primary/0.1" : undefined,
              hoverBackground: "primary/0.07",
              hoverGroup: true,
              action: item.openAction,
            })
          ),
          { spacing: 2, maxHeight: 280 }
        ),
    divider(),
    row([
      icon("arrow.uturn.backward", { size: 12, color: "secondary" }),
      text("Reopen Closed Tab", { size: 12, grow: true }),
    ], {
      spacing: 8,
      padding: [8, 6],
      cornerRadius: 6,
      hoverBackground: "primary/0.07",
      action: sdk.tabs.reopen(),
    }),
  ], { spacing: 6, width: 290 });
};

export default defineComponent({
  name: "ChromeTabBar",
  title: "Chrome tab bar",
  icon: "macwindow",
  summary: "Chrome-style top tab strip with traffic lights, pinned tabs, drag-to-reorder and Tab Search.",
  uses: ["tabs", "bookmarks"],
  height: 40,
  background: "glass",
  cornerRadius: 14,
  corners: "top",
  border: "bottom",
  paddingY: 5,
  local: { tabSearch: "" },
  props: {
    tabWidth: prop.number(190, { min: 110, max: 280, step: 10, label: "Tab width" }),
    showTabSearch: prop.toggle(true, { label: "Show tab search" }),
  },
  parts: {
    trafficLights: {
      title: "Traffic lights",
      icon: "ellipsis",
      render: () => windowControls(),
    },
    tabs: {
      title: "Tab strip",
      icon: "square.stack",
      render: (props, state) => {
        const openBookmarks = state.bookmarks.filter((bookmark) => bookmark.isOpen);
        const tabWidth = Number(props.tabWidth ?? 190);
        return scroll([
          ...openBookmarks.map(pinnedTab),
          openBookmarks.length > 0 && state.tabs.length > 0
            ? row([], { width: 1, height: 16, background: "primary/0.16" })
            : null,
          ...state.tabs.map((tab) => chromeTab(tab, tabWidth)),
          state.tabs.length === 0 && openBookmarks.length === 0
            ? text("No open tabs", { size: 12, color: "secondary", padding: [8, 0] })
            : null,
          row([spacer()], {
            width: 14,
            height: 30,
            onDrop: (aria, s, l, dropped) => {
              if (typeof dropped === "string" && dropped.startsWith("tab:")) {
                aria.tabs.move(dropped.slice(4));
              }
            },
          }),
        ], { direction: "row", spacing: 4, indicators: false, grow: true, height: 30 });
      },
    },
    newTab: {
      title: "New tab button",
      icon: "plus",
      render: () => button({ icon: "plus", size: 12, help: "New Tab (⌘T)", action: sdk.tabs.new() }),
    },
    dragSpace: {
      title: "Window drag area",
      icon: "hand.draw",
      render: () => dragRegion({ width: 64, height: 30 }),
    },
    tabSearch: {
      title: "Tab search",
      icon: "chevron.down",
      render: (props, state, local) =>
        props.showTabSearch
          ? button({
              icon: "chevron.down",
              size: 11,
              help: "Search Tabs",
              popover: tabSearchPopover(state, local),
            })
          : null,
    },
  },
  // <aria:layout> Customize Layout rewrites the lines up to the closing marker.
  layout: row([
    part("trafficLights"),
    part("tabs", { grow: true }),
    part("newTab"),
    part("dragSpace"),
    slot("trailing", { spacing: 4 }),
    part("tabSearch"),
  ], { spacing: 6, padding: [10, 0] }),
  // </aria:layout>
});
