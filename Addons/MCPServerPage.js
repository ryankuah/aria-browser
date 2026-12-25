// @ts-check
/// <reference path="../aria.d.ts" />

// General MCP Server setup page (`browser://mcp`). Only this package receives
// credentials; never include raw tokens in rendered labels or action payloads.
const presets = [
  { id: "codex", title: "Codex", copy: "Copy TOML",
    hint: "Add or replace the aria section in ~/.codex/config.toml. Start a new session and check /mcp." },
  { id: "claude", title: "Claude Code", copy: "Copy Command",
    hint: "Run the command in Terminal for your user account. If aria already exists, remove that entry first. Check /mcp in Claude Code." },
  { id: "cursor", title: "Cursor", copy: "Copy JSON",
    hint: "Merge the aria entry into mcpServers in ~/.cursor/mcp.json. Enable Aria in Cursor’s MCP settings." },
  { id: "vscode", title: "VS Code", copy: "Copy JSON",
    hint: "Open the user MCP configuration in VS Code. Merge the aria entry into servers and start Aria." },
  { id: "t3", title: "T3 Code", copy: "Copy Header Value",
    hint: "Add an HTTP MCP server named aria using the URL above. Add an Authorization header and paste the copied value." },
  { id: "other", title: "Other MCP client", copy: "Copy Header Value",
    hint: "Choose Streamable HTTP and use the URL above. Copy the MCP JSON snippet or the Authorization header value." },
  { id: "shared", title: "Existing shared token", copy: "",
    hint: "Older connections still use this token. Set up a separate token for each client before revoking it." },
];
const presetIDs = new Set(presets.map(p => p.id));

/** @param {string} client @param {string} url @param {string} token @param {"default" | "json" | "header"} [format] */
const setupText = (client, url, token, format = "default") => {
  const authorization = "Bearer " + token;
  const http = { url, headers: { Authorization: authorization } };
  if (format === "json") return JSON.stringify({ mcpServers: { aria: http } }, null, 2);
  if (format === "header") return authorization;
  switch (client) {
    case "codex":
      return `[mcp_servers.aria]\nurl = "${url}"\nhttp_headers = { Authorization = "${authorization}" }\n`;
    case "claude":
      return `claude mcp add --transport http --scope user aria ${url} --header "Authorization: ${authorization}"`;
    case "cursor":
      return JSON.stringify({ mcpServers: { aria: http } }, null, 2);
    case "vscode":
      return JSON.stringify({ servers: { aria: { type: "http", ...http } } }, null, 2);
    default:
      return authorization;
  }
};

/** @typedef {{server?: {url: string, status: string, error?: string}, tokens?: Record<string, string>, clients?: Record<string, string>}} Connection */
/** @param {Local} local */
const connectionOf = local => /** @type {Connection} */ (local.connection || {});

/** @param {string} raw */
const slugifyClient = raw => raw.trim().toLowerCase().replace(/[^a-z0-9._-]+/g, "-").replace(/^-+|-+$/g, "");

/** @param {string} label @param {string} symbol @param {Action} action @param {string} [color] */
const control = (label, symbol, action, color = "primary") => button({
  label, icon: symbol, action, color, weight: "medium", size: 12,
  background: color + "/0.08", hoverBackground: color + "/0.15", cornerRadius: 7, padding: [10, 6],
});

