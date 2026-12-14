// @ts-check
/// <reference path="../aria.d.ts" />

/** @param {string} raw */
const stripScheme = (raw) => raw.replace(/^https?:\/\//i, "").replace(/^www\./i, "").replace(/\/$/, "");

/** @param {string} raw */
const hostOnly = (raw) => {
  const clean = stripScheme(raw);
  const slash = clean.indexOf("/");
  return (slash === -1 ? clean : clean.slice(0, slash)).toLowerCase();
};

/** @param {string} text @param {string} needle */
const matchScore = (text, needle) => {
  if (!needle) return 10;
  const lower = String(text ?? "").toLowerCase();
  if (lower === needle) return 120;
  if (lower.startsWith(needle)) return 90;
  const index = lower.indexOf(needle);
  if (index !== -1) return Math.max(30, 70 - Math.min(index, 40));
  return 0;
};

export default defineComponent({
  name: "BookmarkMatches",
  title: "Bookmarks suggestions",
  group: "Navigation",
  icon: "bookmark.fill",
  opensAs: "none",
  uses: ["address", "bookmarks"],
  contributes: "omnibox@1",
  props: { bookmarks: prop.toggle(true, { label: "Bookmarks" }) },
  provides: {
    title: "Bookmarks matches",
    style: "card",
    inputs: { query: "address" },
    kinds: { bookmark: "Bookmarks" },
    fields: { title: "text", message: "text", badge: "text", address: "text", fill: "text", icon: "symbol", favicon: "image" },
    samples: {
      bookmark: { title: "Reading list", message: "example.com/reading", badge: "Bookmark", icon: "bookmark.fill", favicon: "" },
    },
  },
  templates: { bookmark: { id: "row", type: "Item", item: {"height": 46, "kind": "bookmark", "background": "none", "border": "none", "cornerRadius": 8}, children: [
      {"id": "address-suggestions-bookmark-favicon", "type": "ItemFavicon", "layout": {"left": 8, "top": 8, "width": 30, "height": 30}},
      {"id": "address-suggestions-bookmark-title", "type": "ItemTitle", "layout": {"left": 48, "top": 6, "right": 132, "height": 18}},
      {"id": "address-suggestions-bookmark-message", "type": "ItemMessage", "layout": {"left": 48, "top": 25, "right": 132, "height": 14}},
      {"id": "address-suggestions-bookmark-badge", "type": "ItemBadge", "layout": {"top": 15, "right": 46, "width": 80, "height": 16}},
      {"id": "address-suggestions-bookmark-icon", "type": "ItemIcon", "layout": {"top": 8, "right": 8, "width": 30, "height": 30}},
    ] } },
  items(props, state, input) {
    if (props.bookmarks === false) return [];
    const navigating = state.address.editing && state.address.mode === "navigate";
    const q = (input.query || "").trim().toLowerCase();
    const qClean = stripScheme(q);
    const isBareQuery = q.length > 0 && !q.includes(" ");
    /** @type {{id:string,kind:string,address:string,score:number,completion?:string,title:string,message:string,favicon:string,pageId?:string}[]} */
    const candidates = [];
    /** @type {Set<string>} */
    const seen = new Set();
    /** @param {string} address */
    const key = (address) => stripScheme(address).toLowerCase();
    /** @param {string} text */
    const completes = (text) => (isBareQuery && text.toLowerCase().startsWith(qClean) ? text : undefined);
    for (const bookmark of state.bookmarks) {
      if (!bookmark.url || seen.has(key(bookmark.url))) continue;
      const clean = stripScheme(bookmark.url);
      const host = (bookmark.host || hostOnly(bookmark.url)).replace(/^www\./i, "");
      const score = q
        ? Math.max(matchScore(host, qClean) * 1.15, matchScore(clean, qClean), matchScore(bookmark.title, q) * 0.95)
        : 35;
      if (q && score <= 0) continue;
      seen.add(key(bookmark.url));
      candidates.push({
        id: "bookmark:" + bookmark.id, kind: "bookmark", title: bookmark.title || host || bookmark.url, message: clean,
        address: bookmark.url, favicon: bookmark.favicon, score: score + 20, completion: completes(host),
      });
    }
    return candidates.sort((a, b) => b.score - a.score).slice(0, 20).map((item) => ({
      ...item,
      fill: stripScheme(item.address),
      deduplicate: key(item.address),
      keys: item.completion && item.completion.toLowerCase() !== qClean ? ["tab"] : [],
      badge: navigating ? "Navigate" : "Bookmark",
      icon: navigating ? "arrow.forward" : "bookmark.fill",
    }));
  },
  highlight(aria, state, _local, item) {
    if (state.address.editing) aria.address.preview(item?.fill ? String(item.fill) : undefined);
  },
  key(aria, state, _local, key, _props, _input, item) {
    if (key === "tab" && state.address.editing && item?.completion) aria.address.type(String(item.completion));
  },
  select(aria, state, _local, item) {
    if (state.address.editing && state.address.mode === "navigate") aria.page.navigate(String(item.address));
    else aria.pages.openAddress(String(item.address));
    if (state.address.editing) aria.address.end();
  },
});
