// @ts-check
/// <reference path="../aria.d.ts" />

// Default local storage add-on backed by the profile's SQLite database (`browser.sqlite`).
//
// Provides:
//   - `storage@1`: Async document store with collections, indexes, structured queries, and search.
//   - `sql@1`:     Optional raw SQL contract for add-ons that want direct SQLite access.
//
// Adopted legacy tables in `browser.sqlite` (preserving existing data in place):
//   history_visits, bookmarks, favicons, settings, downloads, sessions, tabs, media_permissions
// All other collections (e.g. sealed_logins, sealed_passkeys, custom add-on data) are stored in
// `addon_documents` as indexed JSON documents.
//
// To swap Aria's database (e.g. Supabase, Convex, or a custom backend), replace or disable
// this file and provide `storage: "1.0.0"`. Dependent add-ons only talk to `storage@1` and
// keep working without modification.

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

/**
 * Builds parameterized SQL WHERE predicates for a known column mapping.
 * @param {Record<string, any> | undefined} where
 * @param {Record<string, string>} colMap
 * @param {string[]} searchCols
 * @param {string | undefined} search
 * @returns {{ clause: string, params: any[] }}
 */
function buildSQLFilter(where, colMap, searchCols, search) {
  const parts = [];
  const params = [];

  if (where && typeof where === "object") {
    for (const [field, cond] of Object.entries(where)) {
      const col = colMap[field];
      if (!col) throw new Error("Unknown column '" + field + "' for SQL table.");
      if (isOperatorObject(cond)) {
        if ("isNull" in cond) parts.push(cond.isNull ? col + " IS NULL" : col + " IS NOT NULL");
        if ("notNull" in cond) parts.push(cond.notNull ? col + " IS NOT NULL" : col + " IS NULL");
        if ("eq" in cond) {
          if (cond.eq === null) parts.push(col + " IS NULL");
          else { parts.push(col + " = ?"); params.push(cond.eq); }
        }
        if ("ne" in cond) {
          if (cond.ne === null) parts.push(col + " IS NOT NULL");
          else { parts.push(col + " != ?"); params.push(cond.ne); }
        }
        if ("gt" in cond) { parts.push(col + " > ?"); params.push(cond.gt); }
        if ("gte" in cond) { parts.push(col + " >= ?"); params.push(cond.gte); }
        if ("lt" in cond) { parts.push(col + " < ?"); params.push(cond.lt); }
        if ("lte" in cond) { parts.push(col + " <= ?"); params.push(cond.lte); }
        if ("in" in cond) {
          const list = Array.isArray(cond.in) ? cond.in : [];
          if (list.length === 0) {
            parts.push("1 = 0");
          } else {
            parts.push(col + " IN (" + list.map(() => "?").join(", ") + ")");
            params.push(...list);
          }
        }
        if ("prefix" in cond) {
          parts.push("LOWER(" + col + ") LIKE ?");
          params.push(String(cond.prefix).toLowerCase() + "%");
        }
        if ("contains" in cond) {
          parts.push("LOWER(" + col + ") LIKE ?");
          params.push("%" + String(cond.contains).toLowerCase() + "%");
        }
      } else if (cond === null) {
        parts.push(col + " IS NULL");
      } else {
        parts.push(col + " = ?");
        params.push(cond);
      }
    }
  }

  const trimmedSearch = typeof search === "string" ? search.trim().toLowerCase() : "";
  if (trimmedSearch && searchCols.length > 0) {
    const like = "%" + trimmedSearch + "%";
    const ors = searchCols.map((c) => {
      params.push(like);
      return "LOWER(COALESCE(" + c + ", '')) LIKE ?";
    });
    parts.push("(" + ors.join(" OR ") + ")");
  }

  return {
    clause: parts.length > 0 ? " WHERE " + parts.join(" AND ") : "",
    params,
  };
}

/**
 * @param {Array<{ field: string, dir?: "asc" | "desc" }> | undefined} orderBy
 * @param {Record<string, string>} colMap
 * @param {string} fallback
 */
