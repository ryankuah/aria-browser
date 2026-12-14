// @ts-check
/// <reference path="../aria.d.ts" />

export default defineComponent({
  name: "VisitList",
  title: "Recent visits",
  icon: "clock",
  group: "History",
  opensAs: "none",
  uses: ["history", "pages"],
  provides: {
    kinds: { visit: "Visit" },
    fields: { title: "text", message: "text", badge: "text", favicon: "image" },
    samples: { visit: { title: "Reading", message: "example.org", badge: "12:40", favicon: "" } },
  },
  onOpen: sdk.history.refresh(500),
  items: (_props, { history }) => history.visits.map(visit => ({
    id: visit.id, kind: "visit", title: visit.title, url: visit.url, message: visit.displayUrl,
    favicon: visit.favicon, badge: visit.time, help: visit.title + "\n" + visit.url,
    menu: [{ id: "open", label: "Open in New Tab" }, { id: "here", label: "Open in Current Tab" },
      { id: "copy", label: "Copy Link" }],
  })),
  select(aria, _state, _local, item) {
    const url = String(item.url);
    if (item.action === "copy") aria.copy(url);
    else if (item.action === "here") aria.navigate(url);
    else aria.pages.open(url);
  },
});
