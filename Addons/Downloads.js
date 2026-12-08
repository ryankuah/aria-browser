// @ts-check
/// <reference path="../aria.d.ts" />

// Downloads history & crash-recovery service add-on (`downloads@1`).
// Depends only on `storage@1`.

export default defineAddon({
  name: "Downloads",
  version: "1.0.0",
  title: "Downloads Service",
  icon: "arrow.down.circle",
  summary: "Stores download history and recovers interrupted transfers via storage@1.",
  provides: {
    downloads: "1.0.0",
  },
  requires: {
    storage: "^1",
  },
  permissions: [],

  async setup({ deps, kernel }) {
    const storage = deps.storage;

    await storage.ensureCollection("downloads", {
      keyPath: "id",
      indexes: [{ name: "started_at_idx", fields: ["startedAt"] }],
      textFields: ["suggestedFilename", "sourceUrl"],
    });

    let didRunRecovery = false;

    const downloads = {
      /**
       * Lists recent downloads, newest first. Optionally marks stale in-progress items
       * as interrupted on first load after launch.
       * @param {{ limit?: number, liveIds?: string[], recoverInterrupted?: boolean }} [options]
       */
      async list(options = {}) {
        const limit = Math.max(1, Math.min(Number(options?.limit ?? 50), 500));
        const res = await storage.query("downloads", {
          orderBy: [{ field: "startedAt", dir: "desc" }],
          limit,
        });
        let items = res.items;

        if (options?.recoverInterrupted && !didRunRecovery) {
          didRunRecovery = true;
          const liveSet = new Set(Array.isArray(options.liveIds) ? options.liveIds.map(String) : []);
          const now = kernel.now();
          const recovered = [];
          items = items.map((item) => {
            if (item.status === "inProgress" && !liveSet.has(String(item.id))) {
              const updated = {
                ...item,
                status: "failed",
                finishedAt: item.finishedAt ?? now,
                errorMessage: item.errorMessage || "Download was interrupted before it finished.",
              };
              recovered.push(updated);
              return updated;
            }
            return item;
          });
          if (recovered.length > 0) {
            await storage.putMany("downloads", recovered);
          }
        }
        return items;
      },

      /** @param {Record<string, any>} item */
      async save(item) {
        if (!item || !item.id) throw new Error("save requires a download with an id.");
        const saved = await storage.put("downloads", item);
        kernel.events.emit("downloads.changed", { id: saved.id, status: saved.status });
        return saved;
      },

      /** @param {string} id */
      async remove(id) {
        const deleted = await storage.delete("downloads", String(id));
        if (deleted) kernel.events.emit("downloads.changed", { action: "remove", id: String(id) });
        return deleted;
      },

      async clear() {
        const count = await storage.clear("downloads");
        kernel.events.emit("downloads.changed", { action: "clear", count });
        return count;
      },
    };

    return { downloads };
  },
});