function buildSQLOrder(orderBy, colMap, fallback) {
  if (!Array.isArray(orderBy) || orderBy.length === 0) {
    return fallback ? " ORDER BY " + fallback : "";
  }
  const pieces = [];
  for (const item of orderBy) {
    const col = colMap[item.field];
    if (!col) continue;
    const dir = String(item.dir || "asc").toLowerCase() === "desc" ? "DESC" : "ASC";
    pieces.push(col + " " + dir);
  }
  return pieces.length > 0 ? " ORDER BY " + pieces.join(", ") : (fallback ? " ORDER BY " + fallback : "");
}

// Column maps for adopted legacy browser.sqlite tables.
const HISTORY_COLS = {
  id: "id", url: "url", title: "title", tabId: "tab_id", visitedAt: "visited_at",
  origin: "origin", journeyId: "history_journey_id", parentVisitId: "history_parent_visit_id",
};
const BOOKMARK_COLS = {
  id: "id", position: "position", title: "title", url: "url", createdAt: "created_at", updatedAt: "updated_at",
};
const FAVICON_COLS = {
  id: "origin", origin: "origin", pageUrl: "page_url", imageData: "image_data", updatedAt: "updated_at",
};
const SETTING_COLS = {
  id: "key", key: "key", value: "value", updatedAt: "updated_at",
};
const DOWNLOAD_COLS = {
  id: "id", sourceUrl: "source_url", destinationPath: "destination_url", suggestedFilename: "suggested_filename",
  receivedBytes: "received_bytes", expectedBytes: "expected_bytes", startedAt: "started_at",
  finishedAt: "finished_at", status: "status", errorMessage: "error_message",
};
const SESSION_COLS = {
  id: "id", selectedTabId: "selected_tab_id", updatedAt: "updated_at",
};
const TAB_COLS = {
  id: "id", sessionId: "session_id", position: "position", title: "title",
  url: "url", createdAt: "created_at", updatedAt: "updated_at",
};
const MEDIA_PERM_COLS = {
  origin: "origin", deviceKind: "device_kind", isAllowed: "is_allowed", updatedAt: "updated_at",
};

