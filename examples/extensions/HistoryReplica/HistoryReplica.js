// @ts-check
// Example destination only. Replace both the endpoint and host grant together.
// This replica deliberately includes only public article IDs and visit times.
const endpoint = "https://sync.example.invalid/history";
const allowed = /^https:\/\/research\.example\.invalid\/articles\/([a-z0-9-]{1,64})(?:[?#].*)?$/;
export default defineAddon({
  name: "HistoryReplica", version: "1.0.0", title: "Research history",
  permissions: ["read:browser.history", "net:sync.example.invalid:443"],
  requires: { "browser.history": "^1" },
  provides: { researchHistory: "1.0.0" },
  contracts: { researchHistory: {
    schema: "research-history/1", initial: { articles: [], revision: "" },
    actions: ["sync"], events: ["synced"],
  } },
  setup({ kernel, deps }) {
    return { researchHistory: {
      async sync(_payload, { caller }) {
        if (caller.origin !== "userAction" && caller.origin !== "userKey") throw Error("Use the sync control.");
        const { visits } = await deps["browser.history"].state();
        const additions = [];
        for (const visit of visits) {
          const match = allowed.exec(visit.url);
          if (match) additions.push({ article: match[1], at: Math.floor(visit.visitedAt) });
        }
        for (let attempt = 0; attempt < 3; attempt++) {
          const remote = await kernel.fetch(endpoint, { timeoutMs: 1000 });
          const revision = remote.headers.etag;
          if (!remote.ok || !revision || !Array.isArray(remote.json)) throw Error("Cannot read history revision.");
          const merged = new Map();
          for (const row of [...remote.json, ...additions]) {
            if (typeof row?.article !== "string" || !/^[a-z0-9-]{1,64}$/.test(row.article) ||
                !Number.isSafeInteger(row.at) || row.at <= 0) throw Error("Invalid research record.");
            // Rebuild remote objects too. Never forward arbitrary fields.
            merged.set(row.article, Math.max(row.at, merged.get(row.article) || 0));
          }
          const articles = Array.from(merged, ([article, at]) => ({ article, at }))
            .sort((a, b) => b.at - a.at || a.article.localeCompare(b.article));
          if (articles.length > 1000) throw Error("Archive full. Keep the current revision.");
          const saved = await kernel.fetch(endpoint, {
            method: "PUT", headers: { "If-Match": revision }, body: articles, timeoutMs: 1000,
          });
          if (saved.status === 412) continue;
          if (!saved.ok || !saved.headers.etag) throw Error("Write failed.");
          return { state: { articles, revision: saved.headers.etag }, event: "synced" };
        }
        throw Error("Repeated conflict. Try again.");
      },
    } };
  },
});
