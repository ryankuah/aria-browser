// @ts-check
/// <reference path="../aria.d.ts" />

// A text field for entering an address or searching inside the active page.
// An address field can link to a list or component (such as "list:suggestions") so typing
// opens it and ↑, ↓, Tab and Return steer it.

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
  summary: "A text field for an address bar or Find in Page.",
  instanced: true,
  uses: ["address", "page"],
  width: 280,
  height: 32,
  props: {
    content: prop.choice(["address", "find"], "address", { label: "For" }),
    linked: prop.text("", { label: "Opens while typing (like list:suggestions)" }),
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
      props: { content: "address", linked: "list:suggestions", style: "bar", size: 13, showIcon: true },
    },
    {
      title: "Address prompt",
      icon: "magnifyingglass",
      group: "Navigation",
      width: 500,
      height: 46,
      summary: "A larger address field for a centered panel.",
      props: { content: "address", linked: "list:suggestions", style: "prominent", size: 18, showIcon: true },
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
          onSubmit: (aria, current) => {
            if (current.address.selected >= 0) aria.address.key("submit");
            else aria.address.submit();
          },
          onKey: {
            up: sdk.address.key("up"),
            down: sdk.address.key("down"),
            tab: sdk.address.key("tab"),
            escape: sdk.address.end(),
          },
        }),
      ],
      frame
    );
  },
});
