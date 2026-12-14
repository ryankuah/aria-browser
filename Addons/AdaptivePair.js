// @ts-check
/// <reference path="../aria.d.ts" />

// Works on any set of children. The editable starter panel supplies two page hosts.
export default defineComponent({
  name: "AdaptivePair",
  title: "Adaptive panes",
  group: "Workspaces",
  icon: "rectangle.split.2x1",
  opensAs: "none",
  blueprint: {
    id: "pair", type: "Panel", layout: { width: 760, height: 480 },
    panel: { title: "Adaptive panes", layoutProvider: "AdaptivePair", alwaysShowing: true, flow: "split", spacing: 6 },
    children: [
      { id: "first", type: "WebView", props: { binding: "auto" } },
      { id: "second", type: "WebView", props: { binding: "auto" } },
    ],
  },
  arrange(children, _props, _state, _local, area) {
    const across = area.width >= area.height;
    const count = children.length;
    const span = Math.max(area.width, area.height, 1);
    const gap = Math.min(area.spacing / span, 0.25 / Math.max(count, 1));
    const available = 1 - gap * (count - 1);
    const first = count <= 1 ? 1 : available * area.splitRatio;
    const rest = (available - first) / Math.max(count - 1, 1);
    return children.map(({ id }, i) => {
      const offset = i ? first + gap + (i - 1) * (rest + gap) : 0;
      const size = i ? rest : first;
      return across ? { id, x: offset, y: 0, width: size, height: 1 }
        : { id, x: 0, y: offset, width: 1, height: size };
    });
  },
});
