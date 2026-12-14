// @ts-check
/// <reference path="../aria.d.ts" />

// This toolbar and rail can host a different page list without changing the shell.
export default defineComponent({
  name: "WorkbenchShell",
  title: "Workbench",
  icon: "sidebar.right",
  group: "Window layouts",
  opensAs: "none",
  shell: {
    id: "workbench",
    features: { pages: ["main"], tabs: ["ordinary"], suggestions: ["matches"] },
    rules: [
      { with: ["stacks"], remove: ["ordinary"] },
      { without: ["tabs", "stacks", "activity"], remove: ["rail"], layout: { main: { right: 0 } } },
    ],
    root: [
      { id: "main", type: "WebPages", slot: "page.overlays", layout: { top: 44, left: 0, right: 254, bottom: 0 } },
      { id: "toolbar", type: "Panel", layout: { left: 0, right: 0, top: 0, height: 40 },
        panel: { title: "Toolbar", alwaysShowing: true, flow: "horizontal", spacing: 5, background: "glass", cornerRadius: 10 },
        children: [
          { id: "back", type: "Button", layout: { width: 32 }, props: { action: "back" } },
          { id: "forward", type: "Button", layout: { width: 32 }, props: { action: "forward" } },
          { id: "reload", type: "Button", layout: { width: 32 }, props: { action: "reload" } },
          { id: "address", type: "Field", props: { content: "address", style: "bar", linked: "list:Suggestions", showIcon: true } },
          { id: "new", type: "Button", layout: { width: 32 }, props: { action: "newPage" } },
          { id: "settings", type: "Button", layout: { width: 32 }, props: { action: "settings" } },
        ] },
      { id: "rail", type: "Panel", slot: "navigation.pages", layout: { top: 44, right: 0, bottom: 0, width: 248 },
        panel: { title: "Pages", alwaysShowing: true, flow: "vertical", spacing: 6, background: "glass", cornerRadius: 10 },
        children: [
          { id: "ordinary", type: "ItemList", list: { source: "component", provider: "PageTabs", limit: 500 } },
        ] },
      { id: "matches", type: "Panel", layout: { top: 42, left: 110, right: 76, height: 280 },
        panel: { title: "Results", alwaysShowing: false, animation: "none", background: "none" },
        children: [
          { id: "results", type: "ItemList", layout: { top: 0, left: 0, right: 0, bottom: 0 },
            list: { source: "component", provider: "Suggestions", limit: 8, spacing: 2, padding: 4, background: "glass" } },
        ] },
    ],
  },
});
