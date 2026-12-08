// @ts-check
/// <reference path="../aria.d.ts" />

// A list provider: ranks open tabs, bookmarks and history against what's typed into the address.
// It draws nothing itself. Place a "Suggestions list" in the layout editor and design how each kind
// of row looks there; this file decides which rows show, what picking one does, and how the address
// field behaves around them:
// - ↑ and ↓ put the highlighted row's address in the field, without changing the rows. Keep typing to
//   carry on from it, press Return to go there (or switch to it if it's an open tab), or arrow back
//   past the first row to see what you typed.
// - Going to another page, or switching tabs, while the address is open closes it.

/**
 * @typedef {{
 *   id: string;
 *   kind: "tab" | "bookmark" | "page" | "search";
 *   title: string;
 *   message: string;
 *   address: string;
 *   tabId?: string;
 *   favicon: FaviconToken;
 *   score: number;
 *   completion?: string;
 * }} Candidate
 */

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

// The most rows it ranks. The list's own "Most at once" decides how many show.
const MOST = 20;

/**
 * Ranks what matches `rawQuery`, and the text Tab completes it to.
 * @param {BrowserState} state
 * @param {string} rawQuery
 * @param {Readonly<Record<string, JSONValue>>} props
 * @returns {{ items: Candidate[]; completion: string | null }}
 */
const rank = (state, rawQuery, props) => {
  const q = rawQuery.trim().toLowerCase();
  const qClean = stripScheme(q);
  const isBareQuery = q.length > 0 && !q.includes(" ");
  /** @type {Candidate[]} */
  const candidates = [];
  /** @type {Set<string>} */
  const seen = new Set();
  /** @param {string} address */
  const key = (address) => stripScheme(address).toLowerCase();
  /** @param {string} text */
  const completes = (text) => (isBareQuery && text.toLowerCase().startsWith(qClean) ? text : undefined);

  if (props.tabs !== false) {
    for (const tab of state.tabs) {
      if (!tab.url) continue;
      const clean = stripScheme(tab.url);
      const host = (tab.host || hostOnly(tab.url)).replace(/^www\./i, "");
      const score = q
        ? Math.max(matchScore(host, qClean) * 1.15, matchScore(clean, qClean), matchScore(tab.title, q) * 0.95)
        : tab.isActive ? 10 : 40;
      if (q && score <= 0) continue;
      seen.add(key(tab.url));
      candidates.push({
        id: "tab:" + tab.id, kind: "tab", title: tab.title || host || tab.url, message: clean,
        address: tab.url, tabId: tab.id, favicon: tab.favicon, score: score + 25, completion: completes(host),
      });
    }
  }

  if (props.bookmarks !== false) {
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
  }

  if (props.history !== false) {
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
  }

  candidates.sort((a, b) => b.score - a.score);
  const items = candidates.slice(0, MOST);
  const completion = items.find((item) => item.completion && item.completion.toLowerCase() !== qClean)?.completion ?? null;
  return { items, completion };
};

export default defineComponent({
  name: "Suggestions",
  group: "Navigation",
  title: "Address suggestions",
  icon: "text.magnifyingglass",
  summary: "Ranks open tabs, bookmarks and history against the address being typed.",
  opensAs: "none",
  uses: ["address", "tabs", "bookmarks", "history"],
  props: {
    tabs: prop.toggle(true, { label: "Open tabs" }),
    bookmarks: prop.toggle(true, { label: "Bookmarks" }),
    history: prop.toggle(true, { label: "History" }),
  },
  provides: {
    title: "Suggestions list",
    summary: "Tabs, bookmarks and history that match the address being typed.",
    style: "card",
    inputs: { query: "address" },
    kinds: { tab: "Open tab", bookmark: "Bookmark", page: "History", search: "Search" },
    fields: { title: "text", message: "text", badge: "text", address: "text", fill: "text", icon: "symbol", favicon: "image" },
    samples: {
      tab: { title: "Aria — a browser you arrange", message: "github.com/ryankuah/aria", badge: "Switch to Tab", icon: "arrow.right", favicon: "" },
      bookmark: { title: "Reading list", message: "example.com/reading", badge: "Bookmark", icon: "bookmark.fill", favicon: "" },
      page: { title: "How browsers paint", message: "web.dev/articles/rendering", icon: "clock.arrow.circlepath", favicon: "" },
      search: { title: "Search for “aria browser”", icon: "magnifyingglass" },
    },
  },
  items: (props, state, input) => {
    const query = String(input.query ?? "");
    const navigating = state.address.editing && state.address.mode === "navigate";
    const { items } = rank(state, query, props);
    if (items.length === 0) {
      const trimmed = query.trim();
      return trimmed
        ? [{ id: "search", kind: "search", title: `Search for “${trimmed}”`, icon: "magnifyingglass", fill: trimmed }]
        : [];
    }
    return items.map((item) => ({
      id: item.id,
      kind: item.kind,
      title: item.title,
      message: item.message,
      favicon: item.favicon,
      address: item.address,
      // What the address field shows while the arrow keys are on this row.
      fill: stripScheme(item.address),
      tabId: item.tabId ?? null,
      badge: navigating ? "Navigate" : item.kind === "tab" ? "Switch to Tab" : item.kind === "bookmark" ? "Bookmark" : null,
      icon: navigating
        ? "arrow.forward"
        : item.kind === "tab" ? "arrow.right" : item.kind === "bookmark" ? "bookmark.fill" : "clock.arrow.circlepath",
    }));
  },
  // The arrow keys moved onto a row, or off every row: show that row's address in the field.
  highlight: (aria, state, _local, item) => {
    if (!state.address.editing) return;
    aria.address.preview(item && item.fill ? String(item.fill) : undefined);
  },
  on: {
    // Another page loaded in the tab being edited. A prompt for a new tab isn't about that page.
    pageChanged: (aria, state) => {
      if (state.address.editing && state.address.mode === "navigate") aria.address.end();
    },
    // Another tab became active. A new tab that opened to be typed into keeps its address open.
    tabChanged: (aria, state, _local, event) => {
      const tabId = event && typeof event === "object" && !Array.isArray(event) ? event.tabId : null;
      if (state.address.editing && state.address.tabId !== tabId) aria.address.end();
    },
  },
  // A row was clicked, or Return pressed while the arrow keys were on it.
  select: (aria, state, _local, item, _props, input) => {
    const fromAddress = state.address.editing;
    if (item.kind === "search") {
      if (fromAddress) {
        aria.address.submit();
      } else {
        const query = String(input.query ?? "").trim();
        if (query) aria.tabs.open(query);
      }
      return;
    }
    const navigating = fromAddress && state.address.mode === "navigate";
    const address = String(item.address ?? "");
    if (item.kind === "tab" && !navigating && item.tabId) aria.tabs.select(String(item.tabId));
    else if (navigating) aria.page.navigate(address);
    else if (address) aria.tabs.open(address);
    if (fromAddress) aria.address.end();
  },
  // Keys the list doesn't use itself: Tab completes the address to the best match's site.
  key: (aria, state, _local, key, props, input) => {
    if (key !== "tab" || !state.address.editing) return;
    const { completion } = rank(state, String(input.query ?? ""), props);
    if (completion) aria.address.type(completion);
  },
});
