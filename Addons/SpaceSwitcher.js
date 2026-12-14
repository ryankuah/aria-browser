// @ts-check
/// <reference path="../aria.d.ts" />

/** @type {ActionFunction} */
const refresh = aria => {
  aria.services.request("spaces", "state", null, "spaces");
  aria.services.request("spaces", "contributions", "templates", "templates");
};

/** @param {string} method @param {JSONData} value */
const change = (method, value) => sdk.services.request("spaces", method, value, "spaces");

export default defineComponent({
  name: "SpaceSwitcher",
  title: "Space switcher",
  group: "Workspaces",
  icon: "square.grid.2x2",
  uses: ["pages"],
  services: { spaces: "^1" },
  opensAs: "overlay",
  activate: [shortcut("cmd+opt+x")],
  width: 420, height: 440, background: "glass", border: "outline", cornerRadius: 14,
  local: { draft: "" },
  onOpen: refresh,
  on: { serviceChanged: refresh },
  render(_props, { pages }, local) {
    const snapshot = local.spaces;
    const ready = snapshot && typeof snapshot === "object" && "all" in snapshot && Array.isArray(snapshot.all);
    const choices = ready && Array.isArray(snapshot.all) ? snapshot.all : [];
    const current = ready && "current" in snapshot ? choices.find(item => item.id === snapshot.current) : null;
    const draft = String(local.draft || "").trim();
    const templates = Array.isArray(local.templates) ? local.templates.flatMap(t =>
      t && typeof t === "object" && "value" in t && Array.isArray(t.value) ? t.value.filter(item => typeof item === "string") : []) : [];
    const web = pages.all.filter(p => !p.internal);
    const members = current ? web.filter(p => current.pages.includes(p.id)) : [];
    const focused = web.find(p => p.focused && !members.includes(p));
    return column([
      row([text("Spaces", { size: 16, weight: "semibold", grow: true }),
        button({ icon: "arrow.clockwise", action: refresh, help: "Refresh" }),
        button({ icon: "xmark", action: sdk.components.close(), help: "Close" })], { spacing: 10, padding: [14, 12] }),
      divider(),
      row([
        textField({
          bind: "draft", placeholder: "Space name", grow: true, autofocus: true,
          onKey: { escape: sdk.components.close() },
          onSubmit(aria, _state, _local, value) {
            if (typeof value === "string" && value.trim()) {
              aria.services.request("spaces", "create", { name: value }, "spaces");
              aria.set("draft", "");
            }
          },
        }),
        draft ? button({ label: "Create", action: change("create", { name: draft }) }) : null,
        current && draft ? button({ label: "Rename", action: change("rename", { id: current.id, name: draft }) }) : null,
      ], { padding: [14, 10], spacing: 8 }),
      templates.length ? row(templates.slice(0, 3).map(name => button({
        label: String(name), icon: "plus", action: change("create", { name }),
      })), { padding: [14, 6], spacing: 12 }) : null,
      scroll(choices.map(item => row([
        icon(item === current ? "checkmark.circle.fill" : "circle", { color: "accent" }),
        text(item.name, { lineLimit: 1, grow: true }),
      ], { spacing: 8, padding: [10, 7], cornerRadius: 7, hoverBackground: "primary/0.08",
        action: change("switch", item.id), menu: [{ label: "Remove space", destructive: true, action: change("remove", item.id) }],
      })), { padding: 6, height: 120, indicators: true }),
      divider(),
      current ? row([text(current.name, { weight: "semibold", grow: true, lineLimit: 1 }),
        focused ? button({ label: "Add current page", icon: "plus", action: change("addPage", { id: current.id, page: focused.id }) }) : null,
      ], { padding: [14, 10] }) : text(ready ? "Create a space to group pages." : "Spaces unavailable", { padding: 14, color: "secondary" }),
      scroll(members.map(page => row([
        text(page.title || page.url, { grow: true, lineLimit: 1, action: aria => { aria.pages.focus(page.id); aria.close(); } }),
        button({ icon: "minus.circle", help: "Remove from space", action: change("removePage", { id: current.id, page: page.id }) }),
      ], { spacing: 8, padding: [10, 7] })), { grow: true, padding: 6, indicators: true }),
    ]);
  },
});
