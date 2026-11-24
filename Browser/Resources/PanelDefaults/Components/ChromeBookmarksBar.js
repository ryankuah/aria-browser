// @ts-check
/// <reference path="../aria.d.ts" />

// Chrome-style horizontal bookmarks bar. Drag a tab from ChromeTabBar onto
// this bar to bookmark it, or click the star in ChromeToolbar.
// Double-click in Customize Layout to rearrange parts.

/** @type {ActionFunction} */
const bookmarkDropped = (aria, state, local, dropped) => {
  if (typeof dropped === "string" && dropped.startsWith("tab:")) {
    aria.tabs.bookmark(dropped.slice(4));
  }
};

/** @param {Bookmark} bookmark */
const bookmarkChip = (bookmark) =>
  row([
    favicon(bookmark.favicon, { size: 13 }),
    text(bookmark.title || bookmark.host || bookmark.url, {
      size: 12,
      weight: bookmark.isActive ? "medium" : "regular",
      lineLimit: 1,
      maxWidth: 160,
    }),
  ], {
    spacing: 6,
    padding: [8, 0],
    height: 24,
    cornerRadius: 6,
    background: bookmark.isActive ? "primary/0.14" : undefined,
    hoverBackground: bookmark.isActive ? "primary/0.18" : "primary/0.08",
    border: bookmark.isActive ? "accent/0.45" : undefined,
    opacity: bookmark.isOpen ? 1 : 0.86,
    help: `${bookmark.title}\n${bookmark.url}`,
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

export default defineComponent({
  name: "ChromeBookmarksBar",
  title: "Chrome bookmarks bar",
  icon: "bookmark",
  summary: "Chrome-style horizontal bookmarks bar with drag-and-drop bookmarking.",
  uses: ["bookmarks"],
  height: 32,
  background: "glass",
  cornerRadius: 0,
  border: "bottom",
  paddingY: 2,
  props: {
    showHistoryButton: prop.toggle(true, { label: "Show history button" }),
  },
  parts: {
    bookmarks: {
      title: "Bookmarks",
      icon: "bookmark",
      render: (props, state) =>
        state.bookmarks.length === 0
          ? row([
              icon("star", { size: 11, color: "secondary" }),
              text("Bookmarks bar — drag a tab here or click ☆ in the address bar", {
                size: 11,
                color: "secondary",
                lineLimit: 1,
                grow: true,
              }),
            ], {
              spacing: 6,
              padding: [6, 0],
              height: 26,
              grow: true,
              cornerRadius: 6,
              onDrop: bookmarkDropped,
            })
          : scroll(state.bookmarks.map(bookmarkChip), {
              direction: "row",
              spacing: 4,
              indicators: false,
              grow: true,
              height: 26,
              onDrop: bookmarkDropped,
            }),
    },
    history: {
      title: "History shortcut",
      icon: "clock.arrow.circlepath",
      render: (props) =>
        props.showHistoryButton
          ? button({
              icon: "clock.arrow.circlepath",
              label: "History",
              size: 11,
              help: "Open History (⌘Y)",
              action: sdk.history.open(),
            })
          : null,
    },
  },
  // <aria:layout> Customize Layout rewrites the lines up to the closing marker.
  layout: row([
    part("bookmarks", { grow: true }),
    slot("trailing", { spacing: 4 }),
    part("history"),
  ], { spacing: 6, padding: [10, 0] }),
  // </aria:layout>
});
