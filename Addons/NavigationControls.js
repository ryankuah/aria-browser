// @ts-check
/// <reference path="../aria.d.ts" />
export default defineComponent({
  name: "NavigationControls",
  title: "Navigation controls",
  icon: "arrow.left.arrow.right",
  opensAs: "none",
  blueprint: {
    id: "controls", type: "Panel", layout: { width: 208, height: 36 },
    panel: { title: "Navigation", flow: "horizontal", spacing: 4, alwaysShowing: true },
    children: [
      { id: "back", type: "Button", layout: { width: 32 }, props: { action: "back" } },
      { id: "forward", type: "Button", layout: { width: 32 }, props: { action: "forward" } },
      { id: "reload", type: "Button", layout: { width: 32 }, props: { action: "reload" } },
      { id: "address", type: "Button", layout: { width: 32 }, props: { action: "editAddress" } },
      { id: "new", type: "Button", layout: { width: 32 }, props: { action: "newPage" } },
    ],
  },
});
