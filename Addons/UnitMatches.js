// @ts-check
/// <reference path="../aria.d.ts" />

/** @type {Record<string, [string, number]>} */
const units = {
  mm: ["length", 0.001], cm: ["length", 0.01], m: ["length", 1], km: ["length", 1000],
  in: ["length", 0.0254], ft: ["length", 0.3048], yd: ["length", 0.9144], mi: ["length", 1609.344],
  g: ["mass", 1], kg: ["mass", 1000], lb: ["mass", 453.59237], oz: ["mass", 28.349523125],
  s: ["time", 1], min: ["time", 60], h: ["time", 3600], d: ["time", 86400],
};

export default defineComponent({
  name: "UnitMatches",
  title: "Unit conversion",
  group: "Navigation",
  icon: "ruler",
  opensAs: "none",
  uses: ["address"],
  contributes: "omnibox@1",
  provides: {
    inputs: { query: "address" },
    kinds: { unit: "Unit conversion" },
    fields: { title: "text", message: "text", icon: "symbol" },
    samples: { unit: { title: "3.048 m", message: "10 ft to m", icon: "ruler" } },
  },
  items(_props, _state, input) {
    const q = (input.query ?? "").trim().toLowerCase();
    const match = /^(-?(?:\d+(?:\.\d*)?|\.\d+))\s*°?([a-z]+)\s+(?:to|in)\s+°?([a-z]+)$/.exec(q);
    if (!match) return [];
    const [, raw, from, to] = match;
    const number = Number(raw);
    const a = units[from], b = units[to];
    let result;
    if (from === "c" && to === "f") result = number * 1.8 + 32;
    else if (from === "f" && to === "c") result = (number - 32) / 1.8;
    else if (Array.isArray(a) && Array.isArray(b) && a[0] === b[0]) result = number * a[1] / b[1];
    else return [];
    if (!Number.isFinite(result)) return [];
    return [{ id: "converted", kind: "unit", title: Number(result.toPrecision(10)) + " " + to,
      message: q + "   ·   ↩ Copy", icon: "ruler", score: 300 }];
  },
  select(aria, state, _local, item) {
    aria.copy(String(item.title));
    if (state.address.editing) aria.address.end();
  },
});
