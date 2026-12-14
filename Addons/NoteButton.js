// @ts-check
/// <reference path="../aria.d.ts" />
export default defineComponent({
  name: "NoteButton", title: "Clip page to notes", icon: "text.badge.plus",
  summary: "Append the focused page to the offline notebook.",
  instanced: true, width: 36, height: 30,
  props: { label: prop.text(""), includeTitle: prop.toggle(true) },
  uses: ["pages"], services: { notebook: "^1" },
  render({ label, includeTitle }, { pages }) {
    const page = pages.all.find(p => p.id === pages.focused && !p.internal);
    const text = page?.url && includeTitle ? page.title + " — " + page.url : page?.url;
    return button({ label, icon: "text.badge.plus", help: "Clip page to notes", enabled: Boolean(text),
      action: sdk.service("notebook").append(text || "") });
  },
});
