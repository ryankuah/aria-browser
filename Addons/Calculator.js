// @ts-check
/// <reference path="../aria.d.ts" />

// A small arithmetic grammar. The text typed into the address bar is never executed.
/** @param {string} input */
function calculate(input) {
  if (input.length > 160) return;
  const expression = input.trim().replace(/^=\s*/, "").replace(/×/g, "*").replace(/÷/g, "/");
  if (!/[\d.]\s*[%+*/-]|\)\s*[%+*/-]/.test(expression)) return;
  const tokens = expression.match(/\d+(?:\.\d*)?|\.\d+|\S/g) ?? [];
  let index = 0;

  function atom() {
    const token = tokens[index++];
    if (token === "-") return -atom();
    if (token === "+") return atom();
    let value;
    if (token === "(") {
      value = sum();
      if (tokens[index++] !== ")") return NaN;
    } else {
      if (!token || !/^[\d.]+$/.test(token)) return NaN;
      value = Number(token);
    }
    if (tokens[index] === "%") { index++; value /= 100; }
    return value;
  }
  function product() {
    let value = atom();
    while (tokens[index] === "*" || tokens[index] === "/") {
      const op = tokens[index++];
      const next = atom();
      value = op === "*" ? value * next : value / next;
    }
    return value;
  }
  function sum() {
    let value = product();
    while (tokens[index] === "+" || tokens[index] === "-") {
      const op = tokens[index++];
      const next = product();
      value = op === "+" ? value + next : value - next;
    }
    return value;
  }
  const result = sum();
  if (index !== tokens.length || !Number.isFinite(result)) return;
  return String(Number(result.toPrecision(14)));
}

export default defineComponent({
  name: "Calculator",
  title: "Calculator",
  icon: "function",
  group: "Navigation",
  opensAs: "none",
  uses: ["address"],
  contributes: "omnibox@1",
  provides: {
    inputs: { query: "address" },
    kinds: { result: "Calculator answer" },
    fields: { title: "text", message: "text", icon: "symbol" },
    samples: { result: { title: "42", message: "6 × 7", icon: "function" } },
  },
  templates: {
    result: { id: "answer", type: "Item", item: { kind: "result", height: 48, cornerRadius: 8 }, children: [
      { id: "symbol", type: "ItemIcon", layout: { left: 8, width: 30, height: 30 } },
      { id: "value", type: "ItemTitle", layout: { left: 48, right: 10, top: 5, height: 20 } },
      { id: "copy", type: "ItemMessage", layout: { left: 48, right: 10, top: 26, height: 16 } },
    ] },
  },
  items(_props, _state, { query = "" }) {
    const value = calculate(query);
    return value == null ? [] : [{ id: "calculation", kind: "result", score: 300, keys: ["tab"],
      title: value, message: query.trim() + "   ·   ↩ Copy    ⇥ Use result", icon: "function" }];
  },
  key(aria, state, _local, key, _props, _input, item) {
    if (state.address.editing && key === "tab" && item) aria.address.type(String(item.title));
  },
  select(aria, state, _local, item) {
    aria.copy(String(item.title));
    if (state.address.editing) aria.address.end();
  },
});