const LEGACY_MAP = {
  history_visits: {
    table: "history_visits",
    select: "id, url, title, tab_id, visited_at, origin, history_journey_id, history_parent_visit_id",
    cols: HISTORY_COLS,
    searchCols: ["title", "url", "origin"],
    defaultOrder: "visited_at DESC, id DESC",
    rowToDoc(row) {
      return {
        id: String(row.id), numericId: Number(row.id), url: row.url ?? "", title: row.title ?? "",
        tabId: row.tab_id ?? null, visitedAt: Number(row.visited_at ?? 0), origin: row.origin ?? null,
        journeyId: row.history_journey_id ?? null,
        parentVisitId: row.history_parent_visit_id == null ? null : Number(row.history_parent_visit_id),
      };
    },
  },
  bookmarks: {
    table: "bookmarks",
    select: "id, position, title, url, created_at, updated_at",
    cols: BOOKMARK_COLS,
    searchCols: ["title", "url"],
    defaultOrder: "position ASC",
    rowToDoc(row) {
      return {
        id: String(row.id), position: Number(row.position ?? 0), title: row.title ?? "",
        url: row.url ?? "", createdAt: Number(row.created_at ?? 0), updatedAt: Number(row.updated_at ?? 0),
      };
    },
  },
  favicons: {
    table: "favicons",
    select: "origin, page_url, image_data, updated_at",
    cols: FAVICON_COLS,
    searchCols: ["origin", "page_url"],
    defaultOrder: "updated_at DESC",
    rowToDoc(row) {
      const rawBlob = row.image_data;
      const imageData = rawBlob && typeof rawBlob === "object" && typeof rawBlob.__base64__ === "string"
        ? rawBlob.__base64__ : (typeof rawBlob === "string" ? rawBlob : null);
      return {
        id: String(row.origin), origin: String(row.origin), pageUrl: row.page_url ?? "",
        imageData, updatedAt: Number(row.updated_at ?? 0),
      };
    },
  },
  settings: {
    table: "settings",
    select: "key, value, updated_at",
    cols: SETTING_COLS,
    searchCols: ["key", "value"],
    defaultOrder: "key ASC",
    rowToDoc(row) {
      return { id: String(row.key), key: String(row.key), value: row.value ?? "", updatedAt: Number(row.updated_at ?? 0) };
    },
  },
  downloads: {
    table: "downloads",
    select: "id, source_url, destination_url, suggested_filename, received_bytes, expected_bytes, started_at, finished_at, status, error_message",
    cols: DOWNLOAD_COLS,
    searchCols: ["suggested_filename", "source_url"],
    defaultOrder: "started_at DESC",
    rowToDoc(row) {
      return {
        id: String(row.id),
        sourceUrl: row.source_url ?? null,
        destinationPath: row.destination_url ?? null,
        suggestedFilename: row.suggested_filename ?? "Download",
        receivedBytes: Number(row.received_bytes ?? 0),
        expectedBytes: row.expected_bytes == null ? null : Number(row.expected_bytes),
        startedAt: Number(row.started_at ?? 0),
        finishedAt: row.finished_at == null ? null : Number(row.finished_at),
        status: row.status ?? "failed",
        errorMessage: row.error_message ?? null,
      };
    },
  },
  sessions: {
    table: "sessions",
    select: "id, selected_tab_id, updated_at",
    cols: SESSION_COLS,
    searchCols: ["id"],
    defaultOrder: "updated_at DESC",
    rowToDoc(row) {
      return {
        id: String(row.id),
        selectedTabId: row.selected_tab_id ?? null,
        updatedAt: Number(row.updated_at ?? 0),
      };
    },
  },
  tabs: {
    table: "tabs",
    select: "id, session_id, position, title, url, created_at, updated_at",
    cols: TAB_COLS,
    searchCols: ["title", "url"],
    defaultOrder: "position ASC",
    rowToDoc(row) {
      return {
        id: String(row.id),
        sessionId: String(row.session_id),
        position: Number(row.position ?? 0),
        title: row.title ?? "New Tab",
        url: row.url ?? null,
        createdAt: Number(row.created_at ?? 0),
        updatedAt: Number(row.updated_at ?? 0),
      };
    },
  },
  media_permissions: {
    table: "media_permissions",
    select: "origin, device_kind, is_allowed, updated_at",
    cols: MEDIA_PERM_COLS,
    searchCols: ["origin", "device_kind"],
    defaultOrder: "origin ASC, device_kind ASC",
    rowToDoc(row) {
      return {
        id: String(row.origin) + "|" + String(row.device_kind),
        origin: String(row.origin),
        deviceKind: String(row.device_kind),
        isAllowed: Number(row.is_allowed ?? 0) !== 0,
        updatedAt: Number(row.updated_at ?? 0),
      };
    },
  },
};

