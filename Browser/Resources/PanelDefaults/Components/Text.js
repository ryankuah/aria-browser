// @ts-check
/// <reference path="../aria.d.ts" />

// A piece of text: either your own label, or a live browser value such as the
// zoom level, page title, current URL, find match status or active profile.

export default defineComponent({
  name: "Text",
  group: "Generic",
  icon: "textformat",
  summary: "Shows a label or a live browser value, like the zoom level, page title or profile.",
  instanced: true,
  uses: ["page", "downloads", "profiles"],
  preview: [
    { when: { prop: "content", equals: "zoom" }, kind: "zoom" },
  ],
  width: 140,
  height: 22,
  props: {
    content: prop.choice(
      ["text", "zoom", "find status", "title", "url", "host", "profile", "downloads"],
      "text",
      { label: "Shows" }
    ),
    text: prop.text("Label", { label: "Text (when Shows is Text)" }),
    icon: prop.text("", { label: "Leading icon (SF Symbol, optional)" }),
    size: prop.number(12, { min: 9, max: 32, step: 1, label: "Size" }),
    weight: prop.choice(["regular", "medium", "semibold", "bold"], "regular", { label: "Weight" }),
    color: prop.choice(["primary", "secondary", "tertiary", "accent"], "primary", { label: "Color" }),
    align: prop.choice(["left", "center", "right"], "left", { label: "Align" }),
    monospaced: prop.toggle(false, { label: "Monospaced" }),
  },
  presets: [
    {
      title: "Heading",
      icon: "textformat.size.larger",
      group: "Generic",
      width: 160,
      height: 22,
      props: { content: "text", text: "Section", size: 12, weight: "semibold" },
    },
    {
      title: "Caption",
      icon: "textformat.size.smaller",
      group: "Generic",
      width: 160,
      height: 18,
      props: { content: "text", text: "Label", size: 11, weight: "medium", color: "secondary" },
    },
    {
      title: "Page title",
      icon: "doc.text",
      group: "Navigation",
      width: 180,
      height: 22,
      props: { content: "title", size: 12, weight: "medium" },
    },
    {
      title: "Current URL",
      icon: "link",
      group: "Navigation",
      width: 220,
      height: 22,
      props: { content: "url", size: 12, color: "secondary" },
    },
    {
      title: "Zoom level",
      icon: "plus.magnifyingglass",
      group: "Find & zoom",
      width: 108,
      height: 32,
      summary: "Shows the current page zoom percentage.",
      props: { content: "zoom", icon: "magnifyingglass", size: 18, weight: "bold", align: "center", monospaced: true },
    },
    {
      title: "Match status",
      icon: "text.magnifyingglass",
      group: "Find & zoom",
      width: 64,
      height: 22,
      summary: "Shows when Find in Page found no match.",
      props: { content: "find status", size: 11, color: "secondary", align: "right" },
    },
    {
      title: "Active profile",
      icon: "person.circle",
      group: "Settings",
      width: 140,
      height: 20,
      props: { content: "profile", size: 11, weight: "medium", color: "secondary" },
    },
  ],
  render: (props, state) => {
    const content = String(props.content ?? "text");
    let value = "";
    switch (content) {
      case "zoom":
        value = state.page.zoomFlash ?? state.page.zoomText;
        break;
      case "find status":
        value = state.page.find.query && state.page.find.matched === false ? "No match" : "";
        break;
      case "title":
        value = state.title || "New Tab";
        break;
      case "url":
        value = state.url.replace(/^https?:\/\//, "").replace(/\/$/, "");
        break;
      case "host":
        value = state.host;
        break;
      case "profile":
        value = state.profiles.activeName;
        break;
      case "downloads":
        value = state.activeDownloadCount > 0
          ? `${state.activeDownloadCount} downloading`
          : `${state.downloads.length} downloads`;
        break;
      default:
        value = String(props.text ?? "");
        break;
    }

    const size = Number(props.size ?? 12);
    const weight = /** @type {"regular" | "medium" | "semibold" | "bold"} */ (String(props.weight ?? "regular"));
    const color = String(props.color ?? "primary");
    const align = String(props.align ?? "left");
    const iconName = String(props.icon ?? "").trim();
    const monospaced = Boolean(props.monospaced);

    const body = value
      ? [
          iconName ? icon(iconName, { size: Math.max(10, Math.round(size * 0.78)), color: "secondary" }) : null,
          text(value, {
            size,
            weight,
            color,
            monospaced,
            lineLimit: 1,
            truncate: content === "url" ? "middle" : "tail",
          }),
        ]
      : [];

    return row(
      [
        align === "center" || align === "right" ? spacer() : null,
        ...body,
        align === "center" || align === "left" ? spacer() : null,
      ],
      { spacing: 6, grow: true, align: "center" }
    );
  },
});
