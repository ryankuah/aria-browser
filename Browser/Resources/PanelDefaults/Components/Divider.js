// @ts-check
/// <reference path="../aria.d.ts" />

// A subtle line to separate sections inside a panel.

export default defineComponent({
  name: "Divider",
  group: "Generic",
  icon: "minus",
  summary: "A subtle line to separate sections inside a panel.",
  instanced: true,
  width: 240,
  height: 8,
  props: {
    direction: prop.choice(["horizontal", "vertical"], "horizontal", { label: "Direction" }),
    opacity: prop.number(0.14, { min: 0.04, max: 0.5, step: 0.02, label: "Opacity" }),
  },
  presets: [
    {
      title: "Vertical divider",
      icon: "line.diagonal",
      group: "Generic",
      width: 8,
      height: 24,
      props: { direction: "vertical" },
    },
  ],
  render: (props) => {
    const opacity = Math.max(0.04, Math.min(0.5, Number(props.opacity ?? 0.14)));
    const bg = `primary/${opacity.toFixed(2)}`;
    if (props.direction === "vertical") {
      return row([spacer(), column([], { width: 1, grow: true, background: bg }), spacer()], { grow: true });
    }
    return column([spacer(), row([], { height: 1, grow: true, background: bg }), spacer()], { grow: true });
  },
});
