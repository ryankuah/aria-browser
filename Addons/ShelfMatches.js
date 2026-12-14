// @ts-check
/// <reference path="../aria.d.ts" />

// Any service implementing this read contract can supply rows. No access to its backing store.
const reload = sdk.services.request("shelf", "state", null, "shelf");
export default defineComponent({
  name: "ShelfMatches",
  title: "Reading list suggestions",
  group: "Research",
  icon: "books.vertical",
  opensAs: "none",
  services: { shelf: "^1" },
  uses: ["address", "pages"],
  contributes: "omnibox@1",
  onOpen: reload,
  on: { serviceChanged: reload },
  provides: {
    title: "Saved reading",
    inputs: { query: "address" },
    kinds: { saved: "Reading list" },
    fields: { title: "text", message: "text", icon: "symbol" },
    samples: { saved: { title: "Field notes", message: "example.org/field", icon: "books.vertical" } },
  },
  templates: {
    saved: { id: "row", type: "Item", item: { kind: "saved", height: 46, cornerRadius: 8 }, children: [
      { id: "icon", type: "ItemIcon", layout: { left: 10, width: 22, height: 22 } },
      { id: "title", type: "ItemTitle", layout: { left: 42, top: 5, right: 8, height: 18 } },
      { id: "url", type: "ItemMessage", layout: { left: 42, top: 25, right: 8, height: 15 } },
    ] },
  },
  items(_props, _state, input, { shelf }) {
    const entries = shelf && typeof shelf === "object" && "entries" in shelf ? shelf.entries : null;
    const query = /^@read(?:\s+(.*))?$/i.exec((input.query || "").trim());
    if (!query || !Array.isArray(entries)) return [];
    const filter = (query[1] || "").toLowerCase();
    return entries.filter(p => typeof p?.url === "string" && /^https?:\/\//i.test(p.url)
      && (String(p.title) + " " + p.url).toLowerCase().includes(filter)).slice(0, 20)
      .map((p, i) => ({ id: p.url, kind: "saved", title: String(p.title || p.url),
        message: p.url, icon: "books.vertical", score: 100 - i }));
  },
  select(aria, { address }, _local, item) {
    if (address.editing && address.mode === "navigate") aria.page.navigate(item.id);
    else aria.pages.open(item.id);
    if (address.editing) aria.address.end();
  },
});
