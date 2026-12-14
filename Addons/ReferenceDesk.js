// @ts-check
/// <reference path="../aria.d.ts" />

/** @param {PagesState} pages */
function activeReference({ all, metadata }) {
  const web = all.filter(p => !p.internal);
  return web.find(p => metadata[p.id]) ?? web[web.length - 1];
}

// Entering from the workspace picker has no shortcut payload. Persist the
// initial choice before a newly opened page can change the fallback.
/** @type {ActionFunction} */
const keepReference = (aria, { pages }) => {
  if (pages.workspace !== "ReferenceDesk") return;
  const reference = activeReference(pages);
  if (reference && !pages.metadata[reference.id]) aria.pages.metadata(reference.id, true);
};

// Keep a reference on the right while navigating freely on the left.
// The saved page ID follows the page across workspace changes and restarts.
export default defineComponent({
  name: "ReferenceDesk",
  title: "Reference desk",
  group: "Workspaces",
  icon: "pin.square",
  summary: "Press ⌥⌘A to keep this page beside every other page. Press it on the reference again to release it.",
  opensAs: "none",
  uses: ["pages"],
  publishes: "reference@1",
  props: { width: prop.number(38, { label: "Reference width (%)", min: 20, max: 70, step: 1 }) },
  keys: {
    "cmd+opt+a"(aria, { pages }) {
      const current = pages.all.find(p => p.focused && !p.internal);
      if (!current) return;
      const release = pages.workspace === "ReferenceDesk" && activeReference(pages)?.id === current.id;
      for (const id of Object.keys(pages.metadata)) aria.pages.metadata(id, null);
      if (!release) aria.pages.metadata(current.id, true);
      aria.pages.workspace(release ? null : "ReferenceDesk", true);
    },
  },
  on: { workspaceChanged: keepReference, pageClosed: keepReference, pageCreated: keepReference },
  workspace(pages, _local, props) {
    const { all, focused } = pages;
    const current = all.find(p => p.id === focused);
    if (!current) return;
    const reference = activeReference(pages);
    const other = current !== reference ? current :
      all.find(p => p.visible && p !== reference) ?? all.find(p => p !== reference);
    if (!other) return;
    const width = Math.max(0.2, Math.min(0.7, (props.width ?? 38) / 100));
    return {
      panes: [
        { id: other.id, x: 0, y: 0, width: 1 - width, height: 1 },
        { id: reference.id, x: 1 - width, y: 0, width, height: 1 },
      ],
      // From the reference, Option-click sends a link left. From the left it stays in that page.
      adjacent: other.id,
      links: { opt: "adjacent" },
    };
  },
});
