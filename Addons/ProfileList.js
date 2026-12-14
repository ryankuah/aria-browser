// @ts-check
/// <reference path="../aria.d.ts" />

export default defineComponent({
  name: "ProfileList",
  title: "Profiles",
  icon: "person.crop.circle",
  group: "Profiles",
  opensAs: "none",
  uses: ["profiles"],
  provides: {
    kinds: { profile: "Profile" },
    fields: { title: "text", icon: "symbol" },
    samples: { profile: { title: "Personal", icon: "person.crop.circle", active: true } },
  },
  items: (_props, { profiles }) => profiles.items.map(profile => ({
    id: profile.id, kind: "profile", title: profile.name, icon: profile.icon || "person.crop.circle",
    active: profile.id === profiles.activeId,
  })),
  select: (aria, _state, _local, item) => aria.run("switchProfile", item.id),
});
