// @ts-check
/// <reference path="../aria.d.ts" />

// Add-on documents use their own table and never take over native browser records.
const SAFE_IDENT = /^[A-Za-z_][A-Za-z0-9_]*$/;

/** @param {string} field */
function assertSafeField(field) {
  if (!SAFE_IDENT.test(field)) {
    throw new Error("Invalid field name: " + field);
  }
}

/** @param {any} value */
function isOperatorObject(value) {
  if (!value || typeof value !== "object" || Array.isArray(value)) return false;
  const keys = Object.keys(value);
  if (keys.length === 0) return false;
  const ops = new Set(["eq", "ne", "gt", "gte", "lt", "lte", "in", "prefix", "contains", "notNull", "isNull"]);
  return keys.every((k) => ops.has(k));
}

/**
 * Evaluates a structured `where` filter against an in-memory document.
 * @param {Record<string, any>} doc
 * @param {Record<string, any> | undefined} where
 */
function matchesWhere(doc, where) {
  if (!where || typeof where !== "object") return true;
  for (const [field, cond] of Object.entries(where)) {
    const val = doc[field];
    if (isOperatorObject(cond)) {
      if ("isNull" in cond && Boolean(cond.isNull) !== (val == null)) return false;
      if ("notNull" in cond && Boolean(cond.notNull) !== (val != null)) return false;
      if ("eq" in cond && val !== cond.eq) return false;
      if ("ne" in cond && val === cond.ne) return false;
      if ("gt" in cond && !(val != null && val > cond.gt)) return false;
      if ("gte" in cond && !(val != null && val >= cond.gte)) return false;
      if ("lt" in cond && !(val != null && val < cond.lt)) return false;
      if ("lte" in cond && !(val != null && val <= cond.lte)) return false;
      if ("in" in cond) {
        if (!Array.isArray(cond.in) || !cond.in.includes(val)) return false;
      }
      if ("prefix" in cond) {
        if (typeof val !== "string" || !val.toLowerCase().startsWith(String(cond.prefix).toLowerCase())) return false;
      }
      if ("contains" in cond) {
        if (typeof val !== "string" || !val.toLowerCase().includes(String(cond.contains).toLowerCase())) return false;
      }
    } else if (cond === null) {
      if (val !== null && val !== undefined) return false;
    } else if (val !== cond) {
      return false;
    }
  }
  return true;
}

