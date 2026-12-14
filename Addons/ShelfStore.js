// @ts-check
/// <reference path="../aria.d.ts" />

// The original document collection is read once, only for a profile without
// service state. All subsequent providers consume the same host-owned records.
export default defineAddon({
  name: "ShelfStore",
  title: "Reading list service",
  icon: "books.vertical",
  version: "2.0.0",
  provides: { shelf: "1.0.0" },
  requires: { storage: "^1" },
  contracts: { shelf: {
    schema: "reading-list/1", initial: { entries: [] }, actions: ["save", "remove"],
    hooks: ["save"], events: ["saved", "removed"], contributions: ["filters"], metadata: true,
  } },
  setup({ deps }) {
    return { shelf: {
      async importState() {
        const data = await deps.storage.query("reading_shelf", { orderBy: [{field: "saved", dir: "desc"}], limit: 10000 });
        if (data.nextOffset != null || data.items.length >= 10000) throw Error("The existing reading list needs a larger migration.");
        return { entries: data.items };
      },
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
