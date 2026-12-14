// @ts-check
/// <reference path="../aria.d.ts" />

export default defineComponent({
  name: "SoundCards",
  title: "Playing audio",
  icon: "speaker.wave.2",
  group: "Notifications",
  opensAs: "none",
  uses: ["pages"],
  contributes: "activity@1",
  provides: {
    kinds: { sound: "Audio controls" },
    fields: { title: "text", icon: "symbol" },
    parts: ["ItemActions"],
    samples: { sound: { title: "Music", icon: "speaker.wave.2", actions: [{ id: "mute", label: "Mute" }] } },
  },
  templates: {
    sound: { id: "sound", type: "Item", item: { kind: "sound", height: 38, cornerRadius: 8 }, children: [
      { id: "status", type: "ItemIcon", layout: { left: 4, width: 20, height: 20 } },
      { id: "title", type: "ItemTitle", layout: { left: 28, right: 78, height: 18 } },
      { id: "button", type: "ItemActions", layout: { right: 4, width: 72, height: 26 } },
    ] },
  },
  items: (_props, { pages }) => pages.all.filter(p => p.isAudible || p.isMuted).map(p => ({
    id: p.id, kind: "sound", title: p.title, icon: p.isMuted ? "speaker.slash" : "speaker.wave.2",
    actions: [{ id: "mute", label: p.isMuted ? "Unmute" : "Mute" }],
  })),
  select(aria, _state, _local, item) {
    if (item.action === "mute") aria.pages.mute(item.id);
    else aria.pages.focus(item.id);
  },
});
