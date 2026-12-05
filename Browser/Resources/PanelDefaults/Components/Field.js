// @ts-check
/// <reference path="../aria.d.ts" />

// A text field for the address, Find in Page, or a named input that list providers read.
// A field can link to a list (such as "list:Suggestions") so typing opens it and ↑, ↓, Tab and
// Return steer it: the arrows move through its rows and Return picks the one they're on.

const securityColor = {
  secure: "green",
  local: "blue",
  insecure: "orange",
  certificateError: "orange",
  none: "secondary",
};

export default defineComponent({
  name: "Field",
  group: "Generic",
  icon: "character.textbox",
  summary: "A text field for an address bar, Find in Page, or an input a list reads.",
  instanced: true,
  uses: ["address", "page", "inputs"],
  roles: {
    address: { prop: "content", equals: "address" },
    find: { prop: "content", equals: "find" },
    input: { prop: "content", equals: "input" },
  },
  preview: [
    { when: { prop: "content", equals: "find" }, kind: "find", state: { page: { find: { query: "", matched: null, focus: 0 } } } },
  ],
  width: 280,
  height: 32,
  props: {
    content: prop.choice(["address", "find", "input"], "address", { label: "For" }),
    input: prop.text("", { label: "Input name (when For is input)" }),
    linked: prop.text("", { label: "List it steers (like list:Suggestions)" }),
    placeholder: prop.text("", { label: "Placeholder (empty uses default)" }),
    style: prop.choice(["bar", "prominent", "plain"], "bar", { label: "Style" }),
    size: prop.number(13, { min: 11, max: 24, step: 1, label: "Text size" }),
    showIcon: prop.toggle(true, { label: "Show icon" }),
  },
  onClose: (aria, _state, _local, _event, props) => {
    if (props.content === "find") aria.page.clearFind();
    if (props.content === "address") aria.address.end();
  },
  presets: [
    {
      title: "Address field",
      icon: "magnifyingglass",
      group: "Navigation",
      width: 460,
      height: 32,
      summary: "Type an address or search. Typing opens the panel around a Suggestions list.",
      props: { content: "address", linked: "list:Suggestions", style: "bar", size: 13, showIcon: true },
    },
    {
      title: "Address prompt",
      icon: "magnifyingglass",
      group: "Navigation",
      width: 500,
      height: 46,
      summary: "A larger address field for a centered panel.",
      props: { content: "address", linked: "list:Suggestions", style: "prominent", size: 18, showIcon: true },
    },
    {
      title: "Find field",
      icon: "text.magnifyingglass",
      group: "Find & zoom",
      width: 200,
      height: 30,
      summary: "Search text on the active page. Return finds next; ⇧Return finds previous.",
      props: { content: "find", style: "plain", size: 13, showIcon: true },
    },
  ],
  render: (props, state) => {
    const content = String(props.content ?? "address");
    const style = String(props.style ?? "bar");
    const size = Number(props.size ?? 13);
    const showIcon = props.showIcon !== false;
    const linked = String(props.linked ?? "");
    // ↑ and ↓ move through the linked list's rows; Tab goes to the list's provider.
    /** @type {Record<string, Action>} */
    const steering = linked
      ? { up: sdk.lists.move(linked, -1), down: sdk.lists.move(linked, 1), tab: sdk.lists.key(linked, "tab") }
      : {};

    /** @type {StackOptions} */
    const frame =
      style === "bar"
        ? {
            spacing: 8,
            padding: [10, 6],
            grow: true,
            cornerRadius: 8,
            background: "primary/0.06",
            border: content === "address" && state.address.editing ? "accent/0.65" : "secondary/0.22",
          }
        : style === "prominent"
          ? { spacing: 10, padding: [14, 10], grow: true }
          : { spacing: 6, padding: [6, 6], grow: true };

    if (content === "find") {
      return row(
        [
          showIcon ? icon("magnifyingglass", { size: 12, color: "secondary" }) : null,
          textField({
            text: state.page.find.query,
            focusKey: state.page.find.focus,
            placeholder: String(props.placeholder || "") || "Find in page",
            size,
            autofocus: true,
            selectAll: true,
            grow: true,
            onChange: sdk.page.find(),
            onSubmit: sdk.page.findNext(),
            onKey: {
              "shift+enter": sdk.page.findPrevious(),
              escape: sdk.components.close(),
            },
          }),
        ],
        frame
      );
    }

    if (content === "input") {
      const name = String(props.input ?? "");
      return row(
        [
          showIcon ? icon("magnifyingglass", { size: 12, color: "secondary" }) : null,
          textField({
            text: String(state.inputs[name] ?? ""),
            placeholder: String(props.placeholder || "") || "Type to search",
            size,
            selectAll: true,
            grow: true,
            onChange: sdk.inputs.set(name),
            onBlur: sdk.inputs.blur(name),
            onSubmit: sdk.lists.choose(linked),
            onKey: { ...steering, escape: sdk.inputs.set(name, "") },
          }),
        ],
        frame
      );
    }

    const editing = state.address.editing;
    const security = state.page.security;
    const warn = security === "insecure" || security === "certificateError";
    const leadingIcon = !showIcon
      ? null
      : editing || !state.url
        ? icon("magnifyingglass", { size: Math.max(12, Math.round(size * 0.78)), color: "secondary" })
        : icon(state.page.securityIcon, {
            size: 12,
            color: warn ? securityColor[security] : "secondary",
            help: state.page.securityLabel,
          });

    return row(
      [
        leadingIcon,
        textField({
          text: editing ? state.address.text : state.url,
          focusKey: state.address.focus,
          placeholder: String(props.placeholder || "") || "Search or enter website",
          size,
          autofocus: editing,
          selectAll: true,
          grow: true,
          onFocus: (aria, current) => {
            if (!current.address.editing) aria.address.edit();
          },
          onBlur: sdk.address.blur(),
          onChange: sdk.address.type(),
          // Return picks the row the arrow keys are on, else opens what's typed.
          onSubmit: linked ? sdk.lists.choose(linked, "submitAddress") : sdk.address.submit(),
          onKey: { ...steering, escape: sdk.address.end() },
        }),
      ],
      frame
    );
  },
});