export default defineAddon({
  name: "Storage",
  version: "1.1.0",
  title: "SQLite Storage",
  icon: "cylinder.split.1x2",
  summary: "Local async document store (storage@1) and SQLite provider (sql@1) adopting browser.sqlite.",
  provides: {
    storage: "1.0.0",
    sql: "1.0.0",
  },
  permissions: ["sqlite"],

  async setup({ kernel }) {
    const db = await kernel.sqlite.open("browser");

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

    /** @param {string} col @param {Record<string, any>} doc @param {number} now */
    function legacyUpsertOp(col, doc, now) {
      if (col === "bookmarks") {
        const id = doc.id ? String(doc.id) : kernel.uuid();
        const position = Number(doc.position ?? 0);
        const createdAt = typeof doc.createdAt === "number" ? doc.createdAt : now;
        return {
          sql: `INSERT INTO bookmarks (id, position, title, url, created_at, updated_at)
                VALUES (?, ?, ?, ?, ?, ?)
                ON CONFLICT(id) DO UPDATE SET
                  position = excluded.position, title = excluded.title,
                  url = excluded.url, updated_at = excluded.updated_at`,
          params: [id, position, doc.title ?? "", doc.url ?? "", createdAt, now],
          doc: { id, position, title: doc.title ?? "", url: doc.url ?? "", createdAt, updatedAt: now },
        };
      }
      if (col === "downloads") {
        const id = doc.id ? String(doc.id) : kernel.uuid();
        const startedAt = typeof doc.startedAt === "number" ? doc.startedAt : now;
        const finishedAt = typeof doc.finishedAt === "number" ? doc.finishedAt : null;
        const expectedBytes = doc.expectedBytes == null ? null : Number(doc.expectedBytes);
        const receivedBytes = Number(doc.receivedBytes ?? 0);
        const status = String(doc.status ?? "inProgress");
        return {
          sql: `INSERT INTO downloads (id, source_url, destination_url, suggested_filename, received_bytes, expected_bytes, started_at, finished_at, status, error_message)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(id) DO UPDATE SET
                  source_url = excluded.source_url, destination_url = excluded.destination_url,
                  suggested_filename = excluded.suggested_filename, received_bytes = excluded.received_bytes,
                  expected_bytes = excluded.expected_bytes, started_at = excluded.started_at,
                  finished_at = excluded.finished_at, status = excluded.status, error_message = excluded.error_message`,
          params: [id, doc.sourceUrl ?? null, doc.destinationPath ?? null, doc.suggestedFilename ?? "Download",
            receivedBytes, expectedBytes, startedAt, finishedAt, status, doc.errorMessage ?? null],
          doc: { id, sourceUrl: doc.sourceUrl ?? null, destinationPath: doc.destinationPath ?? null,
            suggestedFilename: doc.suggestedFilename ?? "Download", receivedBytes, expectedBytes,
            startedAt, finishedAt, status, errorMessage: doc.errorMessage ?? null },
        };
      }
      if (col === "sessions") {
        const id = String(doc.id ?? "default");
        const updatedAt = typeof doc.updatedAt === "number" ? doc.updatedAt : now;
        return {
          sql: `INSERT INTO sessions (id, selected_tab_id, updated_at)
                VALUES (?, ?, ?)
                ON CONFLICT(id) DO UPDATE SET
                  selected_tab_id = excluded.selected_tab_id, updated_at = excluded.updated_at`,
          params: [id, doc.selectedTabId ?? null, updatedAt],
          doc: { id, selectedTabId: doc.selectedTabId ?? null, updatedAt },
        };
      }
      if (col === "tabs") {
        const id = doc.id ? String(doc.id) : kernel.uuid();
        const sessionId = String(doc.sessionId ?? "default");
        const position = Number(doc.position ?? 0);
        const createdAt = typeof doc.createdAt === "number" ? doc.createdAt : now;
        return {
          sql: `INSERT INTO tabs (id, session_id, position, title, url, created_at, updated_at)
                VALUES (?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(id) DO UPDATE SET
                  session_id = excluded.session_id, position = excluded.position,
                  title = excluded.title, url = excluded.url, updated_at = excluded.updated_at`,
          params: [id, sessionId, position, doc.title ?? "New Tab", doc.url ?? null, createdAt, now],
          doc: { id, sessionId, position, title: doc.title ?? "New Tab", url: doc.url ?? null, createdAt, updatedAt: now },
        };
      }
      if (col === "media_permissions") {
        const origin = String(doc.origin ?? "");
        const deviceKind = String(doc.deviceKind ?? "");
        const isAllowed = Boolean(doc.isAllowed);
        return {
          sql: `INSERT INTO media_permissions (origin, device_kind, is_allowed, updated_at)
                VALUES (?, ?, ?, ?)
                ON CONFLICT(origin, device_kind) DO UPDATE SET
                  is_allowed = excluded.is_allowed, updated_at = excluded.updated_at`,
          params: [origin, deviceKind, isAllowed ? 1 : 0, now],
          doc: { id: origin + "|" + deviceKind, origin, deviceKind, isAllowed, updatedAt: now },
        };
      }
      return null;
    }

    const storage = {
      async ensureCollection(name, schema = {}) {
        const col = String(name);
        schemas.set(col, {
          keyPath: schema?.keyPath || "id",
          textFields: Array.isArray(schema?.textFields) ? schema.textFields.map(String) : [],
          indexes: Array.isArray(schema?.indexes) ? schema.indexes : [],
        });

        if (!(col in LEGACY_MAP) && Array.isArray(schema?.indexes)) {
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
        const legacy = LEGACY_MAP[col];

        if (col === "media_permissions") {
          const sep = key.lastIndexOf("|");
          if (sep === -1) return null;
          const res = await db.query(
            `SELECT ${legacy.select} FROM media_permissions WHERE origin = ? AND device_kind = ? LIMIT 1`,
            [key.slice(0, sep), key.slice(sep + 1)], 1
          );
          return res.rows[0] ? legacy.rowToDoc(res.rows[0]) : null;
        }
        if (legacy) {
          const pkCol = col === "favicons" ? "origin" : (col === "settings" ? "key" : "id");
          const pkVal = col === "history_visits" && Number.isFinite(Number(key)) ? Number(key) : key;
          const res = await db.query(
            `SELECT ${legacy.select} FROM ${legacy.table} WHERE ${pkCol} = ? LIMIT 1`,
            [pkVal], 1
          );
          return res.rows[0] ? legacy.rowToDoc(res.rows[0]) : null;
        }

        const res = await db.query(
          "SELECT data FROM addon_documents WHERE collection = ? AND id = ? LIMIT 1",
          [col, key], 1
        );
        return res.rows[0] ? JSON.parse(res.rows[0].data) : null;
      },

      async put(collection, doc) {
        const col = String(collection);
        const now = kernel.now();

        if (col === "history_visits") {
          const visitedAt = typeof doc.visitedAt === "number" ? doc.visitedAt : now;
          if (doc.id != null && Number.isFinite(Number(doc.id))) {
            const numId = Number(doc.id);
            await db.exec(
              `INSERT INTO history_visits (id, url, title, tab_id, visited_at, origin, history_journey_id, history_parent_visit_id)
               VALUES (?, ?, ?, ?, ?, ?, ?, ?)
               ON CONFLICT(id) DO UPDATE SET
                 url = excluded.url, title = excluded.title, tab_id = excluded.tab_id,
                 visited_at = excluded.visited_at, origin = excluded.origin,
                 history_journey_id = excluded.history_journey_id, history_parent_visit_id = excluded.history_parent_visit_id`,
              [numId, doc.url ?? "", doc.title ?? "", doc.tabId ?? null, visitedAt, doc.origin ?? null, doc.journeyId ?? null, doc.parentVisitId ?? null]
            );
            return { ...doc, id: String(numId), numericId: numId, visitedAt };
          }
          const res = await db.exec(
            `INSERT INTO history_visits (url, title, tab_id, visited_at, origin, history_journey_id, history_parent_visit_id)
             VALUES (?, ?, ?, ?, ?, ?, ?)`,
            [doc.url ?? "", doc.title ?? "", doc.tabId ?? null, visitedAt, doc.origin ?? null, doc.journeyId ?? null, doc.parentVisitId ?? null]
          );
          const insertedId = Number(res.lastInsertRowId);
          return { ...doc, id: String(insertedId), numericId: insertedId, visitedAt };
        }

        if (col === "favicons") {
          const origin = String(doc.origin ?? doc.id ?? "");
          if (!origin) throw new Error("Favicon document requires origin.");
          const blobParam = typeof doc.imageData === "string" ? { __base64__: doc.imageData } : null;
          await db.exec(
            `INSERT INTO favicons (origin, page_url, image_data, updated_at)
             VALUES (?, ?, ?, ?)
             ON CONFLICT(origin) DO UPDATE SET
               page_url = excluded.page_url, image_data = excluded.image_data, updated_at = excluded.updated_at`,
            [origin, doc.pageUrl ?? "", blobParam, now]
          );
          return { id: origin, origin, pageUrl: doc.pageUrl ?? "", imageData: doc.imageData ?? null, updatedAt: now };
        }

        if (col === "settings") {
          const key = String(doc.key ?? doc.id ?? "");
          if (!key) throw new Error("Setting document requires key.");
          await db.exec(
            `INSERT INTO settings (key, value, updated_at)
             VALUES (?, ?, ?)
             ON CONFLICT(key) DO UPDATE SET value = excluded.value, updated_at = excluded.updated_at`,
            [key, String(doc.value ?? ""), now]
          );
          return { id: key, key, value: String(doc.value ?? ""), updatedAt: now };
        }

        const op = legacyUpsertOp(col, doc, now);
        if (op) {
          await db.exec(op.sql, op.params);
          return op.doc;
        }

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

        if (col === "bookmarks" || col === "downloads" || col === "tabs" || col === "sessions" || col === "media_permissions") {
          const ops = [];
          const out = [];
          for (const doc of docs) {
            const op = legacyUpsertOp(col, doc, now);
            if (op) { ops.push({ sql: op.sql, params: op.params }); out.push(op.doc); }
          }
          if (ops.length > 0) await db.transaction(ops);
          return out;
        }

        if (!(col in LEGACY_MAP)) {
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
        }

        const out = [];
        for (const doc of docs) out.push(await storage.put(col, doc));
        return out;
      },

      async delete(collection, id) {
        const col = String(collection);
        const key = String(id);
        let res;
        if (col === "media_permissions") {
          const sep = key.lastIndexOf("|");
          if (sep === -1) return false;
          res = await db.exec("DELETE FROM media_permissions WHERE origin = ? AND device_kind = ?", [key.slice(0, sep), key.slice(sep + 1)]);
        } else if (col in LEGACY_MAP) {
          const pkCol = col === "favicons" ? "origin" : (col === "settings" ? "key" : "id");
          const pkVal = col === "history_visits" && Number.isFinite(Number(key)) ? Number(key) : key;
          res = await db.exec(`DELETE FROM ${LEGACY_MAP[col].table} WHERE ${pkCol} = ?`, [pkVal]);
        } else {
          res = await db.exec("DELETE FROM addon_documents WHERE collection = ? AND id = ?", [col, key]);
        }
        return Number(res.changes) > 0;
      },

      async deleteWhere(collection, where) {
        const col = String(collection);
        const legacy = LEGACY_MAP[col];
        if (legacy) {
          const filter = buildSQLFilter(where, legacy.cols, [], undefined);
          const res = await db.exec(`DELETE FROM ${legacy.table}` + filter.clause, filter.params);
          return Number(res.changes);
        }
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
        const legacy = LEGACY_MAP[col];

        if (legacy) {
          const filter = buildSQLFilter(options?.where, legacy.cols, legacy.searchCols, options?.search);
          const order = buildSQLOrder(options?.orderBy, legacy.cols, legacy.defaultOrder);
          const res = await db.query(
            `SELECT ${legacy.select} FROM ${legacy.table}` + filter.clause + order + " LIMIT ? OFFSET ?",
            [...filter.params, limit, offset],
            limit
          );
          const items = res.rows.map((r) => legacy.rowToDoc(r));
          return { items, nextOffset: items.length === limit ? offset + limit : null };
        }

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
        const legacy = LEGACY_MAP[col];
        if (legacy) {
          const filter = buildSQLFilter(where, legacy.cols, [], undefined);
          const res = await db.query(`SELECT COUNT(*) AS c FROM ${legacy.table}` + filter.clause, filter.params, 1);
          return Number(res.rows[0]?.c ?? 0);
        }
        const matched = await storage.query(col, { where, limit: 10000 });
        return matched.total ?? matched.items.length;
      },

      async clear(collection) {
        const col = String(collection);
        if (col in LEGACY_MAP) {
          const res = await db.exec(`DELETE FROM ${LEGACY_MAP[col].table}`);
          return Number(res.changes);
        }
        const res = await db.exec("DELETE FROM addon_documents WHERE collection = ?", [col]);
        return Number(res.changes);
      },

      async collections() {
        const res = await db.query("SELECT DISTINCT collection FROM addon_documents ORDER BY collection ASC", [], 1000);
        const names = new Set(Object.keys(LEGACY_MAP));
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
