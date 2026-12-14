// @ts-check
/// <reference path="../aria.d.ts" />
export default defineComponent({
  name: "SavedSites",
  title: "Bookmarks",
  group: "Bookmarks",
  icon: "bookmark",
  opensAs: "none",
  uses: ["bookmarks", "pages"],
  provides: {
    title: "Saved sites",
    kinds: { bookmark: "Bookmark" },
    fields: { title: "text", message: "text", favicon: "image" },
    parts: ["ItemDismiss"],
    samples: { bookmark: { title: "Reading", message: "example.org", favicon: "", dismissible: true } },
  },
  templates: {
    bookmark: { id: "row", type: "Item", item: { kind: "bookmark", height: 34, cornerRadius: 8 }, children: [
      { id: "favicon", type: "ItemFavicon", layout: { left: 8, width: 16, height: 16 } },
      { id: "title", type: "ItemTitle", layout: { left: 32, right: 30, height: 16 } },
      { id: "close", type: "ItemDismiss", layout: { right: 8, width: 16, height: 16 } },
    ] },
  },
  items: (_, state) => state.bookmarks.map((site) => {
    const live = state.pages.all.find(page => state.pages.channels["pins@1"]?.[page.id] === site.id);
    return {
      id: site.id, kind: "bookmark", pageId: live?.id, title: site.title, message: site.host,
      favicon: site.favicon, url: site.url, help: site.title + "\n" + site.url, active: !!live?.focused,
      dim: !live?.id, dismissible: !!live?.id, closeOnHover: true,
      menu: [
        { id: "open", label: "Open Bookmark" },
        { id: "edit", label: "Edit URL…", icon: "pencil" },
        { id: "copy", label: "Copy URL", icon: "link" },
        ...(live?.id ? [{ id: "dismiss", label: "Close Tab", icon: "xmark" }] : []),
        { divider: true },
        { id: "remove", label: "Remove Bookmark", icon: "trash", destructive: true },
      ],
    };
  }),
  select(aria, _state, _local, item) {
    switch (item.action) {
      case "edit": return aria.bookmarks.edit(item.id);
      case "copy": return aria.bookmarks.copy(item.id);
      case "remove": return aria.bookmarks.remove(item.id);
      case "dismiss": if (item.pageId) aria.pages.close(String(item.pageId)); return;
      default: return aria.bookmarks.open(item.id);
    }
  },
  drop(aria, state, _local, { text }) {
    const id = text.slice(4);
    if (text.startsWith("tab:") && state.pages.all.some((tab) => tab.id === id)) aria.bookmarks.save(id);
  },
});
