// @ts-check
/// <reference path="../aria.d.ts" />

// Quick password panel using Aria's `sdk.passwords` capability.
// - Passwords stay encrypted in the profile's database; only login metadata is exposed in `state.passwords`.
// - Aria itself fills sign-in fields and offers to save logins (Settings › Page Content).
// - Press ⌘⇧P to fill (exact origin match only), copy, add, or delete saved logins.

/** @param {string} rawInput */
const normalizeSiteOrigin = (rawInput) => {
  const raw = rawInput.trim();
  if (!raw) return null;
  const withScheme = /^https?:\/\//i.test(raw) ? raw : "https://" + raw;
  const match = withScheme.match(/^(https?):\/\/([^/?#]+)/i);
  if (!match) return null;
  const scheme = match[1].toLowerCase();
  const authority = match[2].toLowerCase();
  return scheme + "://" + authority;
};

/** @param {PasswordItem} item @param {boolean} canFill */
const credentialRow = (item, canFill) => {
  const siteLabel = item.displayHost || item.origin;
  return row([
    layers([icon("key.fill", { size: 13, color: canFill ? "accent" : "secondary" })], {
      align: "center",
      width: 30,
      height: 30,
      cornerRadius: 8,
      background: canFill ? "accent/0.16" : "primary/0.07",
    }),
    column([
      text(item.username || "(no username)", { size: 13, weight: "semibold", lineLimit: 1 }),
      text(siteLabel, { size: 11, color: "secondary", lineLimit: 1, truncate: "middle" }),
    ], { spacing: 2, grow: true }),
    canFill
      ? button({
          label: "Fill",
          weight: "semibold",
          color: "white",
          background: "accent",
          hoverBackground: "accent/0.86",
          cornerRadius: 7,
          padding: [10, 5],
          action: (aria) => {
            aria.passwords.fill(item.id);
            aria.components.close();
          },
        })
      : null,
    button({
      icon: "doc.on.doc",
      size: 12,
      help: "Copy Password",
      background: "primary/0.08",
      hoverBackground: "primary/0.14",
      cornerRadius: 7,
      padding: [7, 6],
      action: sdk.passwords.copyPassword(item.id),
    }),
    button({
      icon: "trash",
      size: 12,
      color: "red",
      help: "Delete Login",
      background: "red/0.1",
      hoverBackground: "red/0.18",
      cornerRadius: 7,
      padding: [7, 6],
      action: sdk.passwords.remove(item.id),
    }),
  ], {
    spacing: 8,
    padding: [10, 8],
    cornerRadius: 10,
    background: "primary/0.05",
    border: "primary/0.07",
    align: "center",
    menu: [
      canFill ? { label: "Fill on Page", icon: "key.fill", action: sdk.passwords.fill(item.id) } : null,
      item.username
        ? { label: "Copy Username", icon: "person", action: sdk.passwords.copyUsername(item.id) }
        : null,
      { label: "Copy Password", icon: "doc.on.doc", action: sdk.passwords.copyPassword(item.id) },
      "divider",
      { label: "Delete Login", icon: "trash", destructive: true, action: sdk.passwords.remove(item.id) },
    ],
  });
};

export default defineComponent({
  name: "PasswordManager",
  group: "Passwords",
  title: "Password manager",
  icon: "key.fill",
  summary: "A quick panel to fill, copy, add or delete saved logins. Aria fills sign-in fields and offers to save logins on its own.",
  opensAs: "overlay",
  alwaysOpen: false,
  uses: ["passwords"],
  activate: [shortcut("cmd+shift+p")],
  width: 460,
  height: 520,
  scrim: "dim",
  align: "top",
  transition: "scale",
  background: "glass",
  cornerRadius: 14,
  border: "outline",
  local: {
    search: "",
    adding: false,
    newSite: "",
    newUsername: "",
    newPassword: "",
  },
  onOpen: sdk.passwords.refresh(),
  render: (_props, state, local) => {
    const pwState = state.passwords;
    const all = pwState?.items ?? [];
    const currentOrigin = pwState?.currentOrigin ?? null;
    const matchingIdSet = new Set(pwState?.matchingIds ?? []);
    const search = String(local.search ?? "").trim().toLowerCase();
    const adding = Boolean(local.adding);

    const filtered = search
      ? all.filter((item) =>
          item.displayHost.toLowerCase().includes(search) ||
          item.host.toLowerCase().includes(search) ||
          item.username.toLowerCase().includes(search) ||
          item.origin.toLowerCase().includes(search)
        )
      : all;

    const matchingSite = currentOrigin
      ? filtered.filter((item) => matchingIdSet.has(item.id))
      : [];
    const otherLogins = filtered.filter((item) => !matchingIdSet.has(item.id));

    return column([
      row([
        icon("key.fill", { size: 15, color: "accent" }),
        text("Passwords", { size: 15, weight: "semibold", grow: true }),
        button({
          label: adding ? "Cancel" : "Add",
          icon: adding ? "xmark" : "plus",
          background: "primary/0.08",
          hoverBackground: "primary/0.14",
          cornerRadius: 7,
          padding: [9, 5],
          action: (aria) => {
            aria.set({
              adding: !adding,
              newSite: !adding ? (currentOrigin || (state.host ? "https://" + state.host : "")) : "",
              newUsername: "",
              newPassword: "",
            });
          },
        }),
        button({ icon: "xmark", size: 11, help: "Close", action: close() }),
      ], { spacing: 8, padding: [14, 12], align: "center" }),
      divider(),

      pwState?.lastError
        ? row([
            icon("exclamationmark.triangle.fill", { size: 12, color: "orange" }),
            text(pwState.lastError, { size: 11, color: "orange", lineLimit: 2, grow: true }),
          ], { spacing: 6, padding: [12, 8], background: "orange/0.12" })
        : null,

      adding
        ? column([
            text("Add Saved Login", { size: 12, weight: "semibold", color: "secondary" }),
            textField({
              bind: "newSite",
              placeholder: "Origin or site (e.g. https://github.com)",
              size: 13,
              padding: [10, 7],
              background: "primary/0.07",
              cornerRadius: 8,
            }),
            textField({
              bind: "newUsername",
              placeholder: "Username or email",
              size: 13,
              padding: [10, 7],
              background: "primary/0.07",
              cornerRadius: 8,
            }),
            textField({
              bind: "newPassword",
              placeholder: "Password",
              secure: true,
              size: 13,
              padding: [10, 7],
              background: "primary/0.07",
              cornerRadius: 8,
            }),
            row([
              spacer(),
              button({
                label: "Save Login",
                weight: "semibold",
                color: "white",
                background: "accent",
                hoverBackground: "accent/0.86",
                cornerRadius: 8,
                padding: [12, 6],
                action: (aria, _state, loc) => {
                  const origin = normalizeSiteOrigin(String(loc.newSite ?? ""));
                  const password = String(loc.newPassword ?? "");
                  const username = String(loc.newUsername ?? "").trim();
                  if (!origin || !password) return;
                  aria.passwords.save({ origin, username, password });
                  aria.set({ adding: false, newSite: "", newUsername: "", newPassword: "" });
                },
              }),
            ]),
          ], { spacing: 8, padding: [14, 12] })
        : null,

      adding ? divider() : null,

      row([
        icon("magnifyingglass", { size: 12, color: "secondary" }),
        textField({
          bind: "search",
          placeholder: "Search saved logins…",
          size: 13,
          autofocus: !adding,
          grow: true,
          onKey: { escape: close() },
        }),
      ], { spacing: 8, padding: [14, 10], align: "center" }),
      divider(),

      filtered.length === 0
        ? column([
            spacer(),
            icon("key.viewfinder", { size: 28, color: "tertiary" }),
            text(all.length === 0 ? "No saved logins yet" : "No matching logins", { size: 13, weight: "medium" }),
            text(
              all.length === 0
                ? "Sign in on any site to get a save prompt, or click Add above."
                : "Try a different site name or username.",
              { size: 11, color: "secondary" }
            ),
            spacer(),
          ], { align: "center", spacing: 6, grow: true, padding: [20, 24] })
        : scroll([
            column([
              matchingSite.length > 0
                ? column([
                    text("This Origin (" + (currentOrigin ?? state.host) + ")", {
                      size: 11,
                      weight: "semibold",
                      color: "secondary",
                    }),
                    ...matchingSite.map((item) => credentialRow(item, true)),
                  ], { spacing: 6 })
                : null,
              otherLogins.length > 0
                ? column([
                    text(matchingSite.length > 0 ? "Other Sites" : "All Saved Logins", {
                      size: 11,
                      weight: "semibold",
                      color: "secondary",
                    }),
                    ...otherLogins.map((item) => credentialRow(item, false)),
                  ], { spacing: 6 })
                : null,
            ], { spacing: 14, padding: [14, 12] }),
          ], { grow: true }),
    ], { spacing: 0, grow: true });
  },
});
