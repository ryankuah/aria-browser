// @ts-check
/// <reference path="../aria.d.ts" />

export default defineAddon({
  name: "ShelfStore",
  title: "Reading list service",
  icon: "books.vertical",
  version: "2.0.0",
  provides: { shelf: "1.0.0" },
  contracts: { shelf: {
    schema: "reading-list/1", initial: { entries: [] }, actions: ["save", "remove"],
    hooks: ["save"], events: ["saved", "removed"], contributions: ["filters"], metadata: true,
  } },
  setup() {
    return { shelf: {
      save(page, { state }) {
        if (!/^https?:\/\/[^\s]+$/i.test(page?.url) || page.url.length > 8192) throw Error("Expected a web address.");
        const entry = { id: page.url, url: page.url, title: String(page.title || page.url).slice(0, 512), saved: Date.now() };
        return { state: { entries: [entry, ...state.entries.filter(row => row.id !== entry.id)] }, event: "saved" };
      },
      remove(url, { state }) {
        return { state: { entries: state.entries.filter(row => row.id !== url) }, event: "removed" };
      },
    } };
  },
});
