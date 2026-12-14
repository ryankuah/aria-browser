// @ts-check
/// <reference path="../aria.d.ts" />

// Ordering, dismissal and keyboard selection are independent of the list's appearance.
/** @param {Aria} aria @param {BrowserState} state @param {number} number */
function select(aria, state, number) {
  const saved = state.bookmarks;
  const pins = state.pages.channels["pins@1"] ?? {};
  const index = number - 1;
  if (saved[index]) return aria.bookmarks.open(saved[index].id);
  const remaining = state.pages.all.filter(page => !saved.some(site => site.id === pins[page.id]));
  const page = remaining[index - saved.length];
  if (page) aria.pages.focus(page.id);
}

export default defineComponent({
  name: "Tabs",
  title: "Page order and shortcuts",
  icon: "square.on.square",
  group: "Tabs",
  opensAs: "none",
  uses: ["pages", "bookmarks"],
  hooks: [
    { hook: "page.insert", value: "afterSource" },
    { hook: "page.afterClose", value: "opener" },
  ],
  keys: Object.fromEntries(Array.from({ length: 9 }, (_, i) => ["cmd+" + (i + 1), /** @type {ActionFunction} */ ((aria, state) => select(aria, state, i + 1))])),
  handles: {
    "tabs.selectItem"(aria, state, _local, index) {
      if (typeof index === "number") select(aria, state, index);
    },
  },
});
