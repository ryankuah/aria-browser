// @ts-check
/// <reference path="../aria.d.ts" />

// A second contribution area. Sensitive questions stay with the browser's prompt renderer.
/** @type {JSONData} */
const panel = {
  id: "activity", type: "Panel", layout: { width: 250, height: 192 },
  panel: { title: "Activity", alwaysShowing: true, flow: "vertical", spacing: 2, background: "glass" },
  children: [
    { id: "heading", type: "Text", layout: { height: 22 },
      props: { content: "text", text: "Activity", weight: "semibold", size: 12 } },
    { id: "cards", type: "ItemList",
      list: { source: "component", provider: "ActivityFeed", limit: 40, padding: 4, spacing: 4 } },
  ],
};

export default defineComponent({
  name: "ActivityFeed",
  title: "Activity",
  group: "Notifications",
  icon: "bell",
  opensAs: "none",
  uses: ["notices"],
  accepts: "activity@1",
  blueprint: panel,
  placements: [{ slot: "navigation.pages", node: panel, order: 50 }],
  provides: {
    title: "Activity cards",
    style: "card",
    kinds: { notice: "Add-on message", quiet: "Empty state" },
    fields: { title: "text", message: "text", icon: "symbol" },
    parts: ["ItemDismiss", "ItemActions"],
    samples: {
      notice: { title: "Saved", icon: "bookmark", message: "Reading list", dismissible: true },
      quiet: { title: "No recent activity", icon: "bell" },
    },
  },
  templates: {
    notice: { id: "message", type: "Item", item: { kind: "notice", height: 72, cornerRadius: 8 }, children: [
      { id: "title", type: "ItemTitle", layout: { left: 8, right: 27, top: 4, height: 17 } },
      { id: "text", type: "ItemMessage", layout: { left: 8, right: 8, top: 23, height: 15 } },
      { id: "dismiss", type: "ItemDismiss", layout: { right: 4, top: 4, width: 18, height: 18 } },
      { id: "actions", type: "ItemActions", layout: { left: 6, right: 6, bottom: 4, height: 24 } },
    ] },
    quiet: { id: "quiet", type: "Item", item: { kind: "quiet", height: 30 }, children: [
      { id: "text", type: "ItemMessage", layout: { left: 6, right: 6, height: 16 } },
    ] },
  },
  items(_props, state) {
    const notices = state.notices.filter(n => n.kind === "custom").map(n => ({
      id: n.id, kind: "notice", title: n.title, icon: n.icon, message: n.message,
      dismissible: true, actions: n.actions.map(a => ({ ...a, id: "button-" + a.id })),
    }));
    return [...notices, { id: "quiet", kind: "quiet", fallback: true, message: "No recent activity" }];
  },
  select(aria, _state, _local, item) {
    if (item.kind !== "notice") return;
    if (item.action === "dismiss") aria.notices.dismiss(item.id);
    if (item.action?.startsWith("button-")) aria.notices.respond(item.id, item.action.slice(7));
  },
});
