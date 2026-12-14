// @ts-check
/// <reference path="../aria.d.ts" />
export default defineComponent({
  name: "LinkGestures",
  title: "Link shortcuts",
  icon: "link",
  group: "Navigation",
  opensAs: "none",
  uses: ["pages"],
  linkRules: { cmd: "background", "cmd+shift": "foreground" },
});
