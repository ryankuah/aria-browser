// @ts-check
/// <reference path="../aria.d.ts" />

export default defineComponent({
  name: "LinkPeek",
  title: "Link peek",
  icon: "macwindow.on.rectangle",
  summary: "Option-click a link to open it over its parent. Close the child or click the parent to return.",
  group: "Workspaces",
  opensAs: "none",
  uses: ["pages"],
  keys: { "cmd+opt+e": sdk.pages.workspace("LinkPeek") },
  workspace({ all, focused }) {
    const page = all.find(p => p.id === focused);
    if (!page) return;
    const parent = all.find(p => p.id === page.parentId);
    const base = { id: parent?.id ?? page.id, x: 0, y: 0, width: 1, height: 1 };
    return {
      panes: parent ? [base, { id: page.id, x: 0.16, y: 0.1, width: 0.68, height: 0.8 }] : [base],
      links: { opt: "foreground" },
    };
  },
});
