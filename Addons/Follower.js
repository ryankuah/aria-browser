// @ts-check
/// <reference path="../aria.d.ts" />

export default defineComponent({
  name: "Follower",
  title: "Link follower",
  icon: "arrow.right.square",
  summary: "Keep results on the left. Follow their links in the right pane without leaving the results.",
  group: "Workspaces",
  opensAs: "none",
  uses: ["pages"],
  keys: { "cmd+opt+f": sdk.pages.workspace("Follower") },
  workspace({ all, focused, metadata }) {
    // Only navigate a page opened as a child of the source. Never overwrite an unrelated tab.
    const current = all.find(p => p.id === focused);
    if (!current) return;
    const saved = metadata[current.id];
    const source = all.find(p => p.id === saved) ?? current;
    const target = all.find(p => p.parentId === source.id && metadata[p.id] === source.id);
    if (!target) {
      return { panes: [{ id: current.id, x: 0, y: 0, width: 1, height: 1 }], links: { click: "background" } };
    }
    return {
      panes: [
        { id: source.id, x: 0, y: 0, width: 0.4, height: 1 },
        { id: target.id, x: 0.4, y: 0, width: 0.6, height: 1 },
      ],
      links: { click: "adjacent" }, adjacent: target.id,
    };
  },
  on: {
    pageCreated(aria, { pages }, _local, event) {
      if (pages.workspace !== "Follower" || !event || typeof event !== "object" || !("id" in event)) return;
      const page = pages.all.find(p => p.id === event.id);
      // A background link from the follower stays an ordinary page. A target
      // whose original source has closed is free to become a source again.
      const parent = page?.parentId;
      if (parent && pages.focused === parent &&
          !pages.all.some(p => p.id === pages.metadata[parent]) &&
          !pages.all.some(p => pages.metadata[p.id] === parent)) {
        aria.pages.metadata(page.id, parent);
      }
    },
  },
});
