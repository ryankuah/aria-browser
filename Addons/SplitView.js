// @ts-check
/// <reference path="../aria.d.ts" />

export default defineComponent({
  name: "SplitView",
  version: "1.1.0",
  title: "Split view",
  icon: "rectangle.split.2x1",
  summary: "Show a pair of live pages. Click either pane to focus it. Option-click a link to send it across.",
  group: "Workspaces",
  opensAs: "none",
  uses: ["pages"],
  keys: { "cmd+opt+s": sdk.pages.workspace("SplitView") },
  handles: {
    "split.pair"(aria, { pages }, _, pair) {
      if (!Array.isArray(pair) || pair.length !== 2 || pair[0] === pair[1] ||
          !pair.every(id => pages.all.some(p => !p.internal && p.id === id))) return;
      aria.set("pair", pair);
      aria.pages.focus(pair[0]);
      aria.pages.workspace("SplitView", true);
    },
  },
  on: {
    workspaceChanged(aria, _, local, event) {
      if (local.pair && event && typeof event === "object" && "name" in event &&
          event.name !== "SplitView") aria.set("pair", null);
    },
    pageFocused(aria, _, local, event) {
      if (Array.isArray(local.pair) && event && typeof event === "object" && "pageId" in event &&
          !local.pair.includes(event.pageId)) aria.set("pair", null);
    },
  },
  workspace({ all, focused }, local) {
    const index = all.findIndex(p => p.id === focused);
    if (index < 0 || all.length < 2) return;
    // Keep both pages in the same place when focus crosses the divider.
    const visible = all.filter(p => p.visible);
    const start = Math.min(index, all.length - 2);
    const requested = Array.isArray(local.pair) && local.pair.includes(focused)
      ? local.pair.map(id => all.find(p => p.id === id)).filter(Boolean) : [];
    const pair = requested.length === 2 ? requested
      : visible.length === 2 && visible.some(p => p.focused) ? visible : all.slice(start, start + 2);
    return {
      panes: pair.map((p, i) => ({ id: p.id, x: i / 2, y: 0, width: 0.5, height: 1 })),
      links: { opt: "adjacent" },
    };
  },
});
