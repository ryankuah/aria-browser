// @ts-check
/// <reference path="../aria.d.ts" />
/** @param {PagesState} pages */
const canPair = pages => pages.workspaces?.some(w => w.commands?.includes("split.pair")) ?? false;

export default defineComponent({
  name: "PageTabs",
  version: "1.1.0",
  title: "Tabs",
  group: "Tabs",
  icon: "rectangle.stack",
  opensAs: "none",
  uses: ["pages", "bookmarks"],
  provides: {
    title: "Open tabs",
    kinds: { tab: "Tab" },
    fields: { title: "text", message: "text", favicon: "image", icon: "symbol" },
    parts: ["ItemDismiss"],
    samples: { tab: { title: "Reading", message: "example.org", favicon: "", icon: "speaker.wave.2.fill", dismissible: true } },
  },
  templates: {
    tab: { id: "row", type: "Item", item: {"height":34,"kind":"tab","background":"none","border":"none","cornerRadius":8}, children: [
      {"id":"favicon","type":"ItemFavicon","layout":{"left":8,"width":16,"height":16}},
      {"id":"title","type":"ItemTitle","layout":{"left":32,"right":52,"height":16}},
      {"id":"icon","type":"ItemIcon","layout":{"right":30,"width":16,"height":16}},
      {"id":"dismiss","type":"ItemDismiss","layout":{"right":8,"width":16,"height":16}},
    ] },
  },
  items: (_, state) => state.pages.all.filter(page => {
    // Only hide a live page while another view presents its saved site.
    const pin = state.pages.channels["pins@1"]?.[page.id];
    return !pin || !state.bookmarks.some(site => site.id === pin);
  }).map((tab) => {
    const sound = tab.isAudible || tab.isMuted;
    return {
      id: tab.id, pageId: tab.id, kind: "tab", title: tab.title, message: tab.host || tab.subtitle,
      favicon: tab.favicon, url: tab.url, active: tab.focused, isLoading: tab.isLoading,
      help: [tab.title, tab.url].filter(Boolean).join("\n"),
      dismissible: true, closeOnHover: true, drag: "tab:" + tab.id,
      acceptsDrop: !tab.internal && canPair(state.pages),
      ...(sound ? { icon: tab.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill", iconAction: "mute" } : {}),
      menu: [
        state.pages.channels["pins@1"]?.[tab.id] ? { id: "unpin", label: "Unpin", icon: "pin.slash" }
          : { id: "bookmark", label: "Bookmark", icon: "bookmark" },
        ...(sound ? [{ id: "mute", label: tab.isMuted ? "Unmute Tab" : "Mute Tab" }] : []),
        { divider: true },
        { id: "copy", label: "Copy Link", icon: "link", enabled: !!tab.url },
        { id: "reopen", label: "Reopen Closed Tab", icon: "arrow.uturn.backward" },
        { id: "dismiss", label: "Close Tab", icon: "xmark" },
      ],
    };
  }),
  select(aria, _state, _local, item) {
    switch (item.action) {
      case "copy": return aria.copy(String(item.url));
      case "unpin": return aria.run("pins.release", item.id);
      case "bookmark": return aria.bookmarks.save(item.id);
      case "mute": return aria.pages.mute(item.id);
      case "reopen": return aria.run("reopenPage");
      case "dismiss": return aria.pages.close(item.id);
      default: return aria.pages.focus(item.id);
    }
  },
  drop(aria, state, _local, { text, before, onto }) {
    if (!text.startsWith("tab:")) return;
    const id = text.slice(4);
    const source = state.pages.all.find(tab => tab.id === id);
    if (!source) return;
    if (onto != null) {
      if (id !== onto && !source.internal && canPair(state.pages) &&
          state.pages.all.some(tab => tab.id === onto && !tab.internal)) {
        aria.run("split.pair", [onto, id]);
      }
      return;
    }
    aria.pages.move(id, before ?? undefined);
  },
});
