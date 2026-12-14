// @ts-check
/// <reference path="../aria.d.ts" />

export default defineComponent({
  name: "PageCanvas",
  title: "Page canvas",
  icon: "rectangle.3.group",
  summary: "Arrange six live pages by dragging their titles. Toggle the focused page full size with ⌥⌘Z.",
  group: "Workspaces",
  opensAs: "none",
  uses: ["pages"],
  keys: {
    "cmd+opt+b": sdk.pages.workspace("PageCanvas"),
    "cmd+opt+z": (aria, { pages }, local) => {
      if (pages.workspace === "PageCanvas") aria.set("zoom", !local.zoom);
    },
  },
  workspace({ all, focused, metadata }, local) {
    const index = all.findIndex(p => p.id === focused);
    if (index < 0 || local.zoom) return;
    const start = Math.floor(index / 6) * 6;
    const group = all.slice(start, start + 6);
    const columns = group.length <= 2 ? 2 : 3;
    const width = 1 / columns - 0.018, height = 0.47;
    return {
      panes: group.map((page, i) => {
        const pos = metadata[page.id];
        const custom = pos && typeof pos === "object" && "x" in pos && "y" in pos;
        const x = custom ? Number(pos.x) : (i % columns) / columns + 0.009;
        const y = custom ? Number(pos.y) : Math.floor(i / columns) / 2 + 0.015;
        return { id: page.id, width, height, movable: true,
          x: Math.max(0, Math.min(1 - width, x)), y: Math.max(0, Math.min(1 - height, y)) };
      }),
      links: { opt: "background" },
    };
  },
  on: {
    paneMoved(aria, _state, _local, event) {
      if (event && typeof event === "object" && "id" in event) {
        aria.pages.metadata(String(event.id), { x: event.x, y: event.y });
      }
    },
    workspaceChanged: (aria) => aria.set("zoom", false),
  },
});
