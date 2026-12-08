// @ts-check
/// <reference path="../aria.d.ts" />

// Extensible Tabs service add-on (`tabs@1`).
//
// Offers attachable per-tab metadata (`tab.data[namespace]`) and lifecycle events so
// higher-level add-ons (such as Split View, Tab Groups, or Workspaces) can extend tabs
// without modifying core browser code. Delegates session persistence to `session@1`.

export default defineAddon({
  name: "Tabs",
  version: "1.0.0",
  title: "Tabs Service",
  icon: "square.on.square",
  summary: "Manages extensible per-tab metadata, tab lifecycle events, and session coordination.",
  provides: {
    tabs: "1.0.0",
  },
  requires: {
    session: "^1",
  },
  optionalRequires: {
    storage: "^1",
  },
  permissions: [],

  async setup({ deps, kernel }) {
    const session = deps.session;
    const storage = deps.storage;

    if (storage) {
      await storage.ensureCollection("tab_metadata", { keyPath: "id" });
    }

    /** @type {Map<string, Record<string, any>>} */
    const tabData = new Map();

    const tabs = {
      /** Reads custom namespaced metadata attached to a tab (e.g. split-view pane state). */
      async getData({ tabId, namespace }) {
        const key = String(tabId);
        const ns = String(namespace);
        let record = tabData.get(key);
        if (!record && storage) {
          const stored = await storage.get("tab_metadata", key);
          if (stored && stored.data && typeof stored.data === "object") {
            record = stored.data;
            tabData.set(key, record);
          }
        }
        return record ? (record[ns] ?? null) : null;
      },

      /** Attaches custom namespaced metadata to a tab and emits `tabs.dataChanged`. */
      async setData({ tabId, namespace, value }) {
        const key = String(tabId);
        const ns = String(namespace);
        const record = { ...(tabData.get(key) || {}), [ns]: value };
        tabData.set(key, record);
        if (storage) {
          await storage.put("tab_metadata", { id: key, data: record, updatedAt: kernel.now() });
        }
        kernel.events.emit("tabs.dataChanged", { tabId: key, namespace: ns, value });
        return value;
      },

      /** Clears metadata when a tab closes. */
      async clearData({ tabId }) {
        const key = String(tabId);
        tabData.delete(key);
        if (storage) {
          await storage.delete("tab_metadata", key);
        }
        kernel.events.emit("tabs.closed", { tabId: key });
        return true;
      },

      /** Delegates session loading/saving to `session@1`. */
      loadSession: (options) => session.load(options),
      saveSession: (payload) => session.save(payload),
      removeSession: (payload) => session.remove(payload),
      pruneSessions: (payload) => session.prune(payload),
    };

    return { tabs };
  },
});
