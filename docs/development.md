# Development and releases

## Build

Open `Browser.xcodeproj` in Xcode 26 or newer and run the `Browser` scheme. Select your development signing team if needed.

To try unpublished add-ons and shells, run `scripts/run-local.sh` from the checkout. It verifies the local catalog, builds Aria Local, and launches with that catalog. It uses a separate `local.aria.development` profile directory and omits URL handler registration. Pass `--build-only` to prepare the build without launching it. Run the script again to supply the catalog URL each time you start the app.

## Add-on catalog

Feature add-ons live in [`Addons/`](../Addons) and are downloaded by installed copies of Aria from the `main` branch. After editing any file there, or `Addons/features.json`, regenerate and sign the catalog:

```sh
node scripts/addon-catalog.mjs build    # needs signing/addon-catalog-ed25519.key or ARIA_ADDON_CATALOG_KEY
node scripts/addon-catalog.mjs verify
```

Commit the add-on files, `Addons/catalog.json(.sig)` and `Browser/Resources/PanelDefaults/catalog-snapshot.json(.sig)` together. Pushing to `main` publishes them to every installed copy. Each file's `minAppVersion` comes from `features.json` (`minAppVersion`, or `fileOverrides`), so raise it when an add-on needs a newer kernel. Keep a secure backup of the catalog signing key: installed copies only accept catalogs signed with the key whose public half is `AriaAddonCatalogPublicKey` in `Browser/Info.plist`.

To test against a local catalog, run Aria with `ARIA_ADDON_CATALOG_URL=file:///path/to/repo/Addons/`.

## Test the platform

Use Node 20 or newer for the JavaScript checks. The native probe runs on a Mac with Xcode, Python 3 and a logged-in desktop session. It builds an unsigned Debug app and uses a unique bundle identifier, a local signed catalog and a loopback WebKit fixture. It does not install Aria or run the agent server.

```sh
node scripts/addon-catalog.mjs verify
node scripts/check-core.mjs
node scripts/test-addons.mjs
ARIA_CORE_ONLY=1 scripts/test-platform.sh
ARIA_SERVICES_ONLY=1 scripts/test-platform.sh
scripts/test-platform.sh
```

To reuse an existing Debug build, set `ARIA_TEST_PRODUCTS` to its absolute `Build/Products/Debug` directory. The probe needs `ENABLE_TESTABILITY=YES` and Xcode's debug dylib.

[Composition and verification](composition.md) explains the frozen code check. The catalog snapshot contains discovery metadata. The check hashes the native app, the SDK and the catalog builder. It reconstructs the baseline using both the package correction hashes and the later service changes in `tests/service-upgrade.json`. The service check runs the core and [provider handoff probe](../tests/ServiceProbe.swift). The full check also installs all three layouts and exercises the browser.

Use `node scripts/check-core.mjs --record` only to start a new reviewed platform baseline. That command also clears both change ledgers. During a package migration record each correction and its original and current SHA-256 values in `tests/core-corrections.json`.

The catalog format in this checkout is schema 2 and the current packages require Aria 2.0.0. Coordinate publishing the application and catalog. Keep a backup of any existing development profile before testing an upgrade. The v15 database schema and v18 layout format change how previous data is read.
For an unpublished catalog, set `ARIA_ADDON_CATALOG_URL` in the Run scheme to the file URL of this checkout's `Addons/` directory. The app otherwise reads the catalog on GitHub, which can differ from the working tree.

### What the checks exercise

The [native probe](../tests/PlatformProbe.swift) runs against the built app module. It sends synthetic events to AppKit and WebKit and uses [loopback pages](../tests/fixtures.py). The [worker tests](../scripts/test-addons.mjs) render components and inspect the actions returned by their handlers. For example, seeing a copy command in a worker test verifies the selected value. The operating system clipboard is outside that test.

| Area | Automated coverage | Remaining release checks |
| --- | --- | --- |
| Core and editor | Empty profile, synthetic packages, scoped fields, nested slots, host ownership, routing, service restart, Safe Mode, external conflicts and recovery | Drag, resize, undo and redo a customized layout while another editor saves changes |
| Classic browser | Signed local install, Sidebar and Top Bar layout fixtures, address input, rapid suggestion keys, bookmarks, Find, zoom, reopen and history | Compare a customized v1 profile copy with the original, including keyboard input methods and menus |
| WebKit and workspaces | ⌘ and ⇧⌘ clicks, target blank, iframe, Option-click routing, pane focus, follower reuse, reference pinning, canvas drag and zoom, six workspace plans with zero through nine pages | Check physical trackpad gestures, fullscreen and multiple displays |
| Data and services | Profile switch and restore, temporary pages, storage isolation, reading-list updates, HTTP download failure and retry, synthetic credential import, sign-up field and video overlays | Exercise OS authentication, a passkey round trip, credential review, Finder actions and production sites with a test account |
| Public services | Independent Spaces provider, extension hooks and contributions, consumer events, private annotations, failed adoption, native ordering, handback, restart and external conflicts | Test a live third-party service with its real storage and external side effects |
| Package controls | Error recovery, console, login controls, activity cards, history paths, tab and download menus, unit conversions and agent tool listing with an in-memory transport | Verify a live authorized agent client, the remote signed catalog, updates and the signed distribution |

## Release

`build-dmg.sh` builds a universal app, exports it with Developer ID signing for Aria and its Sparkle helpers, notarizes and staples the app and DMG, and generates a signed Sparkle feed and `SHA256SUMS.txt`.

The installer uses a 600 × 400 Finder window with a custom cyan/lavender background and fixed drag-to-Applications layout. Packaging requires Python 3.10 or newer; the script installs pinned packaging dependencies in its temporary build directory.

Install a Developer ID Application certificate with its private key in your keychain. Store your notarization credentials once:

```sh
xcrun notarytool store-credentials aria-notary
```

The release Mac also needs the Sparkle Ed25519 signing key in its login Keychain under the account `aria-browser`. Its public key is in `Browser/Info.plist`. Keep a secure backup of the private key. On a replacement Mac, import that key using the pinned Sparkle package’s `bin/generate_keys --account aria-browser -f <backup-file>`. [Sparkle signing documentation](https://sparkle-project.org/documentation/#eddsa-ed25519-signatures)

Run `node scripts/addon-catalog.mjs verify`. Then increase the marketing version and the build number in Xcode. Sparkle compares build numbers when deciding whether to offer an update. Then run:

```sh
NOTARY_KEYCHAIN_PROFILE=aria-notary ./build-dmg.sh
```

The script prints the DMG path under `build/dmg/run.*/dist/`. Create a draft GitHub Release with a `vX.Y.Z` tag at the matching source commit. Attach the DMG, `appcast.xml`, and `SHA256SUMS.txt` from the same directory, then publish it as the latest stable release. Installed copies read `releases/latest/download/appcast.xml`. The feed points to the signed DMG on its version-specific release.

Optional environment variables: `ARIA_VERSION`, `ARIA_BUILD_NUMBER`, `DEVELOPER_ID_APPLICATION` (certificate name or hash), and `NOTARY_KEYCHAIN_PATH` (for a nondefault keychain).
