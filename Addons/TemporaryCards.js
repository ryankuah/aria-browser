// @ts-check
/// <reference path="../aria.d.ts" />

export default defineComponent({
  name: "TemporaryCards",
  title: "Temporary page cards",
  icon: "clock.badge.xmark",
  group: "Session",
  opensAs: "none",
  uses: ["pages"],
  contributes: "activity@1",
  provides: {
    kinds: { temporary: "Temporary page" },
    fields: { title: "text", message: "text", icon: "symbol" },
    samples: { temporary: { title: "Temporary · Example", message: "Include in session", icon: "clock.badge.xmark" } },
  },
  templates: {
    temporary: { id: "row", type: "Item", item: { kind: "temporary", height: 46, cornerRadius: 8 }, children: [
      { id: "title", type: "ItemTitle", layout: { left: 8, right: 8, top: 5, height: 18 } },
      { id: "text", type: "ItemMessage", layout: { left: 8, right: 8, top: 25, height: 15 } },
    ] },
  },
  items(_props, { pages }) {
    return pages.all.filter(p => pages.channels["temporary@1"]?.[p.id]).map(p => ({
      id: p.id, kind: "temporary", title: "Temporary · " + p.title,
      message: "Include in session and recently closed", icon: "clock.badge.xmark",
    }));
  },
  select(aria, _state, _local, item) { aria.run("temporary.keep", item.id); },
});