export default defineAddon({
  name: "Storage",
  version: "2.0.0",
  title: "SQLite Storage",
  icon: "cylinder.split.1x2",
  summary: "Local async document store (storage@1) and SQLite provider (sql@1) for add-on data.",
  provides: {
    storage: "1.0.0",
    sql: "1.0.0",
  },
  permissions: ["sqlite"],

  async setup({ kernel }) {
    const db = await kernel.sqlite.open("documents");

    await db.exec(`
      CREATE TABLE IF NOT EXISTS addon_documents (
        collection TEXT NOT NULL,
        id TEXT NOT NULL,
        data TEXT NOT NULL,
        created_at REAL NOT NULL,
        updated_at REAL NOT NULL,
        PRIMARY KEY (collection, id)
      )
    `);
    await db.exec(`
      CREATE INDEX IF NOT EXISTS addon_documents_collection_updated_idx
      ON addon_documents(collection, updated_at DESC)
    `);

    /** @type {Map<string, { keyPath: string, textFields: string[], indexes: Array<{ name: string, fields: string[] }> }>} */
    const schemas = new Map();

    const storage = {
      async ensureCollection(name, schema = {}) {
        const col = String(name);
        schemas.set(col, {
          keyPath: schema?.keyPath || "id",
          textFields: Array.isArray(schema?.textFields) ? schema.textFields.map(String) : [],
          indexes: Array.isArray(schema?.indexes) ? schema.indexes : [],
        });

        if (Array.isArray(schema?.indexes)) {
          for (const idx of schema.indexes) {
            if (!idx?.name || !Array.isArray(idx.fields) || idx.fields.length === 0) continue;
            if (!SAFE_IDENT.test(idx.name)) continue;
            const validFields = idx.fields.filter((f) => SAFE_IDENT.test(f));
            if (validFields.length !== idx.fields.length) continue;
            const safeCol = col.replace(/[^A-Za-z0-9_]/g, "_");
            const indexName = "addon_doc_" + safeCol + "_" + idx.name;
            const exprs = validFields.map((f) => "json_extract(data, '$." + f + "')").join(", ");
            try {
              await db.exec(`CREATE INDEX IF NOT EXISTS "${indexName}" ON addon_documents(collection, ${exprs})`);
            } catch (_) {}
          }
        }
      },

      async get(collection, id) {
        const col = String(collection);
        const key = String(id);
        const res = await db.query(
          "SELECT data FROM addon_documents WHERE collection = ? AND id = ? LIMIT 1",
          [col, key], 1
        );
        return res.rows[0] ? JSON.parse(res.rows[0].data) : null;
      },

      async put(collection, doc) {
        const col = String(collection);
        const now = kernel.now();

        const schema = schemas.get(col);
        const keyPath = schema?.keyPath || "id";
        const id = doc[keyPath] != null ? String(doc[keyPath]) : (doc.id != null ? String(doc.id) : kernel.uuid());
        const saved = { ...doc, id, [keyPath]: id };
        await db.exec(
          `INSERT INTO addon_documents (collection, id, data, created_at, updated_at)
           VALUES (?, ?, ?, ?, ?)
           ON CONFLICT(collection, id) DO UPDATE SET data = excluded.data, updated_at = excluded.updated_at`,
          [col, id, JSON.stringify(saved), now, now]
        );
        return saved;
      },

      async putMany(collection, docs) {
        if (!Array.isArray(docs) || docs.length === 0) return [];
        const col = String(collection);
        const now = kernel.now();

        const schema = schemas.get(col);
        const keyPath = schema?.keyPath || "id";
        const ops = [];
        const out = [];
        for (const doc of docs) {
          const id = doc[keyPath] != null ? String(doc[keyPath]) : (doc.id != null ? String(doc.id) : kernel.uuid());
          const saved = { ...doc, id, [keyPath]: id };
          ops.push({
            sql: `INSERT INTO addon_documents (collection, id, data, created_at, updated_at)
                  VALUES (?, ?, ?, ?, ?)
                  ON CONFLICT(collection, id) DO UPDATE SET data = excluded.data, updated_at = excluded.updated_at`,
            params: [col, id, JSON.stringify(saved), now, now],
          });
          out.push(saved);
        }
        await db.transaction(ops);
        return out;
      },

      async delete(collection, id) {
        const col = String(collection);
        const key = String(id);
        const res = await db.exec("DELETE FROM addon_documents WHERE collection = ? AND id = ?", [col, key]);
        return Number(res.changes) > 0;
      },

      async deleteWhere(collection, where) {
        const col = String(collection);
        const matched = await storage.query(col, { where, limit: 10000 });
        if (matched.items.length === 0) return 0;
        const ops = matched.items.map((item) => ({
          sql: "DELETE FROM addon_documents WHERE collection = ? AND id = ?",
          params: [col, String(item.id)],
        }));
        await db.transaction(ops);
        return ops.length;
      },

      async query(collection, options = {}) {
        const col = String(collection);
        const limit = Math.max(1, Math.min(Number(options?.limit ?? 500), 10000));
        const offset = Math.max(0, Number(options?.offset ?? 0));
        const res = await db.query(
          "SELECT data FROM addon_documents WHERE collection = ? ORDER BY updated_at DESC",
          [col], 10000
        );
        const schema = schemas.get(col);
        const textFields = schema?.textFields || [];
        const needle = typeof options?.search === "string" ? options.search.trim().toLowerCase() : "";

        let docs = res.rows.map((r) => JSON.parse(r.data));
        if (options?.where) docs = docs.filter((d) => matchesWhere(d, options.where));
        if (needle) {
          docs = docs.filter((d) => {
            const fields = textFields.length > 0 ? textFields : Object.keys(d);
            return fields.some((f) => typeof d[f] === "string" && d[f].toLowerCase().includes(needle));
          });
        }
        if (Array.isArray(options?.orderBy) && options.orderBy.length > 0) {
          docs.sort((a, b) => {
            for (const rule of options.orderBy) {
              assertSafeField(rule.field);
              const av = a[rule.field];
              const bv = b[rule.field];
              if (av === bv) continue;
              if (av == null) return 1;
              if (bv == null) return -1;
              const cmp = av < bv ? -1 : 1;
              return String(rule.dir || "asc").toLowerCase() === "desc" ? -cmp : cmp;
            }
            return 0;
          });
        }

        const total = docs.length;
        const page = docs.slice(offset, offset + limit);
        return { items: page, total, nextOffset: offset + page.length < total ? offset + page.length : null };
      },

      async count(collection, where) {
        const col = String(collection);
        const matched = await storage.query(col, { where, limit: 10000 });
        return matched.total ?? matched.items.length;
      },

      async clear(collection) {
        const col = String(collection);
        const res = await db.exec("DELETE FROM addon_documents WHERE collection = ?", [col]);
        return Number(res.changes);
      },

      async collections() {
        const res = await db.query("SELECT DISTINCT collection FROM addon_documents ORDER BY collection ASC", [], 1000);
        const names = new Set();
        for (const row of res.rows) if (row.collection) names.add(String(row.collection));
        for (const name of schemas.keys()) names.add(name);
        return Array.from(names).sort();
      },
    };

    const sql = {
      query: (statement, params = [], limit = 2000) => db.query(statement, params, limit),
      exec: (statement, params = []) => db.exec(statement, params),
      transaction: (ops = []) => db.transaction(ops),
      tables: () => db.tables(),
    };

    return {
      storage,
      sql,
      teardown() { db.close(); },
    };
  },
});
