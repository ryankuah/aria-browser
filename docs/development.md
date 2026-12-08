# Development and releases

## Build

Open `Browser.xcodeproj` in Xcode 26 or newer and run the `Browser` scheme. Select your development signing team if needed.

## Add-on catalog

Feature add-ons live in [`Addons/`](../Addons) and are downloaded by installed copies of Aria from the `main` branch. After editing any file there, or `Addons/features.json`, regenerate and sign the catalog:

```sh
node scripts/addon-catalog.mjs build    # needs signing/addon-catalog-ed25519.key or ARIA_ADDON_CATALOG_KEY
node scripts/addon-catalog.mjs verify
```

Commit the add-on files, `Addons/catalog.json(.sig)` and `Browser/Resources/PanelDefaults/catalog-snapshot.json(.sig)` together. Pushing to `main` publishes them to every installed copy. Each file's `minAppVersion` comes from `features.json` (`minAppVersion`, or `fileOverrides`), so raise it when an add-on needs a newer kernel. Keep a secure backup of the catalog signing key: installed copies only accept catalogs signed with the key whose public half is `AriaAddonCatalogPublicKey` in `Browser/Info.plist`.

To test against a local catalog, run Aria with `ARIA_ADDON_CATALOG_URL=file:///path/to/repo/Addons/`.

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
