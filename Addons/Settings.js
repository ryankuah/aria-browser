// @ts-check
/// <reference path="../aria.d.ts" />

// Browser preferences & site media-permissions service add-on (`settings@1`).
// Depends only on `storage@1`.

export default defineAddon({
  name: "Settings",
  version: "1.0.0",
  title: "Settings Service",
  icon: "gearshape",
  summary: "Stores browser preferences and per-origin camera/microphone permissions via storage@1.",
  provides: {
    settings: "1.0.0",
  },
  requires: {
    storage: "^1",
  },
  permissions: [],

  async setup({ deps, kernel }) {
    const storage = deps.storage;

    await storage.ensureCollection("settings", { keyPath: "key" });
    await storage.ensureCollection("media_permissions", {
      keyPath: "id",
      indexes: [{ name: "origin_idx", fields: ["origin"] }],
    });

    const settings = {
      async getAll() {
        const res = await storage.query("settings", { limit: 2000 });
        /** @type {Record<string, string>} */
        const map = {};
        for (const doc of res.items) {
          const key = String(doc.key ?? doc.id ?? "");
          if (key) map[key] = String(doc.value ?? "");
        }
        return map;
      },

      /** @param {string} key */
      async get(key) {
        const doc = await storage.get("settings", String(key));
        return doc ? String(doc.value ?? "") : null;
      },

      /** @param {{ key: string, value: string }} payload */
      async set(payload) {
        const key = String(payload?.key ?? "");
        if (!key) throw new Error("settings.set requires a key.");
        const value = String(payload?.value ?? "");
        await storage.put("settings", { id: key, key, value });
        kernel.events.emit("settings.changed", { key, value });
        return { key, value };
      },

      async getMediaPermissions() {
        const res = await storage.query("media_permissions", { limit: 5000 });
        return res.items.map((doc) => ({
          origin: String(doc.origin ?? ""),
          deviceKind: String(doc.deviceKind ?? ""),
          isAllowed: Boolean(doc.isAllowed),
        }));
      },

      /** @param {{ origin: string, deviceKind: string, isAllowed: boolean }} payload */
      async setMediaPermission(payload) {
        const origin = String(payload?.origin ?? "");
        const deviceKind = String(payload?.deviceKind ?? "");
        const isAllowed = Boolean(payload?.isAllowed);
        if (!origin || !deviceKind) throw new Error("setMediaPermission requires origin and deviceKind.");
        const saved = await storage.put("media_permissions", {
          id: origin + "|" + deviceKind,
          origin,
          deviceKind,
          isAllowed,
        });
        kernel.events.emit("settings.mediaPermissionChanged", { origin, deviceKind, isAllowed });
        return saved;
      },
    };

    return { settings };
  },
});
