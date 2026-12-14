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
  name: "HistoryMatches",
  title: "Browsing history suggestions",
  group: "Navigation",
  icon: "clock.arrow.circlepath",
  opensAs: "none",
  uses: ["address", "history"],
  contributes: "omnibox@1",
  props: { history: prop.toggle(true, { label: "Browsing history" }) },
  provides: {
    title: "Browsing history matches",
    style: "card",
    inputs: { query: "address" },
    kinds: { page: "Browsing history" },
    fields: { title: "text", message: "text", badge: "text", address: "text", fill: "text", icon: "symbol", favicon: "image" },
    samples: {
      page: { title: "How browsers paint", message: "web.dev/articles/rendering", icon: "clock.arrow.circlepath", favicon: "" },
    },
  },
  templates: { page: { id: "row", type: "Item", item: {"height": 46, "kind": "page", "background": "none", "border": "none", "cornerRadius": 8}, children: [
      {"id": "address-suggestions-page-favicon", "type": "ItemFavicon", "layout": {"left": 8, "top": 8, "width": 30, "height": 30}},
      {"id": "address-suggestions-page-title", "type": "ItemTitle", "layout": {"left": 48, "top": 6, "right": 132, "height": 18}},
      {"id": "address-suggestions-page-message", "type": "ItemMessage", "layout": {"left": 48, "top": 25, "right": 132, "height": 14}},
      {"id": "address-suggestions-page-badge", "type": "ItemBadge", "layout": {"top": 15, "right": 46, "width": 80, "height": 16}},
      {"id": "address-suggestions-page-icon", "type": "ItemIcon", "layout": {"top": 8, "right": 8, "width": 30, "height": 30}},
    ] } },
  items(props, state, input) {
    if (props.history === false) return [];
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
    /** @type {Map<string, { host: string; favicon: FaviconToken; count: number }>} */
    const sites = new Map();
    for (const visit of state.history?.visits ?? []) {
      if (!visit.url) continue;
      const host = (visit.host || hostOnly(visit.url)).replace(/^www\./i, "");
      if (host) {
        const hostLower = host.toLowerCase();
        const site = sites.get(hostLower);
        if (site) site.count += 1;
        else sites.set(hostLower, { host, favicon: visit.favicon, count: 1 });
      }
      const clean = stripScheme(visit.url);
      const visitKey = clean.toLowerCase();
      if (seen.has(visitKey)) continue;
      const score = q
        ? Math.max(matchScore(host, qClean), matchScore(clean, qClean) * 1.05, matchScore(visit.title, q) * 0.9)
        : 20;
      if (q && score <= 0) continue;
      seen.add(visitKey);
      candidates.push({
        id: "page:" + visit.id, kind: "page", title: visit.title || host || visit.url,
        message: visit.displayUrl || clean, address: visit.url, favicon: visit.favicon, score, completion: completes(clean),
      });
    }
    // Sites visited often, for quick domain completion.
    if (qClean.length >= 1) {
      for (const site of sites.values()) {
        if (seen.has(site.host.toLowerCase())) continue;
        const hostScore = matchScore(site.host, qClean);
        if (hostScore <= 0) continue;
        seen.add(site.host.toLowerCase());
        candidates.push({
          id: "site:" + site.host.toLowerCase(), kind: "page", title: site.host,
          message: site.count > 1 ? site.count + " visits" : "Visited site", address: "https://" + site.host,
          favicon: site.favicon, score: hostScore + Math.min(site.count * 3, 24) + 15, completion: completes(site.host),
        });
      }
    }
    return candidates.sort((a, b) => b.score - a.score).slice(0, 20).map((item) => ({
      ...item,
      fill: stripScheme(item.address),
      deduplicate: key(item.address),
      keys: item.completion && item.completion.toLowerCase() !== qClean ? ["tab"] : [],
      badge: navigating ? "Navigate" : null,
      icon: navigating ? "arrow.forward" : "clock.arrow.circlepath",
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
