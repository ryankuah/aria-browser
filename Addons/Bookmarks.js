// @ts-check
/// <reference path="../aria.d.ts" />

// Match the saved-site store while resolving a new pin. Once the row exists, its ID
// is authoritative, so editing the saved URL leaves the same page attached.
/** @param {string} raw */
function bookmarkKey(raw) {
  const parts = /^(https?:\/\/)([^/?#]+)([^?#]*)(\?[^#]*)?/i.exec(raw);
  if (!parts) return raw;
  const [, scheme, authority, path, query = ""] = parts;
  const at = authority.lastIndexOf("@") + 1;
  return scheme.toLowerCase() + authority.slice(0, at) + authority.slice(at).toLowerCase() +
    (path.length > 1 ? path.replace(/\/$/, "") : path) + query;
}

/** @param {JSONData} pin */
function pendingURL(pin) {
  return pin && typeof pin === "object" && "pending" in pin && typeof pin.pending === "string" ? pin.pending : null;
}

/** @type {ActionFunction} */
const pin = (aria, { pages, bookmarks }, _local, arg) => {
  if (arg && typeof arg === "object" && "url" in arg && typeof arg.url === "string") {
    aria.bookmarks.save({ url: arg.url, title: "title" in arg ? String(arg.title) : arg.url });
    return;
  }
  const page = pages.all.find(p => p.id === (typeof arg === "string" ? arg : pages.focused));
  if (!page || page.internal || !/^https?:\/\//i.test(page.url)) return;
  const key = bookmarkKey(page.url);
  const site = bookmarks.find(b => bookmarkKey(b.url) === key);
  const previous = pages.metadata[page.id];
  if (site && previous === site.id) {
    aria.pages.metadata(page.id, null);
    return;
  }
  // Save exactly the address we observed, including during provisional navigation.
  if (!site) aria.bookmarks.save({ url: page.url, title: page.title || page.url });
  for (const [id, binding] of Object.entries(pages.metadata)) {
    if (id === page.id) continue;
    const pending = pendingURL(binding);
    if ((site && binding === site.id) || (pending && bookmarkKey(pending) === key)) aria.pages.metadata(id, null);
  }
  aria.pages.metadata(page.id, site?.id ?? { pending: page.url });
};

/** @type {ActionFunction} */
const reconcile = (aria, { pages, bookmarks }) => {
  const ids = new Set(bookmarks.map(site => site.id));
  for (const [id, binding] of Object.entries(pages.metadata)) {
    if (typeof binding === "string" && ids.has(binding)) continue;
    const pending = pendingURL(binding);
    const site = pending && bookmarks.find(b => bookmarkKey(b.url) === bookmarkKey(pending));
    aria.pages.metadata(id, site ? site.id : null);
  }
};

export default defineComponent({
  name: "Bookmarks",
  title: "Pin saved sites",
  icon: "pin",
  group: "Bookmarks",
  opensAs: "none",
  uses: ["pages", "bookmarks"],
  publishes: "pins@1",
  keys: { "cmd+d": pin },
  handles: {
    saveBookmark: pin,
    "pins.release"(aria, state, _local, id) {
      if (typeof id === "string" && state.pages.metadata[id]) aria.pages.metadata(id, null);
    },
    openBookmark(aria, state, _local, id) {
      const site = state.bookmarks.find(item => item.id === id);
      if (!site) return;
      const page = state.pages.all.find(p => state.pages.metadata[p.id] === site.id);
      if (page) aria.pages.focus(page.id);
      else aria.pages.open(site.url, false, site.id);
    },
    removeBookmark(aria, _state, _local, id) {
      if (typeof id === "string") aria.bookmarks.remove(id);
    },
  },
  on: { bookmarksChanged: reconcile, metadataChanged: reconcile },
});
