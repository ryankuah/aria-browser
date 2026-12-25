// @ts-check
/// <reference path="../aria.d.ts" />

/** @type {ActionFunction} */
const reopen = (aria, state) => {
  const last = state.session.recent[0];
  if (last) aria.pages.restore(last.id);
};

export default defineComponent({
  name: "Session",
  title: "Reopen closed pages",
  version: "1.1.0",
  group: "Session",
  icon: "clock.arrow.circlepath",
  opensAs: "none",
  uses: ["session", "pages"],
  hooks: [
    { hook: "page.remember", value: "allow" },
  ],
  keys: { "cmd+shift+t": reopen },
  handles: { reopenPage: reopen },
});
