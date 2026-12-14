// @ts-check
/// <reference path="../aria.d.ts" />

// A session choice, independent of cookies, history, and the active workspace.
export default defineComponent({
  name: "TemporaryPages",
  title: "Temporary pages",
  icon: "clock.badge.xmark",
  group: "Session",
  opensAs: "none",
  uses: ["pages", "session"],
  publishes: "temporary@1",
  priority: 10,
  hooks: [
    { hook: "session.capture", tag: "temporary@1", value: "skip" },
    { hook: "page.remember", tag: "temporary@1", value: "skip" },
  ],
  keys: {
    "cmd+opt+u"(aria, { pages }) {
      const page = pages.all.find(p => p.focused && !p.internal);
      if (!page) return;
      const release = !!pages.metadata[page.id];
      aria.pages.metadata(page.id, release ? null : true);
      aria.notices.show({
        id: "session-status", icon: "clock",
        title: release ? "Included in session" : "Temporary page",
        message: release ? page.title : "Excluded from session restore and recently closed. History is unchanged.",
      });
    },
  },
  handles: {
    "temporary.keep"(aria, { pages }, _local, pageId) {
      if (typeof pageId === "string" && pages.metadata[pageId]) aria.pages.metadata(pageId, null);
    },
  },
});
