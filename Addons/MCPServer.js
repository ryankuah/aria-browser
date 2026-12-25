// @ts-check
/// <reference path="../aria.d.ts" />

// General Aria MCP server for any local MCP client.
//
// This add-on is the whole server. It listens on http://127.0.0.1:47823/mcp through
// `kernel.http.serve`, speaks the Model Context Protocol (Streamable HTTP, JSON-RPC, JSON responses),
// checks a bearer token, and runs the tools in TOOLS below on `kernel.browser`. Add, remove or change
// tools here and save; agents see the new list the next time they connect.
//
// Each client (built-in preset or custom named client) gets its own independent bearer token,
// returned only to the package's setup page (`browser://mcp`). Existing tokens from the legacy
// `claudeCode` namespace are migrated automatically on first start.

const PORT = 47823;
const NAMESPACE = "mcpServer";
const LEGACY_NAMESPACE = "claudeCode";
const RESERVED_CLIENT_IDS = new Set(["server", "shared", "clients"]);
const PRESET_CLIENT_IDS = new Set(["claude", "codex", "cursor", "vscode", "t3", "other"]);
const PROTOCOL_VERSIONS = ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"];
const INSTRUCTIONS =
  "Aria is the user's web browser. Use list_tabs to see what's open, snapshot to find elements (refs like e12) " +
  "before click or type, and read_page for a page's text. Take a new snapshot after a page changes. " +
  "Aria's own browser:// pages, including saved passwords, are out of reach.";

/** Finds the element a tool targets: a `ref` from `snapshot`, else a CSS selector. Runs in the page. */
const FIND_ELEMENT = `
  const refs = globalThis.__ariaMcpRefs || new Map();
  let el = null;
  if (ref) {
    el = refs.get(String(ref)) || null;
    if (el && !el.isConnected) el = null;
    if (!el) throw new Error("No element " + ref + " on the page now. Take a new snapshot.");
  } else if (selector) {
    el = document.querySelector(String(selector));
    if (!el) throw new Error("Nothing on the page matches " + selector + ".");
  } else {
    throw new Error("Give a ref from snapshot, or a CSS selector.");
  }
`;

const TARGET_PROPS = {
  ref: { type: "string", description: "An element ref from the latest snapshot, like \"e12\"." },
  selector: { type: "string", description: "A CSS selector, used when no ref is given." },
};

const TAB_ID = {
  pageId: { type: "string", description: "The tab to use, from list_tabs. Defaults to the active tab of the front window." },
};

/** @param {string} value */
const text = (value) => ({ content: [{ type: "text", text: value }] });
/** @param {any} value */
const json = (value) => text(JSON.stringify(value, null, 2));

/** @param {any} tab */
const describeTab = (tab) =>
  `${tab.active ? "* " : "  "}${tab.id}  ${tab.title || "Untitled"}\n    ${tab.url || "(no page)"}${tab.loading ? "  (loading)" : ""}`;

/**
 * @typedef {{ description: string, input?: Record<string, any>, required?: string[], readOnly?: boolean,
 *   run: (args: Record<string, any>, browser: any) => Promise<any> }} Tool
 * @type {Record<string, Tool>}
 */
