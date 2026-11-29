// @ts-check
/// <reference path="../aria.d.ts" />

// A segmented or stacked picker for browser settings: bezel style, search engine
// or profile switching.

/** @param {string} label @param {boolean} selected @param {Action} action @param {boolean} grow */
const segment = (label, selected, action, grow) =>
  button({
    label,
    active: selected,
    action,
    grow,
    background: selected ? "accent/0.28" : "primary/0.06",
    cornerRadius: 6,
  });

export default defineComponent({
  name: "Picker",
  group: "Generic",
  icon: "slider.horizontal.3",
  summary: "Pick one option for a browser setting, such as bezel style, search engine, or profile.",
  instanced: true,
  uses: ["settings", "profiles"],
  width: 256,
  height: 30,
  props: {
    content: prop.choice(["bezel style", "search engine", "profile"], "bezel style", { label: "Setting" }),
    direction: prop.choice(["row", "column"], "row", { label: "Layout" }),
  },
  presets: [
    {
      title: "Bezel style",
      icon: "macwindow",
      group: "Settings",
      width: 256,
      height: 30,
      props: { content: "bezel style", direction: "row" },
    },
    {
      title: "Search engine",
      icon: "magnifyingglass",
      group: "Settings",
      width: 256,
      height: 30,
      props: { content: "search engine", direction: "row" },
    },
    {
      title: "Profile",
      icon: "person.2",
      group: "Settings",
      width: 256,
      height: 30,
      props: { content: "profile", direction: "row" },
    },
  ],
  render: (props, state) => {
    const content = String(props.content ?? "bezel style");
    const isColumn = props.direction === "column";
    /** @type {{ label: string; selected: boolean; action: Action }[]} */
    let options = [];
    switch (content) {
      case "search engine":
        options = state.settings.searchEngines.map((engine) => ({
          label: engine.label,
          selected: engine.id === state.settings.searchEngine,
          action: sdk.settings.setSearchEngine(engine.id),
        }));
        break;
      case "profile":
        options = state.profiles.items.map((profile) => ({
          label: profile.name,
          selected: profile.isActive,
          action: sdk.profiles.switch(profile.id),
        }));
        break;
      default:
        options = state.settings.bezelStyles.map((style) => ({
          label: style.label,
          selected: style.id === state.settings.bezelStyle,
          action: sdk.settings.setBezelStyle(style.id),
        }));
        break;
    }

    const scrollable = options.length > 4;
    const buttons = options.map((opt) => segment(opt.label, opt.selected, opt.action, isColumn || !scrollable));

    if (isColumn) {
      return scrollable
        ? scroll(buttons, { spacing: 6, indicators: false })
        : column(buttons, { spacing: 6, grow: true });
    }
    return scrollable
      ? scroll(buttons, { direction: "row", spacing: 6, indicators: false })
      : row(buttons, { spacing: 6, grow: true });
  },
});
