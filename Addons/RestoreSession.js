// @ts-check
/// <reference path="../aria.d.ts" />

export default defineComponent({
  name: "RestoreSession",
  title: "Restore open pages",
  group: "Session",
  icon: "clock.arrow.circlepath",
  opensAs: "none",
  uses: ["session", "pages"],
  hooks: [
    { hook: "session.capture", value: "allow" },
    { hook: "session.restore", value: "allow" },
    { hook: "session.focus", value: "saved" },
  ],
});
