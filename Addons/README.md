# Aria add-on catalog

Installed copies of Aria download the files in this folder when someone picks a feature in setup or in **Settings → Add-ons**. They only accept them through `catalog.json`, which must be signed with the catalog key. Aria never updates a file on its own. It shows **Update available** and waits for the user.

| File | What it is |
| --- | --- |
| `features.json` | The features setup offers and the files each one needs. Edit by hand. |
| `catalog.json`, `catalog.json.sig` | Generated and signed. Each file's version, SHA-256, size, minimum Aria version, contracts and permissions. |
| `*.js` | Service add-ons (`defineAddon`) and UI components (`defineComponent`). |

After changing a package or feature declaration, run `node scripts/addon-catalog.mjs build`, then `verify`, and commit the regenerated catalog and app snapshot along with your changes. See [the add-on architecture](../docs/addon-architecture.md).

The catalog marks Web Pages with `requiredForSetup` so each downloaded layout has a working page. Skip Setup opens the native address field and page without downloading any add-ons. The basic controls (Button, Text, Field, Picker and Divider) are drawn natively by the app, so a profile with no add-ons still has a working window. A file here named after one of them replaces it.

The setup screen groups features by their `system` in `features.json`. Each system uses its `recommended` features when installed, or its explicit `starter` list for an optional system. A feature with no system stays in Settings under Browser components. The catalog resolves `dependencies` when installing, including dependencies in another system. Only use `splitFrom` for choices previously included in an existing package. If the original script also needs an update to stop supplying the old behavior, `splitAt` records its first independent file version. A `providerFor` choice explicitly selects a service when enabled in setup. All catalog presets start with the same `recommended` features from these systems. Each preset’s optional `preview` names the feature IDs occupying its illustrated slots. Starting from scratch uses the native address field and page and starts with no packages.

Give each feature a short `summary` and a `usage` list. Each entry has `text` and can show an SF Symbol with `icon` or shortcuts with `keys`. Use `when` with another feature ID for a tip that depends on both features. The catalog build checks that the documented shortcuts match the feature's scripts. Setup and Settings show the user's remapped shortcuts when available.

The catalog lists shell files and feature groups separately. One feature can install several independent components and services. The browser can also load a local package from an explicit manifest. See [building an add-on](../docs/composition.md) for working examples and [development](../docs/development.md) for running unpublished builds.
