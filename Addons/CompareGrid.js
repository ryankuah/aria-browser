// @ts-check
/// <reference path="../aria.d.ts" />

export default defineComponent({
  name: "CompareGrid",
  title: "Comparison grid",
  icon: "square.grid.2x2",
  summary: "Compare up to four live pages in page order.",
  group: "Workspaces",
  opensAs: "none",
  uses: ["pages"],
  keys: { "cmd+opt+g": sdk.pages.workspace("CompareGrid") },
  workspace({ all, focused }) {
    const index = all.findIndex(p => p.id === focused);
    if (index < 0 || all.length === 1) return;
    const start = Math.min(Math.floor(index / 4) * 4, Math.max(0, all.length - 4));
    const visible = all.filter(p => p.visible);
    const group = visible.length === Math.min(4, all.length) && visible.some(p => p.focused)
      ? visible : all.slice(start, start + 4);
    const height = group.length < 3 ? 1 : 0.5;
    return { panes: group.map((page, i) => ({
      id: page.id, x: i % 2 / 2, y: i > 1 ? 0.5 : 0,
      width: i === 2 && group.length === 3 ? 1 : 0.5, height,
    })) };
  },
});
