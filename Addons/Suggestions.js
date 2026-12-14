// @ts-check
/// <reference path="../aria.d.ts" />

// The list owns field bindings and merge rules. Result sources own their actions and appearance.
export default defineComponent({
  name: "Suggestions",
  group: "Navigation",
  title: "Address suggestions",
  icon: "text.magnifyingglass",
  opensAs: "none",
  uses: ["address"],
  accepts: "omnibox@1",
  merge: { ranked: true, sharedKeys: true, bestKeys: ["tab"] },
  provides: {
    title: "Suggestions list",
    style: "card",
    inputs: { query: "address" },
    kinds: { search: "Search" },
    fields: { title: "text", icon: "symbol" },
    samples: { search: { title: "Search the web", icon: "magnifyingglass" } },
  },
  templates: { search: { id: "row", type: "Item", item: {"height": 46, "kind": "search", "background": "none", "border": "none", "cornerRadius": 8}, children: [
      {"id": "address-suggestions-search-icon", "type": "ItemIcon", "layout": {"left": 8, "top": 8, "width": 30, "height": 30}},
      {"id": "address-suggestions-search-title", "type": "ItemTitle", "layout": {"left": 48, "top": 14, "right": 12, "height": 18}},
    ] } },
  items: (_, _state, input) => {
    const query = (input.query || "").trim();
    return query ? [{ id: "search", kind: "search", title: "Search for “" + query + "”",
      fill: query, icon: "magnifyingglass", fallback: true }] : [];
  },
  highlight(aria, state, _local, item) {
    if (state.address.editing) aria.address.preview(item?.fill ? String(item.fill) : undefined);
  },
  select(aria, state, _local, _item, _props, input) {
    if (state.address.editing) aria.address.submit();
    else if (input.query?.trim()) aria.pages.openAddress(input.query.trim());
  },
  on: {
    // Another page loaded in the tab being edited. A prompt for a new tab isn't about that page.
    pageChanged: (aria, state) => {
      if (state.address.editing && state.address.mode === "navigate") aria.address.end();
    },
    // Another tab became active. A new tab that opened to be typed into keeps its address open.
    pageFocused: (aria, state, _local, event) => {
      const pageId = event && typeof event === "object" && "pageId" in event ? event.pageId : null;
      if (state.address.editing && state.address.pageId !== pageId) aria.address.end();
    },
  },
});
