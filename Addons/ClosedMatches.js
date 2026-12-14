// @ts-check
/// <reference path="../aria.d.ts" />

export default defineComponent({
  name: "ClosedMatches",
  title: "Recently closed pages",
  icon: "clock.arrow.circlepath",
  group: "Session",
  uses: ["session", "address", "pages"],
  opensAs: "none",
  contributes: "omnibox@1",
  provides: {
    title: "Search closed pages",
    inputs: { query: "address" },
    kinds: { closed: "Reopen a page" },
    fields: { icon: "symbol", title: "text", message: "text" },
    samples: { closed: { title: "Reopen Recipe", message: "example.org/recipe", icon: "arrow.uturn.backward" } },
  },
  templates: {
    closed: { id: "row", type: "Item", item: { kind: "closed", height: 46, cornerRadius: 8 }, children: [
      { id: "icon", type: "ItemIcon", layout: { left: 10, width: 22, height: 22 } },
      { id: "title", type: "ItemTitle", layout: { left: 42, top: 5, right: 8, height: 18 } },
      { id: "url", type: "ItemMessage", layout: { left: 42, top: 25, right: 8, height: 15 } },
    ] },
  },
  items(_props, { session }, input) {
    const query = /^@closed(?:\s+(.*))?$/i.exec((input.query || "").trim());
    if (!query) return [];
    const filter = (query[1] || "").toLowerCase();
    return session.recent.filter(p => [p.title, p.url].some(s => s?.toLowerCase().includes(filter)))
      .map((p, i) => ({ id: p.id, kind: "closed", title: "Reopen " + (p.title || p.url || "page"),
        message: p.url || "", icon: "arrow.uturn.backward", score: 100 - i }));
  },
  select(aria, { address, session }, _local, item) {
    if (!session.recent.some(p => p.id === item.id)) return;
    if (address.editing) aria.address.end();
    aria.pages.restore(item.id);
  },
});
