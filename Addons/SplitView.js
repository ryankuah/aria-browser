// @ts-check
/// <reference path="../aria.d.ts" />

export default defineComponent({
  name: "SplitView",
  title: "Split view",
  icon: "rectangle.split.2x1",
  summary: "Show a pair of live pages. Click either pane to focus it. Option-click a link to send it across.",
  group: "Workspaces",
  opensAs: "none",
  uses: ["pages"],
  keys: { "cmd+opt+s": sdk.pages.workspace("SplitView") },
  workspace({ all, focused }) {
    const index = all.findIndex(p => p.id === focused);
    if (index < 0 || all.length < 2) return;
    // Keep both pages in the same place when focus crosses the divider.
    const visible = all.filter(p => p.visible);
    const start = Math.min(index, all.length - 2);
    const pair = visible.length === 2 && visible.some(p => p.focused) ? visible : all.slice(start, start + 2);
    return {
      panes: pair.map((p, i) => ({ id: p.id, x: i / 2, y: 0, width: 0.5, height: 1 })),
      links: { opt: "adjacent" },
    };
  },
});
