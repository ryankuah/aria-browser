// @ts-check
/// <reference path="../aria.d.ts" />

export default defineComponent({
  name: "Session",
  title: "Restore open pages",
  group: "Session",
  icon: "clock.arrow.circlepath",
  opensAs: "none",
  uses: ["session", "pages"],
  hooks: [
    { hook: "session.capture", value: "allow" },
    { hook: "session.restore", value: "allow" },
    { hook: "session.focus", value: "saved" },
    { hook: "page.remember", value: "allow" },
  ],
  handles: {
    reopenPage(aria, state) {
      const last = state.session.recent[0];
      if (last) aria.pages.restore(last.id);
    },
  },
});
