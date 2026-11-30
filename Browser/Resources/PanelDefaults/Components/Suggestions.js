// @ts-check
/// <reference path="../aria.d.ts" />

// Ranks autocomplete suggestions from open tabs, bookmarks, and browsing history
// while an address is typed. It draws nothing itself: Suggestions lists show what
// `items` returns, each as the item the layout gives its kind. An address Field
// links to "list:suggestions" so typing opens the panel around those lists.

/**
 * @typedef {{
 *   id: string;
 *   kind: "tab" | "bookmark" | "site" | "page";
 *   title: string;
 *   subtitle: string;
 *   address: string;
 *   tabId?: string;
 *   favicon: FaviconToken;
 *   score: number;
 *   completion?: string;
 * }} SuggestionItem
 */

/** @param {string} raw */
const stripScheme = (raw) => raw.replace(/^https?:\/\//i, "").replace(/^www\./i, "").replace(/\/$/, "");

/** @param {string} raw */
const normalizeQuery = (raw) => raw.trim().toLowerCase();

/** @param {string} raw */
const hostOnly = (raw) => {
  const clean = stripScheme(raw);
  const slash = clean.indexOf("/");
  return (slash === -1 ? clean : clean.slice(0, slash)).toLowerCase();
};

/**
 * Computes ranked autocomplete suggestions and optional inline completion from tabs, bookmarks, and history.
 * @param {BrowserState} state
 * @param {string} rawQuery
 * @param {number} limit
 * @returns {{ items: SuggestionItem[]; completion: string | null }}
 */
const computeAutocomplete = (state, rawQuery, limit) => {
  const q = normalizeQuery(rawQuery);
  const qClean = stripScheme(q);
  const isBareQuery = q.length > 0 && !q.includes(" ");

  /** @type {SuggestionItem[]} */
  const candidates = [];
  /** @type {Set<string>} */
  const seenAddresses = new Set();

  /** @param {string} address */
  const dedupeKey = (address) => stripScheme(address).toLowerCase();

  /** @param {string} text @param {string} needle */
  const matchScore = (text, needle) => {
    if (!needle) return 10;
    const lower = text.toLowerCase();
    if (lower === needle) return 120;
    if (lower.startsWith(needle)) return 90;
    const idx = lower.indexOf(needle);
    if (idx !== -1) return Math.max(30, 70 - Math.min(idx, 40));
    return 0;
  };

  // 1. Open tabs
  for (const tab of state.tabs) {
    if (!tab.url) continue;
    const cleanUrl = stripScheme(tab.url);
    const host = (tab.host || hostOnly(tab.url)).replace(/^www\./i, "");
    const score = q
      ? Math.max(
          matchScore(host, qClean) * 1.15,
          matchScore(cleanUrl, qClean),
          matchScore(tab.title, q) * 0.95
        )
      : tab.isActive
        ? 10
        : 40;
    if (q && score <= 0) continue;

    const key = dedupeKey(tab.url);
    seenAddresses.add(key);
    candidates.push({
      id: "tab:" + tab.id,
      kind: "tab",
      title: tab.title || host || tab.url,
      subtitle: cleanUrl,
      address: tab.url,
      tabId: tab.id,
      favicon: tab.favicon,
      score: score + 25,
      completion: isBareQuery && host.toLowerCase().startsWith(qClean) ? host : undefined,
    });
  }

  // 2. Bookmarks
  for (const bm of state.bookmarks) {
    if (!bm.url) continue;
    const key = dedupeKey(bm.url);
    if (seenAddresses.has(key)) continue;
    const cleanUrl = stripScheme(bm.url);
    const host = (bm.host || hostOnly(bm.url)).replace(/^www\./i, "");
    const score = q
      ? Math.max(
          matchScore(host, qClean) * 1.15,
          matchScore(cleanUrl, qClean),
          matchScore(bm.title, q) * 0.95
        )
      : 35;
    if (q && score <= 0) continue;

    seenAddresses.add(key);
    candidates.push({
      id: "bookmark:" + bm.id,
      kind: "bookmark",
      title: bm.title || host || bm.url,
      subtitle: cleanUrl,
      address: bm.url,
      favicon: bm.favicon,
      score: score + 20,
      completion: isBareQuery && host.toLowerCase().startsWith(qClean) ? host : undefined,
    });
  }

  // 3. History sites & pages
  /** @type {Map<string, { host: string; url: string; title: string; favicon: FaviconToken; count: number; latest: number }>} */
  const sitesByHost = new Map();
  const visits = state.history?.visits ?? [];

  for (const visit of visits) {
    if (!visit.url) continue;
    const host = (visit.host || hostOnly(visit.url)).replace(/^www\./i, "");
    if (host) {
      const existing = sitesByHost.get(host.toLowerCase());
      if (existing) {
        existing.count += 1;
      } else {
        sitesByHost.set(host.toLowerCase(), {
          host,
          url: "https://" + host,
          title: host,
          favicon: visit.favicon,
          count: 1,
          latest: visit.visitedAt,
        });
      }
    }

    const key = dedupeKey(visit.url);
    if (seenAddresses.has(key)) continue;
    const cleanUrl = stripScheme(visit.url);
    const score = q
      ? Math.max(
          matchScore(host, qClean),
          matchScore(cleanUrl, qClean) * 1.05,
          matchScore(visit.title, q) * 0.9
        )
      : 20;
    if (q && score <= 0) continue;

    seenAddresses.add(key);
    candidates.push({
      id: "page:" + visit.id,
      kind: "page",
      title: visit.title || host || visit.url,
      subtitle: visit.displayUrl || cleanUrl,
      address: visit.url,
      favicon: visit.favicon,
      score,
      completion: isBareQuery && cleanUrl.toLowerCase().startsWith(qClean) ? cleanUrl : undefined,
    });
  }

  // Add top matching hosts as site suggestions for fast domain completion
  if (qClean.length >= 1) {
    for (const site of sitesByHost.values()) {
      const key = site.host.toLowerCase();
      if (seenAddresses.has(key)) continue;
      const hostScore = matchScore(site.host, qClean);
      if (hostScore <= 0) continue;
      seenAddresses.add(key);
      candidates.push({
        id: "site:" + key,
        kind: "site",
        title: site.host,
        subtitle: site.count > 1 ? site.count + " visits" : "Visited site",
        address: site.url,
        favicon: site.favicon,
        score: hostScore + Math.min(site.count * 3, 24) + 15,
        completion: isBareQuery && site.host.toLowerCase().startsWith(qClean) ? site.host : undefined,
      });
    }
  }

  candidates.sort((a, b) => b.score - a.score);
  const items = candidates.slice(0, Math.max(1, limit));

  let completion = null;
  if (isBareQuery) {
    for (const item of items) {
      if (item.completion && item.completion.toLowerCase() !== qClean) {
        completion = item.completion;
        break;
      }
    }
  }

  return { items, completion };
};

/** @param {Aria} aria @param {BrowserState} state @param {SuggestionItem} item */
const openSuggestion = (aria, state, item) => {
  const navigating = state.address.mode === "navigate";
  if (item.kind === "tab" && !navigating && item.tabId) {
    aria.tabs.select(item.tabId);
  } else if (navigating) {
    aria.page.navigate(item.address);
  } else {
    aria.tabs.open(item.address);
  }
  aria.address.end();
};

/**
 * A suggestion as a Suggestions list draws it: its kind picks the item, and the rest fills its parts.
 * @param {SuggestionItem} item @param {boolean} selected @param {boolean} navigating
 */
const listItem = (item, selected, navigating) => {
  const badge = navigating
    ? "Navigate"
    : item.kind === "tab"
      ? "Switch to Tab"
      : item.kind === "bookmark"
        ? "Bookmark"
        : null;
  const icon = navigating
    ? "arrow.forward"
    : item.kind === "tab"
      ? "arrow.right"
      : item.kind === "bookmark"
        ? "bookmark.fill"
        : item.kind === "site"
          ? "globe"
          : "clock.arrow.circlepath";
  return {
    id: item.id,
    kind: item.kind === "site" ? "page" : item.kind,
    title: item.title,
    message: item.subtitle,
    favicon: item.favicon,
    badge,
    icon,
    selected,
  };
};

const SEARCH_ID = "search";

export default defineComponent({
  name: "Suggestions",
  group: "Navigation",
  title: "Address suggestions",
  icon: "text.magnifyingglass",
  summary: "Ranks open tabs, bookmarks, and history against the address being typed, for Suggestions lists to show.",
  opensAs: "none",
  uses: ["address", "tabs", "bookmarks", "history"],
  props: {
    limit: prop.number(6, { min: 3, max: 12, step: 1, label: "Max suggestions" }),
  },
  handles: {
    addressKey: (aria, state, _local, key, props) => {
      const limit = Number(props?.limit ?? 6);
      const { items, completion } = computeAutocomplete(state, state.address.text, limit);
      if (key === "up" || key === "down") {
        aria.open("list:suggestions");
        if (items.length === 0) return;
        const step = key === "down" ? 1 : -1;
        const current = state.address.selected;
        let next = current + step;
        if (current === -1 && step < 0) next = items.length - 1;
        if (next >= items.length) next = 0;
        aria.address.select(next < -1 ? -1 : next);
        return;
      }
      if (key === "tab") {
        if (completion) aria.address.type(completion);
        return;
      }
      if (key === "submit") {
        const pick = items[state.address.selected];
        if (pick) openSuggestion(aria, state, pick);
        else aria.address.submit();
      }
    },
    // A row clicked in a Suggestions list.
    openSuggestion: (aria, state, _local, id, props) => {
      if (id === SEARCH_ID) {
        aria.address.submit();
        return;
      }
      const limit = Number(props?.limit ?? 6);
      const pick = computeAutocomplete(state, state.address.text, limit).items.find((item) => item.id === id);
      if (pick) openSuggestion(aria, state, pick);
    },
  },
  items: (props, state) => {
    const limit = Number(props.limit ?? 6);
    const query = state.address.text ?? "";
    const selected = state.address.selected ?? -1;
    const navigating = state.address.mode === "navigate";
    const { items } = computeAutocomplete(state, query, limit);
    const trimmed = query.trim();
    if (items.length === 0) {
      return trimmed
        ? [{ id: SEARCH_ID, kind: "search", title: `Search for “${trimmed}”`, icon: "magnifyingglass" }]
        : [];
    }
    return items.map((item, index) => listItem(item, index === selected, navigating));
  },
});
