// @ts-check
/// <reference path="../aria.d.ts" />

export default defineComponent({
  name: "DuplicateCards",
  title: "Duplicate pages",
  icon: "square.on.square",
  group: "Notifications",
  opensAs: "none",
  uses: ["pages"],
  contributes: "activity@1",
  provides: {
    kinds: { duplicate: "Duplicate page" },
    fields: { title: "text", message: "text", icon: "symbol" },
    samples: { duplicate: { title: "3 copies · example.org", message: "Go to another copy", icon: "square.on.square" } },
  },
  templates: {
    duplicate: { id: "copy", type: "Item", item: { kind: "duplicate", height: 46, cornerRadius: 8 }, children: [
      { id: "title", type: "ItemTitle", layout: { left: 8, right: 8, top: 5, height: 18 } },
      { id: "text", type: "ItemMessage", layout: { left: 8, right: 8, top: 25, height: 15 } },
    ] },
  },
  items(_props, { pages }) {
    /** @type {Map<string, BrowserPage[]>} */
    const copies = new Map();
    for (const page of pages.all) {
      if (!/^https?:\/\//i.test(page.url)) continue;
      if (!copies.has(page.url)) copies.set(page.url, []);
      copies.get(page.url).push(page);
    }
    return [...copies.values()].filter(group => group.length > 1).map(group => {
      const next = group[(group.findIndex(p => p.focused) + 1) % group.length];
      return { id: group[0].id, kind: "duplicate", target: next.id, icon: "square.on.square",
        title: group.length + " copies · " + (next.host || next.title), message: "Go to " + next.title };
    });
  },
  select: (aria, _state, _local, item) => aria.pages.focus(String(item.target)),
});
