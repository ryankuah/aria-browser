// @ts-check
/// <reference path="../../Browser/Resources/PanelDefaults/aria.d.ts" />

// A second provider that orders spaces by most recent use. Copy to the profile Addons directory.

/** @typedef {{id:string, name:string, pages:string[]}} Space */
/** @typedef {{all:Space[],current:string|null}} SpacesState */

/** @param {unknown} input */
function nameOf(input) {
  if (typeof input !== "string" || !input.trim()) throw Error("Enter a space name.");
  return input.trim().slice(0, 80);
}

/** @param {SpacesState} state @param {string} id */
function find(state, id) {
  const item = state.all.find(space => space.id === id);
  if (!item) throw Error("This space no longer exists.");
  return item;
}

export default defineAddon({
  name: "RecentSpaces",
  title: "Recent spaces",
  version: "1.0.0",
  icon: "square.grid.2x2",
  provides: { spaces: "1.1.0" },
  contracts: {
    spaces: {
      schema: "page-spaces/1",
      initial: { all: [], current: null },
      actions: ["create", "rename", "switch", "addPage", "removePage", "remove"],
      events: ["created", "renamed", "switched", "membership", "removed"],
      hooks: ["create", "rename"],
      contributions: ["templates"],
      metadata: true,
    },
  },
  setup({ kernel }) {
    return { spaces: {
      /** @param {SpacesState} state */
      adopt(state) {
        return (state.current === null || state.all.some(s => s.id === state.current)) &&
          state.all.every(s => typeof s.id === "string" && typeof s.name === "string" && Array.isArray(s.pages));
      },
      create({ name }, { state }) {
        const id = kernel.uuid();
        state.all.unshift({ id, name: nameOf(name), pages: [] });
        state.current = id;
        return { state, event: "created" };
      },
      rename({ id, name }, { state }) {
        find(state, id).name = nameOf(name);
        return { state, event: "renamed" };
      },
      switch(id, { state }) {
        const chosen = find(state, id);
        state.all = [chosen, ...state.all.filter(s => s.id !== id)];
        state.current = id;
        return { state, event: "switched" };
      },
      addPage({ id, page }, { state }) {
        const space = find(state, id);
        if (typeof page !== "string" || !page || page.length > 128) throw Error("Invalid page ID.");
        if (!space.pages.includes(page)) space.pages.push(page);
        return { state, event: "membership" };
      },
      removePage({ id, page }, { state }) {
        const space = find(state, id);
        space.pages = space.pages.filter(value => value !== page);
        return { state, event: "membership" };
      },
      remove(id, { state }) {
        find(state, id);
        state.all = state.all.filter(s => s.id !== id);
        if (state.current === id) state.current = state.all[0]?.id ?? null;
        return { state, event: "removed" };
      },
    } };
  },
});
