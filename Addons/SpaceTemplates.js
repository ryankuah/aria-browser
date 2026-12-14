// @ts-check
/// <reference path="../aria.d.ts" />

// This extension only needs the public interface. The same hook works with
// any selected provider. A callback can also read the target through deps.
export default defineAddon({
  name: "SpaceTemplates",
  title: "Space templates",
  version: "1.0.0",
  requires: { spaces: "^1" },
  extends: { spaces: { hooks: ["create", "rename"], contributions: ["templates"] } },
  setup({ deps }) {
    const tidy = value => ({ ...value, name: String(value.name || "").trim().replace(/\s+/g, " ") });
    return { spaces: {
      create: tidy,
      rename: tidy,
      async templates() {
        const { all } = await deps.spaces.state();
        return ["Research", "Work", "Personal"].filter(label => !all.some(s => s.name === label));
      },
    } };
  },
});
