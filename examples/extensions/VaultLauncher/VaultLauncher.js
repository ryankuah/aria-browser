// @ts-check
// The external desktop companion owns authorization, the CLI and any item selection.
// This example asks it to show its own trusted UI. It cannot read or fill secrets.
export default defineAddon({
  name: "VaultLauncher", version: "1.0.0", title: "Vault launcher",
  permissions: ["net:vault.example.invalid:443"],
  provides: { vaultLauncher: "1.0.0" },
  contracts: { vaultLauncher: {
    schema: "vault-launcher/1", initial: { presented: false },
    actions: ["present"], events: ["presented"],
  } },
  setup({ kernel }) {
    return { vaultLauncher: {
      async present(host, { caller }) {
        if (caller.origin !== "userAction" || typeof host !== "string" ||
            !/^(?:[a-z0-9][a-z0-9-]{0,62}\.)+[a-z]{2,63}$/.test(host) || host.length > 253)
          throw Error("Select a website and click the vault button.");
        const response = await kernel.fetch("https://vault.example.invalid/present", {
          method: "POST", body: { host }, timeoutMs: 1500,
        });
        if (response.status !== 204) throw Error("Companion unavailable.");
        return { state: { presented: true }, event: "presented" };
      },
    } };
  },
});
