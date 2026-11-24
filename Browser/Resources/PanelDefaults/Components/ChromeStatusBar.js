// @ts-check
/// <reference path="../aria.d.ts" />

// Chrome-style bottom-left status bubble shown while a page is loading or
// after a load failure. Clicks pass through so it never blocks the page.
export default defineComponent({
  name: "ChromeStatusBar",
  title: "Chrome status bar",
  icon: "info.circle",
  summary: "Floating bottom-left loading and error status bubble.",
  uses: ["page"],
  activate: [when((state) => state.hasPage && (state.isLoading || state.page.failed))],
  clickThrough: true,
  width: 280,
  height: 26,
  transition: "fade",
  background: "glass",
  cornerRadius: 7,
  border: "outline",
  render: (props, state) => {
    const target = state.host || state.url.replace(/^https?:\/\//, "") || "page";
    if (state.page.failed) {
      return row([
        icon("exclamationmark.triangle.fill", { size: 11, color: "orange" }),
        text(`Couldn’t load ${target}`, { size: 11, color: "secondary", lineLimit: 1, truncate: "middle", grow: true }),
      ], { spacing: 6, padding: [10, 4], grow: true });
    }
    return row([
      progress(null, { width: 28 }),
      text(`Waiting for ${target}…`, { size: 11, color: "secondary", lineLimit: 1, truncate: "middle", grow: true }),
    ], { spacing: 8, padding: [10, 4], grow: true });
  },
});
