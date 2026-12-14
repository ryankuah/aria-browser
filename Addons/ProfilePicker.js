// @ts-check
/// <reference path="../aria.d.ts" />

export default defineComponent({
  name: "ProfilePicker",
  title: "Switch profile",
  icon: "person.crop.circle",
  group: "Profiles",
  opensAs: "overlay",
  uses: ["profiles"],
  activate: [shortcut("cmd+opt+p")],
  width: 330, height: 308, background: "glass", border: "outline", cornerRadius: 14,
  render(_props, { profiles }) {
    return column([
      row([text("Switch profile", { weight: "semibold", grow: true }),
        button({ icon: "xmark", help: "Close", action: sdk.components.close() })], { padding: [14, 10] }),
      divider(),
      scroll(profiles.items.map(profile => row([
        icon(profile.icon || "person.circle", { size: 17, width: 22, color: "accent" }),
        text(profile.name, { lineLimit: 1, grow: true }),
        profile.isActive ? icon("checkmark", { color: "accent" }) : null,
      ], {
        padding: [10, 9], spacing: 9, hoverBackground: "primary/0.08",
        action: (aria) => { aria.close(); if (!profile.isActive) aria.profiles.switch(profile.id); },
      })), { grow: true, spacing: 2, padding: 6, indicators: true }),
      divider(),
      button({ label: "Manage profiles…", icon: "gearshape", padding: [12, 9],
        action: (aria) => { aria.close(); aria.profiles.open(); } }),
    ], { spacing: 0 });
  },
});
