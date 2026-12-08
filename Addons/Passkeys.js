// @ts-check
/// <reference path="../aria.d.ts" />

// Sealed passkeys store add-on (`passkeys@1`).
//
// Security boundary:
//   - RP ID / origin verification (`WebAuthn.validRPID`), Touch ID / macOS auth,
//     P-256 key generation, assertion signing, and AES-256-GCM sealing stay in the kernel.
//   - This add-on stores and queries passkey metadata + opaque sealed private key blobs
//     in `storage@1` so swapping to a cloud backend syncs passkeys encrypted end-to-end.

export default defineAddon({
  name: "Passkeys",
  version: "1.0.0",
  title: "Passkeys Service",
  icon: "person.badge.key",
  summary: "Stores sealed WebAuthn passkeys via storage@1 while keeping signing and Touch ID in the kernel.",
  provides: {
    passkeys: "1.0.0",
  },
  requires: {
    storage: "^1",
  },
  permissions: ["secrets"],

  async setup({ deps, kernel }) {
    const storage = deps.storage;

    await storage.ensureCollection("sealed_passkeys", {
      keyPath: "id",
      indexes: [{ name: "rp_id_idx", fields: ["rpId"] }],
      textFields: ["rpId", "userName", "displayName"],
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

    // One-time lossless ciphertext migration from legacy `browser.sqlite` `passkeys` table.
    await migrateOnce("passkeys.sealed_passkeys", "sealed_passkeys", async () => {
      const legacy = await kernel.vault.exportLegacySealedPasskeys();
      if (Array.isArray(legacy) && legacy.length > 0) {
        await storage.putMany("sealed_passkeys", legacy);
      }
    });

    function toMetadata(doc) {
      return {
        id: String(doc.id),
        rpId: String(doc.rpId ?? ""),
        userHandleBase64: String(doc.userHandleBase64 ?? ""),
        userName: String(doc.userName ?? ""),
        displayName: String(doc.displayName ?? ""),
        signCount: Number(doc.signCount ?? 0),
        createdAt: Number(doc.createdAt ?? 0),
        lastUsedAt: doc.lastUsedAt == null ? null : Number(doc.lastUsedAt),
      };
    }

    const passkeys = {
      async list() {
        const res = await storage.query("sealed_passkeys", { limit: 5000 });
        return res.items
          .map(toMetadata)
          .sort((a, b) => {
            const rp = a.rpId.toLowerCase().localeCompare(b.rpId.toLowerCase());
            if (rp !== 0) return rp;
            return a.userName.toLowerCase().localeCompare(b.userName.toLowerCase());
          });
      },

      /** Saves a passkey, replacing any prior passkey for the same (rpId, userHandleBase64) per WebAuthn. */
      async save({ passkey, sealedPrivateKey }) {
        if (!passkey || !passkey.id || !passkey.rpId || !sealedPrivateKey) {
          throw new Error("passkeys.save requires passkey and sealedPrivateKey.");
        }
        await storage.deleteWhere("sealed_passkeys", {
          rpId: String(passkey.rpId),
          userHandleBase64: String(passkey.userHandleBase64 ?? ""),
        });
        const doc = {
          id: String(passkey.id),
          rpId: String(passkey.rpId),
          userHandleBase64: String(passkey.userHandleBase64 ?? ""),
          userName: String(passkey.userName ?? ""),
          displayName: String(passkey.displayName ?? ""),
          sealedPrivateKey: String(sealedPrivateKey),
          signCount: Number(passkey.signCount ?? 0),
          createdAt: Number(passkey.createdAt ?? kernel.now()),
          lastUsedAt: passkey.lastUsedAt == null ? null : Number(passkey.lastUsedAt),
        };
        await storage.put("sealed_passkeys", doc);
        kernel.events.emit("passkeys.changed", { action: "save", id: doc.id, rpId: doc.rpId });
        return toMetadata(doc);
      },

      /** Returns ONLY the opaque AES-GCM ciphertext for the kernel to unseal & sign. */
      async getSealedPrivateKey({ id }) {
        const doc = await storage.get("sealed_passkeys", String(id));
        return doc && typeof doc.sealedPrivateKey === "string" ? doc.sealedPrivateKey : null;
      },

      async markUsed({ id, signCount = 0 }) {
        const doc = await storage.get("sealed_passkeys", String(id));
        if (!doc) return false;
        await storage.put("sealed_passkeys", {
          ...doc,
          signCount: Number(signCount ?? doc.signCount ?? 0),
          lastUsedAt: kernel.now(),
        });
        return true;
      },

      async remove({ id }) {
        const deleted = await storage.delete("sealed_passkeys", String(id));
        if (deleted) kernel.events.emit("passkeys.changed", { action: "remove", id: String(id) });
        return deleted;
      },
    };

    return { passkeys };
  },
});
