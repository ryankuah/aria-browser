// @ts-check
/// <reference path="../aria.d.ts" />

// Select this provider for browser.bookmarks in Settings → Add-ons.
// Only the ID order crosses back. The browser retains the saved records.
export default defineAddon({
  name: "AlphabeticalBookmarks",
  title: "Alphabetical bookmarks",
  version: "1.0.0",
  provides: { "browser.bookmarks": "1.0.0" },
  permissions: ["browser"],
  setup() {
    return { "browser.bookmarks": {
      state(saved) {
        return saved.slice().sort((a, b) => a.title.localeCompare(b.title) || a.id.localeCompare(b.id)).map(item => item.id);
      },
    } };
  },
});
