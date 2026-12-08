// @ts-check
/// <reference path="../aria.d.ts" />

// Sealed passwords vault service add-on (`passwords@1`).
//
// Security boundary:
//   - Origin verification, Touch ID / interactive checks, and AES-256-GCM sealing/unsealing
//     stay in the native kernel (`BrowserSecretBox`).
//   - This add-on ONLY receives and stores opaque sealed ciphertext in `storage@1`.
//   - Swapping Storage.js for a cloud provider (Supabase, Convex, etc.) syncs passwords
//     as end-to-end encrypted ciphertext—the backend never sees plaintext passwords.

export default defineAddon({
  name: "Passwords",
  version: "1.0.0",
  title: "Passwords Service",
  icon: "key.fill",
  summary: "Stores sealed login credentials and never-save origins via storage@1.",
  provides: {
    passwords: "1.0.0",
  },
  requires: {
    storage: "^1",
  },
  permissions: ["secrets"],

  async setup({ deps, kernel }) {
    const storage = deps.storage;

    await storage.ensureCollection("sealed_logins", {
      keyPath: "id",
      indexes: [
        { name: "origin_idx", fields: ["origin"] },
        { name: "host_idx", fields: ["host"] },
      ],
      textFields: ["host", "username", "origin"],
    });

    await storage.ensureCollection("password_never_save", {
      keyPath: "origin",
    });

    // Legacy rows are imported once, recorded in `addon_migrations`. Checking for an empty collection
    // instead would re-import everything after the last item is deleted.
    await storage.ensureCollection("addon_migrations", { keyPath: "id" });
    /** @param {string} id @param {string} collection @param {() => Promise<void>} run */
    async function migrateOnce(id, collection, run) {
      if (await storage.get("addon_migrations", id)) return;
      if ((await storage.count(collection)) === 0) {
        try {
          await run();
        } catch (_) {
          return; // Not recorded, so it's tried again next time.
        }
      }
      await storage.put("addon_migrations", { id, migratedAt: kernel.now() });
    }

    // One-time lossless ciphertext migration from legacy `browser.sqlite` tables (never decrypts).
    await migrateOnce("passwords.sealed_logins", "sealed_logins", async () => {
      const legacy = await kernel.vault.exportLegacySealedLogins();
      if (Array.isArray(legacy) && legacy.length > 0) {
        await storage.putMany("sealed_logins", legacy);
      }
    });

    await migrateOnce("passwords.never_save", "password_never_save", async () => {
      const legacyNever = await kernel.vault.exportLegacyNeverSaveOrigins();
      if (Array.isArray(legacyNever) && legacyNever.length > 0) {
        const now = kernel.now();
        await storage.putMany("password_never_save", legacyNever.map((origin) => ({
          id: String(origin),
          origin: String(origin),
          createdAt: now,
        })));
      }
    });

    /** Strips ciphertext before returning metadata to list callers. */
    function toMetadata(doc) {
      return {
        id: String(doc.id),
        origin: String(doc.origin ?? ""),
        scheme: String(doc.scheme ?? "https"),
        host: String(doc.host ?? ""),
        port: doc.port == null ? null : Number(doc.port),
        username: String(doc.username ?? ""),
        usernameFieldName: doc.usernameFieldName ?? null,
        passwordFieldName: doc.passwordFieldName ?? null,
        createdAt: Number(doc.createdAt ?? 0),
        updatedAt: Number(doc.updatedAt ?? 0),
        lastUsedAt: doc.lastUsedAt == null ? null : Number(doc.lastUsedAt),
      };
    }

    const passwords = {
      async list() {
        const res = await storage.query("sealed_logins", { limit: 5000 });
        return res.items
          .map(toMetadata)
          .sort((a, b) => {
            const h = a.host.toLowerCase().localeCompare(b.host.toLowerCase());
            if (h !== 0) return h;
            const u = a.username.toLowerCase().localeCompare(b.username.toLowerCase());
            if (u !== 0) return u;
            return b.updatedAt - a.updatedAt;
          });
      },

      async listForOrigin({ origin }) {
        const res = await storage.query("sealed_logins", {
          where: { origin: String(origin) },
          limit: 500,
        });
        return res.items
          .map(toMetadata)
          .sort((a, b) => {
            const ta = a.lastUsedAt ?? a.updatedAt;
            const tb = b.lastUsedAt ?? b.updatedAt;
            if (ta !== tb) return tb - ta;
            return a.username.toLowerCase().localeCompare(b.username.toLowerCase());
          });
      },

      /** Upserts a login with its kernel-sealed ciphertext, preserving ID on same (origin, username). */
      async save({ credential, sealedPassword, replacingIds = [] }) {
        if (!credential || !credential.origin || !sealedPassword) {
          throw new Error("passwords.save requires credential and sealedPassword.");
        }
        for (const staleId of replacingIds) {
          await storage.delete("sealed_logins", String(staleId));
        }

        // Preserve existing ID when updating the same (origin, username).
        const existing = await storage.query("sealed_logins", {
          where: { origin: String(credential.origin), username: String(credential.username ?? "") },
          limit: 1,
        });
        const prev = existing.items[0];
        const id = prev ? String(prev.id) : String(credential.id || kernel.uuid());
        const now = kernel.now();
        const doc = {
          id,
          origin: String(credential.origin),
          scheme: String(credential.scheme || "https"),
          host: String(credential.host || ""),
          port: credential.port == null ? null : Number(credential.port),
          username: String(credential.username ?? ""),
          usernameFieldName: credential.usernameFieldName ?? prev?.usernameFieldName ?? null,
          passwordFieldName: credential.passwordFieldName ?? prev?.passwordFieldName ?? null,
          sealedPassword: String(sealedPassword),
          createdAt: prev?.createdAt ?? Number(credential.createdAt ?? now),
          updatedAt: Number(credential.updatedAt ?? now),
          lastUsedAt: credential.lastUsedAt ?? prev?.lastUsedAt ?? null,
        };
        await storage.put("sealed_logins", doc);
        kernel.events.emit("passwords.changed", { action: "save", id });
        return toMetadata(doc);
      },

      async saveBatch(entries) {
        if (!Array.isArray(entries) || entries.length === 0) return 0;
        let saved = 0;
        for (const entry of entries) {
          await passwords.save(entry);
          saved += 1;
        }
        return saved;
      },

      /** Returns ONLY the opaque AES-GCM ciphertext for the kernel to unseal. */
      async getSealedSecret({ id }) {
        const doc = await storage.get("sealed_logins", String(id));
        return doc && typeof doc.sealedPassword === "string" ? doc.sealedPassword : null;
      },

      async markUsed({ id }) {
        const doc = await storage.get("sealed_logins", String(id));
        if (!doc) return false;
        await storage.put("sealed_logins", { ...doc, lastUsedAt: kernel.now() });
        return true;
      },

      async remove({ id }) {
        const deleted = await storage.delete("sealed_logins", String(id));
        if (deleted) kernel.events.emit("passwords.changed", { action: "remove", id: String(id) });
        return deleted;
      },

      async listNeverSave() {
        const res = await storage.query("password_never_save", {
          orderBy: [{ field: "origin", dir: "asc" }],
          limit: 5000,
        });
        return res.items.map((d) => String(d.origin ?? d.id));
      },

      async setNeverSave({ origin, neverSave }) {
        const key = String(origin);
        if (neverSave) {
          await storage.put("password_never_save", { id: key, origin: key, createdAt: kernel.now() });
        } else {
          await storage.delete("password_never_save", key);
        }
        kernel.events.emit("passwords.neverSaveChanged", { origin: key, neverSave: Boolean(neverSave) });
        return true;
      },
    };

    return { passwords };
  },
});
