// @ts-check
/// <reference path="../aria.d.ts" />

// A page list without a tabs dependency. Each panel gets an independent filter. Copies share group membership.
/** @type {JSONData} */
const panel = {
  id: "stacks", type: "Panel", layout: { width: 246, height: 360 },
  panel: { title: "Page stacks", alwaysShowing: true, flow: "vertical", spacing: 4, background: "glass" },
  children: [
    { id: "filter", type: "Field", layout: { height: 34 },
      props: { content: "input", placeholder: "Filter or name a stack", input: "$filter", linked: "pages" } },
    { id: "pages", type: "ItemList",
      list: { source: "component", provider: "PageStacks", inputs: { query: "$filter" }, spacing: 2, limit: 500 } },
  ],
};

export default defineComponent({
  name: "PageStacks",
  title: "Page stacks",
  icon: "square.stack",
  group: "Workspaces",
  opensAs: "none",
  uses: ["pages"],
  blueprint: panel,
  placements: [{ slot: "navigation.pages", node: { ...panel, layout: {} } }],
  provides: {
    title: "Pages by stack",
    inputs: { query: "group" },
    kinds: { page: "Grouped page", assign: "Assign current page" },
    fields: { title: "text", message: "text", favicon: "image", icon: "symbol" },
    parts: ["ItemDismiss"],
    samples: {
      page: { title: "Conference", message: "Travel · example.org", favicon: "", dismissible: true },
      assign: { title: "Add current page to Travel", icon: "plus.square" },
    },
  },
  templates: {
    page: { id: "row", type: "Item", item: { kind: "page", height: 46, cornerRadius: 8 }, children: [
      { id: "site", type: "ItemFavicon", layout: { left: 6, width: 26, height: 26 } },
      { id: "title", type: "ItemTitle", layout: { left: 38, top: 6, right: 25, height: 18 } },
      { id: "stack", type: "ItemMessage", layout: { left: 38, top: 25, right: 25, height: 14 } },
      { id: "close", type: "ItemDismiss", layout: { right: 4, width: 18, height: 18 } },
    ] },
    assign: { id: "new", type: "Item", item: { kind: "assign", height: 34, cornerRadius: 8 }, children: [
      { id: "plus", type: "ItemIcon", layout: { left: 6, width: 24, height: 24 } },
      { id: "title", type: "ItemTitle", layout: { left: 36, right: 6, height: 18 } },
    ] },
  },
  items(_props, { pages }, input) {
    const query = (input.query ?? "").trim().slice(0, 100);
    const grouped = pages.all.map(p => ({ page: p, group: String(pages.metadata[p.id] ?? "") }));
    const rows = grouped.filter(({ page, group }) =>
      [group, page.title, page.url].some(s => s.toLowerCase().includes(query.toLowerCase())))
      .sort((a, b) => a.group.localeCompare(b.group))
      .map(({ page, group }) => ({
        kind: "page", id: page.id, title: page.title || "New page", active: page.focused,
        message: [group, page.host].filter(Boolean).join(" · "), favicon: page.favicon,
        dismissible: true, closeOnHover: true,
        menu: group ? [{ id: "clear", label: "Remove from " + group }] : [],
      }));
    if (query && pages.focused && pages.metadata[pages.focused] !== query) {
      return [...rows, { kind: "assign", id: "assign", target: pages.focused, group: query,
        title: "Add current page to “" + query + "”", icon: "plus.square" }];
    }
    return rows;
  },
  select(aria, _state, _local, item) {
    if (item.kind === "assign") return aria.pages.metadata(String(item.target), item.group);
    if (item.action === "dismiss") return aria.pages.close(item.id);
    if (item.action === "clear") return aria.pages.metadata(item.id, null);
    aria.pages.focus(item.id);
  },
});
