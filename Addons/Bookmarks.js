// @ts-check
/// <reference path="../aria.d.ts" />

// Bookmarks service add-on (`bookmarks@1`).
//
// Depends ONLY on the `storage@1` document store contract—no SQLite assumptions.
// Swapping Storage.js for Supabase, Convex, or any custom `storage@1` provider
// keeps Bookmarks working unchanged.

export default defineAddon({
  name: "Bookmarks",
  version: "1.0.0",
  title: "Bookmarks Service",
  icon: "bookmark",
  summary: "Stores and orders bookmarks via the storage@1 document store contract.",
  provides: {
    bookmarks: "1.0.0",
  },
  requires: {
    storage: "^1",
  },
  permissions: [],

  async setup({ deps, kernel }) {
    const storage = deps.storage;

    await storage.ensureCollection("bookmarks", {
      keyPath: "id",
      indexes: [{ name: "position_idx", fields: ["position"] }],
      textFields: ["title", "url"],
    });

    const bookmarks = {
      async list() {
        const res = await storage.query("bookmarks", {
          orderBy: [{ field: "position", dir: "asc" }],
          limit: 2000,
        });
        return res.items.map((item) => ({
          id: String(item.id),
          position: Number(item.position ?? 0),
          title: String(item.title || item.url || ""),
          url: String(item.url || ""),
        }));
      },

      /** @param {{ id?: string, position?: number, title: string, url: string }} bookmark */
      async save(bookmark) {
        if (!bookmark || !bookmark.url) {
          throw new Error("save requires a bookmark with a url.");
        }
        const saved = await storage.put("bookmarks", {
          id: bookmark.id ? String(bookmark.id) : kernel.uuid(),
          position: Number(bookmark.position ?? 0),
          title: String(bookmark.title || bookmark.url),
          url: String(bookmark.url),
        });
        kernel.events.emit("bookmarks.changed", { action: "save", id: saved.id });
        return saved;
      },

      /** @param {{ id: string, remaining?: Array<{ id: string, position: number, title: string, url: string }> }} payload */
      async remove(payload) {
        const id = typeof payload === "string" ? payload : String(payload?.id ?? "");
        if (!id) return false;
        const deleted = await storage.delete("bookmarks", id);
        if (payload && typeof payload === "object" && Array.isArray(payload.remaining) && payload.remaining.length > 0) {
          await storage.putMany("bookmarks", payload.remaining);
        }
        kernel.events.emit("bookmarks.changed", { action: "remove", id });
        return deleted;
      },
    };

    return { bookmarks };
  },
});
