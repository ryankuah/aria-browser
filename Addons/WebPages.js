// @ts-check
/// <reference path="../aria.d.ts" />

// A shell supplies bounds. This package supplies the editable page host, its
// overlay area, default insertion policy and focused-page shortcuts.
export default defineComponent({
  name: "WebPages",
  title: "Web page",
  icon: "globe",
  group: "Web Pages",
  opensAs: "none",
  uses: ["pages", "page"],
  blueprint: { id: "surface", type: "WebView", slot: "page.overlays", children: [] },
  hooks: [
    { hook: "page.insert", value: "afterSource" },
    { hook: "page.afterClose", value: "previous" },
  ],
  priority: -10,
  keys: {
    "cmd+t": run("newPage"), "cmd+w": run("closePage"),
    "cmd+l": run("editAddress"), "cmd+r": run("reload"),
    "cmd+[": run("back"), "cmd+]": run("forward"),
    "cmd+f": run("find"), "cmd+g": run("findNext"), "cmd+shift+g": run("findPrevious"),
    "cmd+=": run("zoomIn"), "cmd+shift+plus": run("zoomIn"),
    "cmd+-": run("zoomOut"), "cmd+0": run("resetZoom"),
  },
});
