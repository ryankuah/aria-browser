// @ts-check
export default defineComponent({
  name: "VaultButton", title: "Open password manager", icon: "key",
  uses: ["pages"], services: { vaultLauncher: "^1" },
  width: 34, height: 32, instanced: true,
  render(_props, { pages }) {
    const page = pages.all.find(item => item.id === pages.focused && !item.internal);
    return button({ icon: "key", help: "Show vault for " + (page?.host || "this site"),
      enabled: Boolean(page?.host && page.url?.startsWith("https://")),
      action: sdk.service("vaultLauncher").present(page?.host || "") });
  },
});
