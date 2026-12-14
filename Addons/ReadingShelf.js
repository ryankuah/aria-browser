// @ts-check
/// <reference path="../aria.d.ts" />

export default defineComponent({
  name: "ReadingShelf",
  title: "Reading list",
  icon: "books.vertical",
  group: "Research",
  uses: ["pages"],
  services: { shelf: "^1" },
  opensAs: "overlay",
  activate: [shortcut("cmd+opt+r")],
  width: 420, height: 430, background: "glass", cornerRadius: 14, border: "outline",
  on: { serviceChanged: sdk.services.request("shelf", "state", null, "shelf") },
  onOpen: sdk.services.request("shelf", "state", null, "shelf"),
  render(_props, { pages }, local) {
    const current = pages.all.find(p => p.focused && /^https?:\/\//i.test(p.url));
    const data = local.shelf && typeof local.shelf === "object" && "entries" in local.shelf ? local.shelf.entries : null;
    const entries = Array.isArray(data) ? data : [];
    return column([
      row([
        text("Reading list", { weight: "semibold", grow: true }),
        current ? button({ label: "Save page", icon: "plus", action:
          sdk.services.request("shelf", "save", { url: current.url, title: current.title }, "shelf") }) : null,
        button({ icon: "arrow.clockwise", help: "Refresh", action: sdk.services.request("shelf", "state", null, "shelf") }),
        button({ icon: "xmark", help: "Close", action: sdk.components.close() }),
      ], { spacing: 6, padding: [12, 10] }),
      divider(),
      entries.length ? scroll(entries.map(item => row([
        column([
          text(item.title, { size: 13, lineLimit: 1 }),
          text(item.url, { size: 11, color: "secondary", lineLimit: 1, truncate: "middle" }),
        ], { grow: true, spacing: 2, help: item.url, action: (aria) => { aria.pages.open(item.url); aria.close(); } }),
        button({ icon: "minus.circle", help: "Remove from reading list",
          action: sdk.services.request("shelf", "remove", item.url, "shelf") }),
      ], { padding: 9, spacing: 8, hoverBackground: "primary/0.07" })),
        { spacing: 2, padding: 6, indicators: true, grow: true })
        : text(Array.isArray(data) ? "No saved pages" : "Reading list unavailable", { padding: 16, color: "secondary" }),
    ], { spacing: 0 });
  },
});
