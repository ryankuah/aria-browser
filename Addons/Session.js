// @ts-check
/// <reference path="../aria.d.ts" />

// Window session & tab snapshot persistence add-on (`session@1`).
// Depends only on `storage@1`—works with SQLite or any cloud document store.

/** @param {string | null | undefined} rawUrl */
function originKey(rawUrl) {
  if (!rawUrl) return null;
  try {
    const match = String(rawUrl).match(/^(https?):\/\/([^/?#:]+)(?::(\d+))?/i);
    if (!match) return null;
    const scheme = match[1].toLowerCase();
    const host = match[2].toLowerCase();
    const port = match[3] ? Number(match[3]) : null;
    const defaultPort = scheme === "https" ? 443 : 80;
    return port && port !== defaultPort ? `${scheme}://${host}:${port}` : `${scheme}://${host}`;
  } catch (_) {
    return null;
  }
}

export default defineAddon({
  name: "Session",
  version: "1.0.0",
  title: "Session Service",
  icon: "rectangle.stack",
  summary: "Saves and restores open window tabs and selected tab state via storage@1.",
  provides: {
    session: "1.0.0",
  },
  requires: {
    storage: "^1",
  },
  permissions: [],

  async setup({ deps, kernel }) {
    const storage = deps.storage;

    await storage.ensureCollection("sessions", { keyPath: "id" });
    await storage.ensureCollection("tabs", {
      keyPath: "id",
      indexes: [{ name: "session_pos_idx", fields: ["sessionId", "position"] }],
    });

    const session = {
      /** @param {{ sessionId?: string }} [options] */
      async load(options = {}) {
        const sessionId = String(options?.sessionId || "default");
        const meta = await storage.get("sessions", sessionId);
        const tabRes = await storage.query("tabs", {
          where: { sessionId },
          orderBy: [{ field: "position", dir: "asc" }],
          limit: 1000,
        });
        const tabs = tabRes.items;
        const selectedTabId = meta?.selectedTabId ?? null;
        if (!selectedTabId && tabs.length === 0) return null;

        /** @type {Set<string>} */
        const origins = new Set();
        for (const t of tabs) {
          const orig = originKey(t.url);
          if (orig) origins.add(orig);
        }
        /** @type {Record<string, string>} */
        const faviconsByOrigin = {};
        if (origins.size > 0) {
          const list = Array.from(origins);
          for (let i = 0; i < list.length; i += 200) {
            const chunk = list.slice(i, i + 200);
            const favRes = await storage.query("favicons", {
              where: { origin: { in: chunk } },
              limit: chunk.length,
            });
            for (const f of favRes.items) {
              if (f.origin && typeof f.imageData === "string") {
                faviconsByOrigin[String(f.origin)] = f.imageData;
              }
            }
          }
        }

        return {
          selectedTabId,
          tabs: tabs.map((t) => {
            const orig = originKey(t.url);
            return {
              id: String(t.id),
              position: Number(t.position ?? 0),
              title: String(t.title || "New Tab"),
              url: t.url ?? null,
              faviconBase64: orig ? (faviconsByOrigin[orig] ?? null) : null,
            };
          }),
        };
      },

      /** @param {{ sessionId?: string, selectedTabId?: string | null, tabs: Array<{ id: string, position: number, title: string, url?: string | null }> }} payload */
      async save(payload) {
        const sessionId = String(payload?.sessionId || "default");
        const selectedTabId = payload?.selectedTabId ?? null;
        const tabs = Array.isArray(payload?.tabs) ? payload.tabs : [];
        const now = kernel.now();

        await storage.put("sessions", { id: sessionId, selectedTabId, updatedAt: now });
        await storage.deleteWhere("tabs", { sessionId });
        if (tabs.length > 0) {
          await storage.putMany("tabs", tabs.map((t, idx) => ({
            id: String(t.id),
            sessionId,
            position: typeof t.position === "number" ? t.position : idx,
            title: String(t.title || "New Tab"),
            url: t.url ?? null,
            createdAt: now,
            updatedAt: now,
          })));
        }
        kernel.events.emit("session.saved", { sessionId, tabCount: tabs.length });
        return { sessionId, tabCount: tabs.length };
      },

      /** @param {{ sessionId: string }} payload */
      async remove(payload) {
        const sessionId = typeof payload === "string" ? payload : String(payload?.sessionId || "");
        if (!sessionId || sessionId === "default") return false;
        await storage.deleteWhere("tabs", { sessionId });
        return await storage.delete("sessions", sessionId);
      },

      /** @param {{ keepIds: string[] }} payload */
      async prune(payload) {
        const keep = new Set(Array.isArray(payload?.keepIds) ? payload.keepIds.map(String) : ["default"]);
        keep.add("default");
        const all = await storage.query("sessions", { limit: 1000 });
        let pruned = 0;
        for (const s of all.items) {
          const sid = String(s.id);
          if (!keep.has(sid)) {
            await storage.deleteWhere("tabs", { sessionId: sid });
            await storage.delete("sessions", sid);
            pruned += 1;
          }
        }
        return pruned;
      },
    };

    return { session };
  },
});