const TOOLS = {
  list_tabs: {
    description: "Lists the open tabs in every Aria window, with their ids, titles and addresses. The active tab of each window is marked with *.",
    readOnly: true,
    async run(_args, browser) {
      const tabs = await browser.pages();
      if (tabs.length === 0) return text("No tabs are open.");
      const byWindow = new Map();
      for (const tab of tabs) {
        if (!byWindow.has(tab.window)) byWindow.set(tab.window, []);
        byWindow.get(tab.window).push(tab);
      }
      return text([...byWindow.entries()]
        .map(([index, list]) => `Window ${index + 1}\n${list.map(describeTab).join("\n")}`)
        .join("\n\n"));
    },
  },

  open_tab: {
    description: "Opens an address (or a search) in a new tab and waits for it to load. The new tab becomes active unless background is true.",
    input: {
      url: { type: "string", description: "An http(s) address, a domain like example.com, or search words." },
      background: { type: "boolean", description: "Keep the current tab active." },
    },
    required: ["url"],
    async run({ url, background }, browser) {
      return text(describeTab(await browser.open({ url, background: !!background })));
    },
  },

  navigate: {
    description: "Loads an address (or a search) in a tab and waits for it to load.",
    input: { url: { type: "string", description: "An http(s) address, a domain, or search words." }, ...TAB_ID },
    required: ["url"],
    async run({ url, pageId }, browser) {
      return text(describeTab(await browser.navigate({ url, pageId })));
    },
  },

  go_back: {
    description: "Goes back one page in a tab's history.",
    input: { ...TAB_ID },
    async run({ pageId }, browser) {
      return text(describeTab(await browser.back({ pageId })));
    },
  },

  go_forward: {
    description: "Goes forward one page in a tab's history.",
    input: { ...TAB_ID },
    async run({ pageId }, browser) {
      return text(describeTab(await browser.forward({ pageId })));
    },
  },

  reload: {
    description: "Reloads a tab and waits for it to load.",
    input: { ...TAB_ID },
    async run({ pageId }, browser) {
      return text(describeTab(await browser.reload({ pageId })));
    },
  },

  select_tab: {
    description: "Makes a tab the active tab of its window.",
    input: { pageId: TAB_ID.pageId },
    required: ["pageId"],
    async run({ pageId }, browser) {
      return text(describeTab(await browser.select({ pageId })));
    },
  },

  close_tab: {
    description: "Closes a tab.",
    input: { pageId: TAB_ID.pageId },
    required: ["pageId"],
    async run({ pageId }, browser) {
      await browser.close({ pageId });
      return text(`Closed ${pageId}.`);
    },
  },

  read_page: {
    description: "Returns a page's title, address and visible text. Use selector to read only part of it.",
    readOnly: true,
    input: {
      ...TAB_ID,
      selector: { type: "string", description: "Read only the first element matching this CSS selector." },
      maxLength: { type: "number", description: "The most characters of text to return. Defaults to 20000." },
    },
    async run({ pageId, selector, maxLength }, browser) {
      const page = await browser.eval({
        pageId,
        args: { selector: selector || "", maxLength: Number(maxLength) || 20000 },
        code: `
          const root = selector ? document.querySelector(selector) : document.body;
          if (!root) throw new Error("Nothing on the page matches " + selector + ".");
          const full = (root.innerText || root.textContent || "").replace(/\\n{3,}/g, "\\n\\n").trim();
          return { title: document.title, url: location.href, text: full.slice(0, maxLength), truncated: full.length > maxLength, length: full.length };
        `,
      });
      const note = page.truncated ? `\n\n[Showing ${page.text.length} of ${page.length} characters.]` : "";
      return text(`${page.title}\n${page.url}\n\n${page.text}${note}`);
    },
  },

  snapshot: {
    description: "Lists the page's headings and the visible elements you can interact with (links, buttons, fields...), each with a ref like e12 for click, type and scroll. Take a new snapshot after the page changes.",
    readOnly: true,
    input: {
      ...TAB_ID,
      limit: { type: "number", description: "The most elements to list. Defaults to 250." },
    },
    async run({ pageId, limit }, browser) {
      const result = await browser.eval({
        pageId,
        args: { limit: Number(limit) || 250 },
        code: `
          const refs = new Map();
          globalThis.__ariaMcpRefs = refs;
          const interactive = 'a[href], button, input:not([type=hidden]), textarea, select, summary, [contenteditable=""], [contenteditable="true"], ' +
            '[role=button], [role=link], [role=checkbox], [role=radio], [role=switch], [role=tab], [role=menuitem], [role=option], [role=combobox], [role=textbox], [role=searchbox], [onclick]';
          const visible = (el) => {
            const rect = el.getBoundingClientRect();
            if (rect.width < 1 || rect.height < 1) return false;
            const style = getComputedStyle(el);
            return style.visibility !== "hidden" && style.display !== "none" && Number(style.opacity) > 0;
          };
          const squash = (s, n = 80) => String(s || "").replace(/\\s+/g, " ").trim().slice(0, n);
          const nameOf = (el) => {
            const labelled = el.getAttribute("aria-labelledby");
            if (labelled) {
              const t = labelled.split(/\\s+/).map((id) => document.getElementById(id)?.innerText || "").join(" ");
              if (t.trim()) return squash(t);
            }
            if (el.getAttribute("aria-label")) return squash(el.getAttribute("aria-label"));
            if (el.labels && el.labels.length) return squash(el.labels[0].innerText);
            return squash(el.innerText || el.getAttribute("placeholder") || el.getAttribute("title") || el.getAttribute("alt") ||
              el.querySelector?.("img[alt]")?.getAttribute("alt") || (el.type === "submit" || el.type === "button" ? el.value : ""));
          };
          const roleOf = (el) => {
            const role = el.getAttribute("role");
            if (role) return role;
            const tag = el.tagName.toLowerCase();
            if (tag === "a") return "link";
            if (tag === "input") return ({ checkbox: "checkbox", radio: "radio", submit: "button", button: "button", reset: "button", image: "button", range: "slider" })[el.type] || "textbox";
            if (tag === "textarea") return "textbox";
            if (tag === "select") return "combobox";
            if (el.isContentEditable) return "textbox";
            return tag === "summary" ? "button" : tag;
          };
          const lines = [];
          let count = 0;
          let more = 0;
          const all = document.querySelectorAll(interactive + ", h1, h2, h3");
          for (const el of all) {
            if (!visible(el)) continue;
            const tag = el.tagName.toLowerCase();
            if (/^h[1-3]$/.test(tag) && !el.matches(interactive)) {
              const heading = squash(el.innerText, 120);
              if (heading) lines.push("#".repeat(Number(tag[1])) + " " + heading);
              continue;
            }
            if (count >= limit) { more++; continue; }
            const ref = "e" + (++count);
            refs.set(ref, el);
            const parts = ["[" + ref + "]", roleOf(el)];
            const name = nameOf(el);
            if (name) parts.push(JSON.stringify(name));
            if (tag === "a") parts.push("-> " + squash(el.getAttribute("href"), 120));
            if ("value" in el && roleOf(el) === "textbox" && el.value) parts.push("value=" + JSON.stringify(squash(el.value, 60)));
            if (el.type === "checkbox" || el.type === "radio") parts.push(el.checked ? "checked" : "unchecked");
            if (el.disabled) parts.push("disabled");
            if (tag === "select") parts.push("selected=" + JSON.stringify(squash(el.options[el.selectedIndex]?.text, 60)));
            lines.push(parts.join(" "));
          }
          if (more) lines.push("... and " + more + " more elements. Scroll, or raise limit.");
          return { title: document.title, url: location.href, lines };
        `,
      });
      return text(`${result.title}\n${result.url}\n\n${result.lines.join("\n") || "(no visible interactive elements)"}`);
    },
  },

  click: {
    description: "Clicks an element, then waits briefly in case it starts loading a page.",
    input: { ...TARGET_PROPS, ...TAB_ID },
    async run({ ref, selector, pageId }, browser) {
      const clicked = await browser.eval({
        pageId,
        args: { ref: ref || "", selector: selector || "" },
        code: FIND_ELEMENT + `
          el.scrollIntoView({ block: "center", inline: "center" });
          const rect = el.getBoundingClientRect();
          const point = { bubbles: true, cancelable: true, view: window, clientX: rect.x + rect.width / 2, clientY: rect.y + rect.height / 2 };
          el.dispatchEvent(new PointerEvent("pointerdown", point));
          el.dispatchEvent(new MouseEvent("mousedown", point));
          el.focus?.();
          el.dispatchEvent(new PointerEvent("pointerup", point));
          el.dispatchEvent(new MouseEvent("mouseup", point));
          el.click();
          return (el.innerText || el.getAttribute("aria-label") || el.tagName).replace(/\\s+/g, " ").trim().slice(0, 80);
        `,
      });
      const tab = await browser.waitForLoad({ pageId, timeoutMs: 15000 });
      return text(`Clicked ${JSON.stringify(clicked)}.\n${describeTab(tab)}`);
    },
  },

  type: {
    description: "Types text into a field, replacing what's there unless append is true. Set submit to press Return afterwards (submits the field's form).",
    input: {
      ...TARGET_PROPS,
      text: { type: "string", description: "The text to type." },
      append: { type: "boolean", description: "Add to the field's current text instead of replacing it." },
      submit: { type: "boolean", description: "Press Return afterwards." },
      ...TAB_ID,
    },
    required: ["text"],
    async run({ ref, selector, text: value, append, submit, pageId }, browser) {
      await browser.eval({
        pageId,
        args: { ref: ref || "", selector: selector || "", value: String(value ?? ""), append: !!append, submit: !!submit },
        code: FIND_ELEMENT + `
          el.scrollIntoView({ block: "center" });
          el.focus();
          if (el.isContentEditable) {
            if (!append) document.execCommand("selectAll");
            document.execCommand("insertText", false, value);
          } else if ("value" in el) {
            const proto = el instanceof HTMLTextAreaElement ? HTMLTextAreaElement.prototype
              : el instanceof HTMLSelectElement ? HTMLSelectElement.prototype : HTMLInputElement.prototype;
            const setter = Object.getOwnPropertyDescriptor(proto, "value")?.set;
            const next = append ? el.value + value : value;
            setter ? setter.call(el, next) : (el.value = next);
            el.dispatchEvent(new InputEvent("input", { bubbles: true, inputType: "insertText", data: value }));
            el.dispatchEvent(new Event("change", { bubbles: true }));
          } else {
            throw new Error("That element isn't a text field.");
          }
          if (submit) {
            const keyInit = { key: "Enter", code: "Enter", keyCode: 13, which: 13, bubbles: true, cancelable: true };
            const proceed = el.dispatchEvent(new KeyboardEvent("keydown", keyInit));
            el.dispatchEvent(new KeyboardEvent("keypress", keyInit));
            el.dispatchEvent(new KeyboardEvent("keyup", keyInit));
            if (proceed && el.form) el.form.requestSubmit ? el.form.requestSubmit() : el.form.submit();
          }
          return true;
        `,
      });
      if (!submit) return text("Typed.");
      const tab = await browser.waitForLoad({ pageId, timeoutMs: 15000 });
      return text(`Typed and submitted.\n${describeTab(tab)}`);
    },
  },

  select_option: {
    description: "Chooses an option in a <select> menu, by its visible text or value.",
    input: { ...TARGET_PROPS, option: { type: "string", description: "The option's text or value." }, ...TAB_ID },
    required: ["option"],
    async run({ ref, selector, option, pageId }, browser) {
      const chosen = await browser.eval({
        pageId,
        args: { ref: ref || "", selector: selector || "", option: String(option) },
        code: FIND_ELEMENT + `
          if (!(el instanceof HTMLSelectElement)) throw new Error("That element isn't a menu (<select>).");
          const match = [...el.options].find((o) => o.value === option || o.text.trim() === option.trim());
          if (!match) throw new Error("No option " + JSON.stringify(option) + ". Options: " + [...el.options].map((o) => o.text.trim()).join(", "));
          el.value = match.value;
          el.dispatchEvent(new Event("input", { bubbles: true }));
          el.dispatchEvent(new Event("change", { bubbles: true }));
          return match.text.trim();
        `,
      });
      return text(`Selected ${JSON.stringify(chosen)}.`);
    },
  },

  scroll: {
    description: "Scrolls the page up or down by about a screen, or scrolls an element into view.",
    input: {
      direction: { type: "string", enum: ["down", "up", "top", "bottom"], description: "Where to scroll. Ignored when ref or selector is given." },
      ...TARGET_PROPS,
      ...TAB_ID,
    },
    async run({ direction, ref, selector, pageId }, browser) {
      const position = await browser.eval({
        pageId,
        args: { direction: direction || "down", ref: ref || "", selector: selector || "" },
        code: `
          if (ref || selector) {
            ${FIND_ELEMENT}
            el.scrollIntoView({ block: "center" });
          } else {
            const step = window.innerHeight * 0.85;
            const y = direction === "top" ? 0 : direction === "bottom" ? document.documentElement.scrollHeight
              : window.scrollY + (direction === "up" ? -step : step);
            window.scrollTo({ top: y, behavior: "instant" });
          }
          return { y: Math.round(window.scrollY), height: document.documentElement.scrollHeight, viewport: window.innerHeight };
        `,
      });
      return text(`Scrolled to ${position.y} of ${position.height}px (viewport ${position.viewport}px).`);
    },
  },

  wait_for: {
    description: "Waits until text appears on the page, or an element matching a selector exists.",
    readOnly: true,
    input: {
      text: { type: "string", description: "Text to wait for." },
      selector: { type: "string", description: "A CSS selector to wait for." },
      timeoutMs: { type: "number", description: "How long to wait. Defaults to 10000." },
      ...TAB_ID,
    },
    async run({ text: wanted, selector, timeoutMs, pageId }, browser) {
      const timeout = Math.min(Number(timeoutMs) || 10000, 60000);
      const found = await browser.eval({
        pageId,
        timeoutMs: timeout + 2000,
        args: { wanted: wanted || "", selector: selector || "", timeout },
        code: `
          if (!wanted && !selector) throw new Error("Give text or a selector to wait for.");
          const start = Date.now();
          while (Date.now() - start < timeout) {
            if (selector && document.querySelector(selector)) return true;
            if (wanted && (document.body?.innerText || "").includes(wanted)) return true;
            await new Promise((r) => setTimeout(r, 200));
          }
          return false;
        `,
      });
      return found ? text("Found it.") : { content: [{ type: "text", text: `Not found after ${timeout} ms.` }], isError: true };
    },
  },

  evaluate: {
    description: "Runs JavaScript in a page as the body of an async function: use await, and return a JSON-serializable value. Runs apart from the page's own scripts unless world is \"page\".",
    input: {
      code: { type: "string", description: "The function body, e.g. `return document.title`." },
      world: { type: "string", enum: ["isolated", "page"], description: "\"page\" shares the page's globals. Defaults to \"isolated\"." },
      ...TAB_ID,
    },
    required: ["code"],
    async run({ code, world, pageId }, browser) {
      const value = await browser.eval({ pageId, code: String(code), world: world === "page" ? "page" : "isolated", timeoutMs: 30000 });
      return value === null || value === undefined ? text("(no value returned)") : json(value);
    },
  },

  screenshot: {
    description: "Captures what a tab shows as an image.",
    readOnly: true,
    input: {
      ...TAB_ID,
      maxWidth: { type: "number", description: "Scale the image down to this width in pixels. Defaults to 1280." },
    },
    async run({ pageId, maxWidth }, browser) {
      const shot = await browser.screenshot({ pageId, maxWidth: Number(maxWidth) || 1280 });
      return { content: [{ type: "image", data: shot.data, mimeType: shot.mimeType }] };
    },
  },

  console_messages: {
    description: "Returns the latest console messages from pages in a window (newest last).",
    readOnly: true,
    input: {
      level: { type: "string", enum: ["log", "info", "warn", "error", "debug"], description: "Only messages of this level." },
      limit: { type: "number", description: "How many to return. Defaults to 50." },
      ...TAB_ID,
    },
    async run({ level, limit, pageId }, browser) {
      const messages = await browser.console({ level, limit: Number(limit) || 50, pageId });
      if (messages.length === 0) return text("No console messages.");
      return text(messages.map((m) => `[${m.level}] ${m.message}${m.url ? `  (${m.url})` : ""}`).join("\n"));
    },
  },
};

