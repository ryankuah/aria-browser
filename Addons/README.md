# Aria add-on catalog

Installed copies of Aria download the files in this folder when someone picks a feature in setup or in **Settings → Add-ons**. They only accept them through `catalog.json`, which must be signed with the catalog key. Aria never updates a file on its own. It shows **Update available** and waits for the user.

| File | What it is |
| --- | --- |
| `features.json` | The features setup offers and the files each one needs. Edit by hand. |
| `catalog.json`, `catalog.json.sig` | Generated and signed. Each file's version, SHA-256, size, minimum Aria version, contracts and permissions. |
| `*.js` | Service add-ons (`defineAddon`) and UI components (`defineComponent`). |

After changing a package or feature declaration, run `node scripts/addon-catalog.mjs build`, then `verify`, and commit the regenerated catalog and app snapshot along with your changes. See [the add-on architecture](../docs/addon-architecture.md).

The catalog marks Web Pages with `requiredForSetup` so each downloaded layout has a working page. Skip Setup opens the native address field and page without downloading any add-ons. The basic controls (Button, Text, Field, Picker and Divider) are drawn natively by the app, so a profile with no add-ons still has a working window. A file here named after one of them replaces it.

The catalog lists shell files and feature groups separately. One feature can install several independent components and services. The browser can also load a local package from an explicit manifest. See [building an add-on](../docs/composition.md) for working examples and [development](../docs/development.md) for running unpublished builds.
