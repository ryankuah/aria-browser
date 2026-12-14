// @ts-check
/// <reference path="../aria.d.ts" />

export default defineComponent({
  name: "PageTree",
  title: "Page tree",
  icon: "list.bullet.indent",
  summary: "See which page opened each link. Filter by title or address and jump to a branch.",
  group: "Workspaces",
  uses: ["pages"],
  opensAs: "overlay",
  activate: [shortcut("cmd+opt+t")],
  width: 420, height: 460, background: "glass", cornerRadius: 14, border: "outline",
  render(_props, { pages }, local) {
    const query = String(local.query ?? "").trim().toLowerCase();
    const ids = new Set(pages.all.map(p => p.id));
    /** @type {Map<string, BrowserPage[]>} */
    const children = new Map();
    for (const p of pages.all) {
      const parent = ids.has(p.parentId) ? p.parentId : "";
      if (!children.has(parent)) children.set(parent, []);
      children.get(parent).push(p);
    }
    // Avoid recursion even for a very long chain of opened links.
    const todo = (children.get("") ?? []).map(p => ({ page: p, depth: 0 })).reverse();
    const rows = [];
    const seen = new Set();
    while (todo.length) {
      const { page, depth } = todo.pop();
      if (seen.has(page.id)) continue;
      seen.add(page.id);
      const branch = children.get(page.id) ?? [];
      for (let i = branch.length - 1; i >= 0; i--) todo.push({ page: branch[i], depth: depth + 1 });
      if (query && !(page.title + " " + page.url).toLowerCase().includes(query)) continue;
      rows.push(row([
        depth && !query ? icon("arrow.turn.down.right", { width: Math.min(depth, 6) * 16, size: 11, color: "secondary" }) : null,
        icon(page.focused ? "circle.fill" : page.visible ? "circle" : "doc", { size: 11, color: page.focused ? "accent" : "secondary" }),
        column([
          text(page.title || "New page", { size: 13, weight: page.focused ? "semibold" : "regular", lineLimit: 1 }),
          text(page.host || page.url, { size: 11, color: "secondary", lineLimit: 1 }),
        ], { spacing: 2, grow: true }),
      ], {
        spacing: 9, padding: [9, 7], help: page.url,
        background: page.focused ? "accent/0.12" : "none", hoverBackground: "primary/0.07",
        action: (aria) => { aria.pages.focus(page.id); aria.close(); },
        menu: [{ label: "Copy link", action: sdk.clipboard.copy(page.url), enabled: !!page.url },
          { label: "Close page", action: sdk.pages.close(page.id), destructive: true }],
      }));
    }
    return column([
      row([textField({ placeholder: "Find an open page", bind: "query", focusKey: 1, grow: true }),
        button({ icon: "xmark", help: "Close", action: sdk.components.close() })], { padding: [14, 10] }),
      divider(),
      scroll(rows.length ? rows : [text("No matching pages", { color: "secondary", padding: 12 })],
        { padding: 6, spacing: 2, grow: true, indicators: true }),
    ], { spacing: 0 });
  },
});
