// @ts-check
/// <reference path="../aria.d.ts" />

// Setup page for the Claude Code add-on, at browser://claude-code.
// Reads the server status and token ClaudeCode.js keeps in the add-on key/value store ("claudeCode").

const NAMESPACE = "claudeCode";

/** A 64-character hex token. */
const newToken = () => {
  const bytes = new Uint8Array(32);
  if (globalThis.crypto && typeof globalThis.crypto.getRandomValues === "function") {
    globalThis.crypto.getRandomValues(bytes);
  } else {
    for (let i = 0; i < bytes.length; i++) bytes[i] = Math.floor(Math.random() * 256);
  }
  return Array.from(bytes, (b) => b.toString(16).padStart(2, "0")).join("");
};

/** @param {BrowserState} state */
const setupOf = (state) => {
  const kv = state.db.kv[NAMESPACE] || {};
  const server = /** @type {{ url?: string, status?: string, error?: string | null } | undefined} */ (kv.server || undefined);
  const token = typeof kv.token === "string" ? kv.token : "";
  const url = server?.url || "http://127.0.0.1:47823/mcp";
  const command = token
    ? `claude mcp add --transport http --scope user aria ${url} --header "Authorization: Bearer ${token}"`
    : "";
  return { server, token, url, command };
};

/** @param {string} label @param {string} tint */
const pill = (label, tint) =>
  text(label, { size: 11, weight: "semibold", color: tint, background: `${tint}/0.14`, padding: [7, 2], cornerRadius: 6 });

/** @param {number} n @param {string} title @param {string} detail */
const step = (n, title, detail) =>
  row([
    text(String(n), { size: 12, weight: "bold", color: "secondary", width: 22, height: 22, background: "primary/0.08", cornerRadius: 11 }),
    column([
      text(title, { size: 13, weight: "semibold" }),
      text(detail, { size: 12, color: "secondary", lineLimit: 4 }),
    ], { spacing: 2, grow: true }),
  ], { spacing: 10 });

export default defineComponent({
  name: "ClaudeCodePage",
  title: "Claude Code",
  icon: "terminal",
  summary: "Connect Claude Code to Aria's MCP server.",
  group: "Pages",
  opensAs: "page",
  route: "claude-code",
  uses: ["db"],
  local: { copied: false },
  onOpen: run("refreshDatabase"),

  render: (props, state, local) => {
    const { server, command, url } = setupOf(state);
    const status = server?.status || "unknown";
    const statusPill =
      status === "listening" ? pill("Listening", "green")
      : status === "failed" ? pill("Not running", "orange")
      : pill(status === "stopped" ? "Stopped" : "Waiting", "gray");

    return scroll([
      column([
        row([
          layers([icon("terminal", { size: 22, color: "accent" })], {
            align: "center", width: 46, height: 46, cornerRadius: 12, background: "accent/0.12",
          }),
          column([
            row([text("Claude Code", { size: 22, weight: "bold" }), statusPill], { spacing: 10, align: "center" }),
            text(`MCP server at ${url}. Only this Mac can connect, and only with your token.`, { size: 12.5, color: "secondary", lineLimit: 3 }),
          ], { spacing: 3, grow: true }),
        ], { spacing: 14, align: "center" }),

        server?.error ? text(server.error, { size: 12, color: "orange", lineLimit: 4 }) : null,

        column([
          step(1, "Add Aria to Claude Code", "Copy this command and run it in Terminal. It adds Aria for every project."),
          text(command || "Waiting for the Claude Code add-on to create a token…", {
            size: 11.5, monospaced: true, color: "secondary", lineLimit: 6, truncate: "middle",
            background: "primary/0.05", border: "primary/0.1", cornerRadius: 8, padding: [10, 8],
          }),
          row([
            button({
              label: local.copied ? "Copied" : "Copy Command",
              icon: local.copied ? "checkmark" : "doc.on.doc",
              weight: "semibold",
              color: "white",
              background: "accent",
              hoverBackground: "accent/0.86",
              cornerRadius: 9,
              padding: [14, 7],
              enabled: Boolean(command),
              action: (aria, state) => {
                const { command } = setupOf(state);
                if (!command) return;
                aria.copy(command);
                aria.set("copied", true);
              },
            }),
            button({
              label: "New Token",
              icon: "key",
              background: "primary/0.08",
              hoverBackground: "primary/0.14",
              cornerRadius: 9,
              padding: [12, 7],
              help: "Agents set up with the old token stop working until you add Aria again.",
              action: (aria) => {
                aria.db.set(NAMESPACE, "token", newToken());
                aria.set("copied", false);
              },
            }),
            button({
              label: "Refresh",
              icon: "arrow.clockwise",
              background: "primary/0.08",
              hoverBackground: "primary/0.14",
              cornerRadius: 9,
              padding: [12, 7],
              action: sdk.db.refresh(),
            }),
          ], { spacing: 8 }),
          step(2, "Check the connection", "In Claude Code, run /mcp. Aria should show as connected, with tools such as list_tabs, snapshot and screenshot."),
          step(3, "Make it yours", "The tools live in ClaudeCode.js in your profile's Addons folder. Add or change one, save, and reconnect."),
        ], { spacing: 14, padding: 18, background: "primary/0.03", border: "primary/0.08", cornerRadius: 14 }),
      ], { spacing: 18, padding: [32, 36], maxWidth: 720 }),
    ]);
  },
});
