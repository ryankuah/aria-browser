// @ts-check
/// <reference path="../aria.d.ts" />

// Error overlay shown whenever the active page fails to load.
// Edit or replace this file to customize error pages, diagnostics, or recovery actions.

export default defineComponent({
  name: "PageFailure",
  title: "Page error",
  icon: "exclamationmark.triangle",
  summary: "Shown when a web page cannot be reached or fails to load.",
  opensAs: "overlay",
  scope: "webview",
  alwaysOpen: false,
  uses: ["page"],
  activate: [when((state) => state.page.failed)],
  width: 480,
  scrim: "none",
  align: "center",
  transition: "fade",
  background: "glass",
  cornerRadius: 18,
  border: "outline",
  local: { showDetails: false },
  render: (props, state, local) => {
    const failure = state.page.failure;
    if (!failure) return null;

    const showDetails = Boolean(local.showDetails);
    const summaryText = failure.message || "Check your internet connection or try reloading the page.";
    const detailText = failure.detail || "";

    return column([
      row([
        layers([icon(failure.isCertificateError ? "lock.trianglebadge.exclamationmark" : "wifi.exclamationmark", { size: 22, color: "orange" })], {
          align: "center",
          width: 44,
          height: 44,
          cornerRadius: 12,
          background: "orange/0.14",
        }),
        column([
          text(failure.title || "This Page Couldn’t Be Loaded", { size: 17, weight: "semibold", lineLimit: 2 }),
          failure.url
            ? text(failure.url, { size: 11, color: "secondary", lineLimit: 1, truncate: "middle" })
            : null,
        ], { spacing: 3, grow: true }),
      ], { spacing: 12, align: "center" }),

      text(summaryText, {
        size: 13,
        color: "secondary",
        lineLimit: 4,
      }),

      row([
        button({
          label: "Try Again",
          icon: "arrow.clockwise",
          weight: "semibold",
          color: "white",
          background: "accent",
          hoverBackground: "accent/0.86",
          cornerRadius: 9,
          padding: [14, 7],
          action: sdk.page.retry(),
        }),
        state.canGoBack
          ? button({
              label: "Go Back",
              icon: "chevron.left",
              background: "primary/0.08",
              hoverBackground: "primary/0.14",
              cornerRadius: 9,
              padding: [12, 7],
              action: sdk.page.back(),
            })
          : null,
        failure.url
          ? button({
              label: "Copy URL",
              icon: "doc.on.doc",
              background: "primary/0.08",
              hoverBackground: "primary/0.14",
              cornerRadius: 9,
              padding: [12, 7],
              action: sdk.clipboard.copy(failure.url),
            })
          : null,
        spacer(),
        detailText
          ? button({
              label: showDetails ? "Hide Details" : "Details",
              color: "secondary",
              hoverBackground: "primary/0.08",
              cornerRadius: 8,
              padding: [8, 5],
              action: set("showDetails", !showDetails),
            })
          : null,
      ], { spacing: 8, align: "center" }),

      showDetails && detailText
        ? column([
            text(detailText, {
              size: 11,
              color: "secondary",
              monospaced: true,
              lineLimit: 4,
            }),
          ], {
            padding: [10, 8],
            background: "primary/0.06",
            border: "primary/0.08",
            cornerRadius: 8,
          })
        : null,
    ], { spacing: 14, padding: [22, 20] });
  },
});
