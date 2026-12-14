// @ts-check
/// <reference path="../aria.d.ts" />
export default defineComponent({
  name: "DownloadShelf",
  title: "Downloads",
  group: "Downloads",
  opensAs: "none",
  icon: "arrow.down.circle",
  uses: ["downloads"],
  handles: { downloads: toggle("list:DownloadShelf") },
  provides: {
    title: "Download queue",
    kinds: { download: "Download" },
    fields: { title: "text", message: "text", icon: "symbol" },
    parts: ["ItemActions", "ItemProgress"],
    style: "card", timeline: true,
    samples: { download: { title: "Report.pdf", icon: "arrow.down.circle", message: "500 KB of 1 MB", progress: 0.5,
      actions: [{ id: "cancel", label: "Cancel" }] } },
  },
  templates: {
    download: { id: "row", type: "Item", item: {"height":50,"kind":"download","background":"none","border":"none","cornerRadius":8}, children: [
      {"id":"icon","type":"ItemIcon","layout":{"left":6,"top":12,"width":22,"height":22}},
      {"id":"title","type":"ItemTitle","layout":{"left":36,"top":8,"right":104,"height":16}},
      {"id":"message","type":"ItemMessage","layout":{"left":36,"top":26,"right":104,"height":14}},
      {"id":"progress","type":"ItemProgress","layout":{"left":36,"right":8,"bottom":5,"height":4}},
      {"id":"actions","type":"ItemActions","layout":{"top":12,"right":6,"width":96,"height":22}},
    ] },
  },
  items: (_, state) => state.downloads.map((d) => {
    const complete = d.status === "finished";
    const pending = d.status === "downloading";
    const controls = d.canCancel ? [{ id: "cancel", label: "Cancel" }] : d.canRetry ? [{ id: "retry", label: "Retry" }] : [];
    return {
      id: d.id, kind: "download", downloadId: d.id, title: d.name, message: d.detail,
      status: complete ? "success" : pending ? "pending" : "failure",
      icon: complete ? "checkmark.circle.fill" : pending ? "arrow.down.circle" : "exclamationmark.triangle.fill",
      progress: pending ? d.progress : null, canRetry: d.canRetry, canCancel: d.canCancel, sourceUrl: d.source,
      actions: complete ? [{ id: "reveal", label: "Reveal" }, { id: "open", label: "Open", primary: true }] : controls,
      menu: [
        ...controls,
        { id: "open", label: "Open", enabled: complete },
        { id: "reveal", label: "Show in Finder", icon: "folder" },
        { divider: true },
        { id: "path", label: "Copy File Path" },
        { id: "source", label: "Copy Source URL", enabled: !!d.source },
      ],
    };
  }),
  select(aria, _state, _local, item) {
    switch (item.action) {
      case "reveal": return aria.downloads.reveal(item.id);
      case "cancel": return aria.downloads.cancel(item.id);
      case "retry": return aria.downloads.retry(item.id);
      case "path": return aria.downloads.copyPath(item.id);
      case "source": return aria.downloads.copySource(item.id);
      default: if (item.status === "success") aria.downloads.open(item.id);
    }
  },
});