// MARK: - MCP over HTTP

/** @param {string} origin */
const isLoopbackOrigin = (origin) => {
  const match = /^[a-z][a-z0-9+.-]*:\/\/(\[[^\]]+\]|[^:/]+)/i.exec(origin);
  const host = match ? match[1].toLowerCase() : "";
  return host === "localhost" || host === "127.0.0.1" || host === "[::1]";
};

/** Compares in time independent of where the strings differ. @param {string} a @param {string} b */
const sameSecret = (a, b) => {
  let diff = a.length === b.length ? 0 : 1;
  for (let i = 0; i < Math.max(a.length, b.length); i++) diff |= (a.charCodeAt(i) || 0) ^ (b.charCodeAt(i) || 0);
  return diff === 0;
};

/** @param {any} id @param {number} code @param {string} message */
const rpcError = (id, code, message) => ({ jsonrpc: "2.0", id, error: { code, message } });

/** Wraps whatever a tool returned as an MCP CallToolResult. @param {any} value */
const toolResult = (value) => {
  if (value && typeof value === "object" && Array.isArray(value.content)) return value;
  return text(typeof value === "string" ? value : JSON.stringify(value, null, 2));
};

export default defineAddon({
  name: "MCPServer",
  version: "1.2.0",
  title: "MCP Server",
  icon: "terminal",
  summary: "Let any local MCP client control pages and take screenshots. Manage per-client tokens at browser://mcp.",
  provides: { agentConnection: "1.2.0" },
  contracts: { agentConnection: {
    schema: "agent-connection/1", initial: {}, actions: [],
    packageQueries: ["configuration"], packageActions: ["createToken", "rotateToken", "revokeToken"],
  } },
  permissions: ["browser", `serve:${PORT}`, "sqlite"],

  async setup({ kernel }) {
    const browser = kernel.browser;
    const db = await kernel.sqlite.open("connection");
    await db.exec("CREATE TABLE IF NOT EXISTS addon_kv(namespace TEXT,key TEXT,value TEXT,updated_at REAL,PRIMARY KEY(namespace,key))", []);
    // Migrate existing tokens from the legacy `claudeCode` namespace without overwriting newer entries.
    try {
      await db.exec(
        "INSERT OR IGNORE INTO addon_kv (namespace, key, value, updated_at) " +
          "SELECT ?, key, value, updated_at FROM addon_kv WHERE namespace = ? AND (key = 'token' OR key LIKE 'token.%')",
        [NAMESPACE, LEGACY_NAMESPACE]
      );
    } catch { /* Memory-only test stubs ignore migration SQL. */ }

    /** @param {string} key */
    const kvGet = async (key) => {
      const result = await db.query("SELECT value FROM addon_kv WHERE namespace = ? AND key = ?", [NAMESPACE, key], 1);
      const raw = result.rows[0]?.value;
      if (typeof raw !== "string") return null;
      try { return JSON.parse(raw); } catch { return raw; }
    };
    /** @param {string} key @param {any} value */
    const kvSet = (key, value) =>
      db.exec(
        "INSERT INTO addon_kv (namespace, key, value, updated_at) VALUES (?, ?, ?, ?) " +
          "ON CONFLICT(namespace, key) DO UPDATE SET value = excluded.value, updated_at = excluded.updated_at",
        [NAMESPACE, key, JSON.stringify(value), kernel.now()]
      );

    /** @param {any} input @param {{ allowShared?: boolean }} [options] */
    const parseClient = (input, { allowShared = false } = {}) => {
      const rawId = typeof input === "string"
        ? input
        : input && typeof input === "object"
          ? String(input.id ?? input.title ?? "")
          : "";
      const rawTitle = input && typeof input === "object" && typeof input.title === "string"
        ? input.title.trim().slice(0, 64)
        : typeof input === "string" ? input.trim().slice(0, 64) : "";
      const id = rawId.trim().toLowerCase().replace(/[^a-z0-9._-]+/g, "-").replace(/^-+|-+$/g, "");
      if (allowShared && id === "shared") return { id: "shared", key: "token", title: "" };
      if (id === "shared") throw Error("Choose a client");
      if (!id || id.length > 48 || !/^[a-z0-9][a-z0-9._-]*$/.test(id) || RESERVED_CLIENT_IDS.has(id)) {
        throw Error("Invalid MCP client name");
      }
      return { id, key: "token." + id, title: PRESET_CLIENT_IDS.has(id) ? "" : (rawTitle || id) };
    };
    const freshToken = () => (kernel.uuid() + kernel.uuid()).replace(/-/g, "");

    /** @returns {Promise<Record<string, string>>} */
    const readClients = async () => {
      const stored = await kvGet("clients");
      if (!stored || typeof stored !== "object" || Array.isArray(stored)) return {};
      /** @type {Record<string, string>} */
      const out = {};
      for (const [id, title] of Object.entries(stored)) {
        if (typeof title === "string" && title.trim() && !PRESET_CLIENT_IDS.has(id)) out[id] = title.trim().slice(0, 64);
      }
      return out;
    };

    // Query all issued client tokens on each request so revocations take effect immediately.
    const readTokens = async () => {
      const { rows } = await db.query(
        "SELECT key, value FROM addon_kv WHERE namespace = ? AND (key = 'token' OR key LIKE 'token.%')",
        [NAMESPACE], 256
      );
      /** @type {Record<string, string>} */
      const tokens = {};
      for (const row of rows) {
        if (typeof row?.key !== "string" || typeof row?.value !== "string") continue;
        const client = row.key === "token" ? "shared" : row.key.startsWith("token.") ? row.key.slice(6) : "";
        if (!client) continue;
        try {
          const value = JSON.parse(row.value);
          if (typeof value === "string" && value.length >= 32) tokens[client] = value;
        } catch { /* An unreadable entry cannot authorize a request. */ }
      }
      return tokens;
    };
    const configuration = async () => {
      const [server, tokens, clients] = await Promise.all([kvGet("server"), readTokens(), readClients()]);
      return { server, tokens, clients, token: tokens.shared };
    };

    /** Answers one JSON-RPC message, or returns null for a notification or a client's response. @param {any} message */
    const answer = async (message) => {
      if (!message || typeof message.method !== "string") return null;
      if (message.id === undefined || message.id === null) return null;
      const { id, method } = message;
      const params = message.params || {};
      try {
        switch (method) {
          case "initialize": {
            const requested = String(params.protocolVersion || "");
            return {
              jsonrpc: "2.0",
              id,
              result: {
                protocolVersion: PROTOCOL_VERSIONS.includes(requested) ? requested : PROTOCOL_VERSIONS[0],
                capabilities: { tools: { listChanged: false } },
                serverInfo: { name: "aria", title: "Aria Browser", version: "1.2.0" },
                instructions: INSTRUCTIONS,
              },
            };
          }
          case "ping":
            return { jsonrpc: "2.0", id, result: {} };
          case "tools/list":
            return {
              jsonrpc: "2.0",
              id,
              result: {
                tools: Object.entries(TOOLS).map(([name, tool]) => ({
                  name,
                  description: tool.description,
                  inputSchema: { type: "object", properties: tool.input || {}, ...(tool.required ? { required: tool.required } : {}) },
                  annotations: { readOnlyHint: !!tool.readOnly, openWorldHint: true },
                })),
              },
            };
          case "tools/call": {
            const tool = TOOLS[params.name];
            if (!tool) return rpcError(id, -32602, `Unknown tool "${params.name}".`);
            try {
              return { jsonrpc: "2.0", id, result: toolResult(await tool.run(params.arguments || {}, browser)) };
            } catch (error) {
              const reason = String(error && error.message ? error.message : error);
              kernel.log.warn(`${params.name}: ${reason}`);
              return { jsonrpc: "2.0", id, result: { content: [{ type: "text", text: reason }], isError: true } };
            }
          }
          case "resources/list":
            return { jsonrpc: "2.0", id, result: { resources: [] } };
          case "prompts/list":
            return { jsonrpc: "2.0", id, result: { prompts: [] } };
          default:
            return rpcError(id, -32601, `Method not found: ${method}`);
        }
      } catch (error) {
        return rpcError(id, -32603, String(error && error.message ? error.message : error));
      }
    };

    /** @param {{ method: string, path: string, headers: Record<string, string>, body: string }} request */
    const handle = async (request) => {
      if (request.path !== "/mcp" && request.path !== "/mcp/") return { status: 404, body: "Not found" };
      // Web pages can reach localhost too; only accept requests from no origin (CLIs) or a local one.
      if (request.headers.origin && !isLoopbackOrigin(request.headers.origin)) return { status: 403, body: "Forbidden origin" };
      const authorization = request.headers.authorization || "";
      const tokens = await readTokens();
      if (!Object.values(tokens).some(value => sameSecret(authorization, `Bearer ${value}`))) {
        return {
          status: 401,
          headers: { "WWW-Authenticate": "Bearer" },
          body: "Missing or wrong token. Open browser://mcp in Aria to set up your client.",
        };
      }
      // No server-sent stream and no sessions, so only POST.
      if (request.method !== "POST") return { status: 405, headers: { Allow: "POST" }, body: "" };

      let message;
      try {
        message = JSON.parse(request.body);
      } catch {
        return { status: 200, body: rpcError(null, -32700, "Parse error") };
      }
      if (Array.isArray(message)) {
        const replies = (await Promise.all(message.map(answer))).filter(Boolean);
        return replies.length ? { status: 200, body: replies } : { status: 202, body: "" };
      }
      const reply = await answer(message);
      return reply ? { status: 200, body: reply } : { status: 202, body: "" };
    };

    const url = `http://127.0.0.1:${PORT}/mcp`;
    let server = null;
    try {
      server = await kernel.http.serve({ port: PORT }, handle);
      await kvSet("server", { url, status: "listening", error: null, since: kernel.now() });
      kernel.log.info(`MCP server listening at ${url}. Manage clients at browser://mcp.`);
    } catch (error) {
      const reason = String(error && error.message ? error.message : error);
      await kvSet("server", { url, status: "failed", error: reason, since: kernel.now() });
      kernel.log.error(`MCP server couldn't start: ${reason}`);
    }

    return {
      agentConnection: {
        configuration,
        async createToken(client) {
          const { id, key, title } = parseClient(client);
          // A second open setup page must not replace an already issued token.
          await db.exec("INSERT OR IGNORE INTO addon_kv (namespace, key, value, updated_at) VALUES (?, ?, ?, ?)",
            [NAMESPACE, key, JSON.stringify(freshToken()), kernel.now()]);
          if (title) {
            const clients = await readClients();
            if (clients[id] !== title) {
              clients[id] = title;
              await kvSet("clients", clients);
            }
          }
          return configuration();
        },
        async rotateToken(client) {
          // Older setup pages send null for the original shared token.
          const { key } = parseClient(client ?? "shared", { allowShared: true });
          await kvSet(key, freshToken());
          return configuration();
        },
        async revokeToken(client) {
          const { id, key } = parseClient(client, { allowShared: true });
          await db.exec("DELETE FROM addon_kv WHERE namespace = ? AND key = ?", [NAMESPACE, key]);
          const clients = await readClients();
          if (id in clients) {
            delete clients[id];
            await kvSet("clients", clients);
          }
          return configuration();
        },
      },
      async teardown() {
        server?.close();
        await kvSet("server", { url, status: "stopped", error: null, since: kernel.now() });
      },
    };
  },
});