export default defineComponent({
  name: "MCPServerPage",
  version: "1.2.0",
  title: "MCP Server",
  icon: "terminal",
  summary: "Connect any local MCP client and manage per-client tokens for Aria.",
  group: "Pages",
  opensAs: "page",
  route: "mcp",
  services: { agentConnection: "^1.1" },
  local: { expanded: "", copied: "", confirm: "", newClient: "" },
  onOpen: sdk.service("agentConnection").configuration(null, "connection"),

  render: (props, state, local) => {
    const { server, tokens, clients: customLabels } = connectionOf(local);
    const listening = server?.status === "listening";
    const status = listening ? "Listening" : server?.status === "failed" ? "Not running" : server ? "Stopped" : "Loading";
    const url = server?.url;

    const customIDs = Object.keys(tokens || {}).filter(id => !presetIDs.has(id)).sort();
    const customTargets = customIDs.map(id => ({
      id,
      title: customLabels?.[id] || id,
      copy: "Copy MCP JSON",
      custom: true,
      hint: "Choose Streamable HTTP with the URL above, or merge the copied MCP JSON entry into your client’s MCP config.",
    }));
    const allTargets = [
      ...presets.filter(({ id }) => id !== "shared" || tokens?.shared).map(p => ({ ...p, custom: false })),
      ...customTargets,
    ];
    const draftName = String(local.newClient || "").trim();
    const draftSlug = slugifyClient(draftName);
    const canAddCustom = Boolean(tokens) && Boolean(draftSlug) && !["server", "shared", "clients"].includes(draftSlug);

    return scroll([
      column([
        row([
          text("MCP Server", { size: 22, weight: "bold" }),
          text(status, { size: 12, weight: "medium", color: listening ? "green" : "secondary" }),
          spacer(),
          control("Refresh", "arrow.clockwise", aria => {
            aria.set({ copied: "", confirm: "" });
            aria.service("agentConnection").configuration(null, "connection");
          }),
        ], { align: "center" }),
        server?.error ? text(server.error, { color: "orange", lineLimit: 4 }) : null,
        url ? row([
          text(url, { size: 12, monospaced: true, grow: true }),
          control(local.copied === "url" ? "Copied" : "Copy URL", "doc.on.doc", aria => {
            aria.copy(url);
            aria.set("copied", "url");
          }),
        ], { padding: [12, 9], background: "primary/0.04", cornerRadius: 10, align: "center" }) : null,
        text("Clients on this Mac can read and control pages and take screenshots. Each client gets its own bearer token—keep copied credentials private.", {
          size: 12, color: "secondary", lineLimit: 3,
        }),
        row([
          textField({
            bind: "newClient",
            placeholder: "Add any MCP client (e.g. Windsurf, Zed, Antigravity)…",
            size: 12,
            padding: [10, 7],
            background: "primary/0.06",
            cornerRadius: 8,
            grow: true,
          }),
          button({
            label: "Add Client",
            icon: "plus",
            size: 12,
            weight: "medium",
            color: "accent",
            enabled: canAddCustom,
            background: "accent/0.12",
            hoverBackground: "accent/0.2",
            cornerRadius: 8,
            padding: [12, 7],
            action: (aria, _, current) => {
              const title = String(current.newClient || "").trim();
              const id = slugifyClient(title);
              if (!id || ["server", "shared", "clients"].includes(id)) return;
              aria.set({ newClient: "", expanded: id, copied: "", confirm: "" });
              aria.service("agentConnection").createToken({ id, title }, "connection");
            },
          }),
        ], { spacing: 8, align: "center" }),
        column(allTargets.map(({ id, title, copy, hint, custom }) => {
          const issued = Boolean(tokens?.[id]);
          const open = local.expanded === id;
          const shared = id === "shared";
          const confirm = local.confirm === "revoke" || local.confirm === "rotate" ? local.confirm : "";
          /** @param {string} method @returns {ActionFunction} */
          const change = method => aria => {
            aria.set({ confirm: "", copied: "" });
            aria.service("agentConnection")[method](id, "connection");
          };
          return column([
            row([
              text(title, { size: 14, weight: "semibold", grow: true }),
              issued ? text("Token issued", { color: "secondary", size: 12 }) : null,
              button({
                label: open ? "Close" : issued ? "Manage" : "Set Up",
                icon: open ? "chevron.up" : "chevron.down", size: 11, color: "accent",
                enabled: Boolean(tokens), padding: [8, 5], hoverBackground: "accent/0.1",
                action: aria => aria.set({ expanded: open ? "" : id, copied: "", confirm: "" }),
              }),
            ], { align: "center" }),
            open ? text(hint, { size: 12, color: "secondary", lineLimit: 5 }) : null,
            !open ? null : !issued ? control("Create Token", "key", change("createToken"), "accent")
              : confirm ? column([
                text(shared ? "Every client using the shared token will lose access."
                  : `The current ${title} token will stop working immediately.`, { size: 12, color: "orange" }),
                row([
                  control("Cancel", "xmark", set("confirm", "")),
                  confirm === "rotate" ? control("Replace Token", "arrow.triangle.2.circlepath", change("rotateToken"), "orange")
                    : control("Revoke Token", "trash", change("revokeToken"), "red"),
                ]),
              ]) : row([
                !shared && url ? control(local.copied === id ? "Copied" : copy, "doc.on.doc", (aria, _, current) => {
                  const token = connectionOf(current).tokens?.[id];
                  if (!token) return;
                  aria.copy(setupText(id, url, token, custom ? "json" : "default"));
                  aria.set("copied", id);
                }, "accent") : null,
                (custom || id === "other") && url ? control(
                  local.copied === id + ":alt" ? "Copied" : custom ? "Copy Header Value" : "Copy MCP JSON",
                  "doc.on.doc",
                  (aria, _, current) => {
                    const token = connectionOf(current).tokens?.[id];
                    if (!token) return;
                    aria.copy(setupText(id, url, token, custom ? "header" : "json"));
                    aria.set("copied", id + ":alt");
                  }
                ) : null,
                !shared ? control("Replace", "arrow.triangle.2.circlepath", set("confirm", "rotate")) : null,
                control("Revoke", "trash", set("confirm", "revoke"), "red"),
              ]),
          ], { spacing: 10, padding: [14, 11], border: open ? "accent/0.45" : "primary/0.1", cornerRadius: 10 });
        }), { spacing: 8 }),
      ], { spacing: 16, padding: [30, 32], maxWidth: 720 }),
    ]);
  },
});
