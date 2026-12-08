// @ts-check
/// <reference path="../aria.d.ts" />

// Browsing history service add-on (`history@1`).
//
// Depends ONLY on the `storage@1` document store contract—no SQLite assumptions.
// Swapping Storage.js for Supabase, Convex, or any custom `storage@1` provider
// keeps History working unchanged.

export default defineAddon({
  name: "History",
  version: "1.0.0",
  title: "History Service",
  icon: "clock",
  summary: "Records page visits, builds browsing journeys, and searches history via storage@1.",
  provides: {
    history: "1.0.0",
  },
  requires: {
    storage: "^1",
  },
  permissions: [],

  async setup({ deps, kernel }) {
    const storage = deps.storage;

    await storage.ensureCollection("history_visits", {
      keyPath: "id",
      indexes: [
        { name: "visited_at_idx", fields: ["visitedAt"] },
        { name: "journey_idx", fields: ["journeyId", "visitedAt"] },
        { name: "tab_journey_idx", fields: ["tabId", "journeyId", "visitedAt"] },
      ],
      textFields: ["title", "url", "origin"],
    });

    await storage.ensureCollection("favicons", {
      keyPath: "origin",
      indexes: [{ name: "origin_idx", fields: ["origin"], unique: true }],
    });

    /**
     * Resolves the parent visit within the same journey, matching native journey-tree semantics.
     * @param {number | string | null | undefined} parentVisitId
     * @param {string | null | undefined} tabId
     * @param {string | null | undefined} journeyId
     */
    async function resolveParentVisitId(parentVisitId, tabId, journeyId) {
      if (!journeyId) return null;

      if (parentVisitId != null) {
        const candidate = await storage.query("history_visits", {
          where: { id: Number.isFinite(Number(parentVisitId)) ? Number(parentVisitId) : String(parentVisitId), journeyId },
          limit: 1,
        });
        if (candidate.items.length > 0) {
          return candidate.items[0].numericId ?? candidate.items[0].id;
        }
      }

      if (!tabId) return null;
      const latest = await storage.query("history_visits", {
        where: { tabId, journeyId },
        orderBy: [
          { field: "visitedAt", dir: "desc" },
          { field: "id", dir: "desc" },
        ],
        limit: 1,
      });
      if (latest.items.length > 0) {
        return latest.items[0].numericId ?? latest.items[0].id;
      }
      return null;
    }

    /** @param {Set<string>} origins */
    async function loadFavicons(origins) {
      /** @type {Record<string, string>} */
      const faviconsByOrigin = {};
      const list = Array.from(origins);
      const chunkSize = 200;
      for (let i = 0; i < list.length; i += chunkSize) {
        const chunk = list.slice(i, i + chunkSize);
        const res = await storage.query("favicons", {
          where: { origin: { in: chunk } },
          limit: chunk.length,
        });
        for (const doc of res.items) {
          if (doc.origin && typeof doc.imageData === "string" && doc.imageData.length > 0) {
            faviconsByOrigin[String(doc.origin)] = doc.imageData;
          }
        }
      }
      return faviconsByOrigin;
    }

    const history = {
      /**
       * Records a single page visit and returns its assigned id.
       * @param {{ url: string, title?: string, tabId?: string | null, journeyId?: string | null, parentVisitId?: number | string | null, origin?: string | null }} input
       */
      async recordVisit(input) {
        if (!input || !input.url) {
          throw new Error("recordVisit requires a url.");
        }
        const resolvedParent = await resolveParentVisitId(input.parentVisitId, input.tabId, input.journeyId);
        const saved = await storage.put("history_visits", {
          url: String(input.url),
          title: String(input.title || input.url),
          tabId: input.tabId ?? null,
          visitedAt: kernel.now(),
          origin: input.origin ?? null,
          journeyId: input.journeyId ?? null,
          parentVisitId: resolvedParent,
        });
        kernel.events.emit("history.visitRecorded", {
          id: String(saved.id),
          url: saved.url,
          title: saved.title,
        });
        return {
          id: String(saved.id),
          numericId: saved.numericId ?? (Number.isFinite(Number(saved.id)) ? Number(saved.id) : undefined),
        };
      },

      /**
       * Loads recent history visits, journey tree nodes, and favicons by origin.
       * @param {{ limit?: number }} [options]
       */
      async loadSnapshot(options = {}) {
        const limit = Math.max(1, Math.min(Number(options?.limit ?? 500), 2000));
        /** @type {Set<string>} */
        const origins = new Set();

        const recentRes = await storage.query("history_visits", {
          orderBy: [
            { field: "visitedAt", dir: "desc" },
            { field: "id", dir: "desc" },
          ],
          limit,
        });

        const visits = recentRes.items.map((row) => {
          if (row.origin) origins.add(String(row.origin));
          return {
            id: row.numericId ?? row.id,
            title: String(row.title || row.url),
            url: String(row.url),
            visitedAt: Number(row.visitedAt ?? 0),
          };
        });

        // Build recent journey window via pure storage@1 queries.
        const scanWindow = Math.max(limit * 4, 2000);
        const nodeCap = Math.max(limit * 4, 2000);
        const windowRes = await storage.query("history_visits", {
          where: { journeyId: { notNull: true } },
          orderBy: [
            { field: "visitedAt", dir: "desc" },
            { field: "id", dir: "desc" },
          ],
          limit: scanWindow,
        });

        /** @type {Map<string, number>} */
        const latestByJourney = new Map();
        for (const row of windowRes.items) {
          if (!row.journeyId) continue;
          const jid = String(row.journeyId);
          const ts = Number(row.visitedAt ?? 0);
          const prev = latestByJourney.get(jid);
          if (prev === undefined || ts > prev) {
            latestByJourney.set(jid, ts);
          }
        }

        const topJourneys = Array.from(latestByJourney.entries())
          .sort((a, b) => b[1] - a[1])
          .slice(0, limit);
        const topJourneyIds = topJourneys.map(([id]) => id);

        /** @type {Array<{ id: any, journeyId: string, parentId: any, title: string, url: string, visitedAt: number }>} */
        let treeNodes = [];
        if (topJourneyIds.length > 0) {
          const allNodes = [];
          const chunkSize = 200;
          for (let i = 0; i < topJourneyIds.length; i += chunkSize) {
            const chunk = topJourneyIds.slice(i, i + chunkSize);
            const nodeRes = await storage.query("history_visits", {
              where: { journeyId: { in: chunk } },
              orderBy: [{ field: "visitedAt", dir: "asc" }],
              limit: nodeCap,
            });
            allNodes.push(...nodeRes.items);
          }

          allNodes.sort((a, b) => {
            const la = latestByJourney.get(String(a.journeyId)) ?? 0;
            const lb = latestByJourney.get(String(b.journeyId)) ?? 0;
            if (la !== lb) return lb - la;
            return Number(a.visitedAt ?? 0) - Number(b.visitedAt ?? 0);
          });

          treeNodes = allNodes.slice(0, nodeCap).map((row) => {
            if (row.origin) origins.add(String(row.origin));
            return {
              id: row.numericId ?? row.id,
              journeyId: String(row.journeyId),
              parentId: row.parentVisitId ?? null,
              title: String(row.title || row.url),
              url: String(row.url),
              visitedAt: Number(row.visitedAt ?? 0),
            };
          });
        }

        const faviconsByOrigin = await loadFavicons(origins);
        return { visits, treeNodes, faviconsByOrigin };
      },

      /**
       * Searches history visits by title, URL, or origin.
       * @param {{ query: string, limit?: number }} options
       */
      async search(options) {
        const q = String(options?.query ?? "").trim();
        const limit = Math.max(1, Math.min(Number(options?.limit ?? 100), 1000));
        const res = await storage.query("history_visits", {
          search: q || undefined,
          orderBy: [
            { field: "visitedAt", dir: "desc" },
            { field: "id", dir: "desc" },
          ],
          limit,
        });
        return {
          visits: res.items.map((row) => ({
            id: row.numericId ?? row.id,
            title: String(row.title || row.url),
            url: String(row.url),
            visitedAt: Number(row.visitedAt ?? 0),
          })),
        };
      },

      /** @param {string | number} id */
      async deleteVisit(id) {
        const deleted = await storage.delete("history_visits", String(id));
        if (deleted) kernel.events.emit("history.changed", { action: "delete", id: String(id) });
        return deleted;
      },

      async clear() {
        const count = await storage.clear("history_visits");
        kernel.events.emit("history.changed", { action: "clear", count });
        return count;
      },
    };

    return { history };
  },
});
