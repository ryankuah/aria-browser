// @ts-check
/// <reference path="../aria.d.ts" />
export default defineAddon({
  name: "NotesStore", version: "1.0.0", title: "Local notes", icon: "note.text",
  provides: { notebook: "1.0.0" },
  contracts: { notebook: {
    schema: "notebook/1", initial: { text: "", revision: 0 },
    actions: ["save", "append"], events: ["edited"], hooks: ["append"], metadata: true,
  } },
  setup() {
    return { notebook: {
      save(input, { state }) {
        if (input.revision !== state.revision || typeof input.text !== "string") throw Error("Reload the document first.");
        return { state: { text: input.text, revision: state.revision + 1 }, event: "edited" };
      },
      append(value, { state }) {
        if (typeof value !== "string" || !value.trim()) throw Error("Select a web page.");
        const text = state.text ? state.text + "\n" + value : value;
        return { state: { text, revision: state.revision + 1 }, event: "edited" };
      },
    } };
  },
});
