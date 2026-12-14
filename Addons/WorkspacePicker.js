// @ts-check
/// <reference path="../aria.d.ts" />

export default defineComponent({
  name: "WorkspacePicker",
  title: "Page layouts",
  group: "Workspaces",
  icon: "rectangle.3.group",
  opensAs: "overlay",
  uses: ["pages"],
  activate: [shortcut("cmd+opt+k")],
  width: 320, height: 324, background: "glass", border: "outline", cornerRadius: 14,
  render(_props, { pages }) {
    const options = [{ name: "", title: "Single page", icon: "rectangle" }, ...(pages.workspaces ?? [])];
    return column([
      row([text("Page layouts", { weight: "semibold", grow: true }),
        button({ icon: "xmark", help: "Close", action: sdk.components.close() })], { padding: [14, 10] }),
      divider(),
      scroll(options.map(option => row([
        icon(option.icon, { width: 22, color: "accent" }),
        text(option.title, { grow: true }),
        (pages.workspace ?? "") === option.name ? icon("checkmark", { color: "accent" }) : null,
      ], {
        padding: [10, 10], spacing: 10, hoverBackground: "primary/0.08",
        action: (aria) => { aria.pages.workspace(option.name, true); aria.close(); },
      })), { grow: true, spacing: 2, padding: 6, indicators: true }),
    ], { spacing: 0 });
  },
});
