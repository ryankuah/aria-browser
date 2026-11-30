# Development and releases

## Build

Open `Browser.xcodeproj` in Xcode 26 or newer and run the `Browser` scheme. Select your development signing team if needed.

## Release

`build-dmg.sh` builds a universal app, exports it with Developer ID signing for Aria and its Sparkle helpers, notarizes and staples the app and DMG, and generates a signed Sparkle feed and `SHA256SUMS.txt`.

The installer uses a 600 × 400 Finder window with a custom cyan/lavender background and fixed drag-to-Applications layout. Packaging requires Python 3.10 or newer; the script installs pinned packaging dependencies in its temporary build directory.

Install a Developer ID Application certificate with its private key in your keychain. Store your notarization credentials once:

```sh
xcrun notarytool store-credentials aria-notary
```

The release Mac also needs the Sparkle Ed25519 signing key in its login Keychain under the account `aria-browser`. Its public key is in `Browser/Info.plist`. Keep a secure backup of the private key. On a replacement Mac, import that key using the pinned Sparkle package’s `bin/generate_keys --account aria-browser -f <backup-file>`. [Sparkle signing documentation](https://sparkle-project.org/documentation/#eddsa-ed25519-signatures)

Increase the marketing version and the build number in Xcode. Sparkle compares build numbers when deciding whether to offer an update. Then run:

```sh
NOTARY_KEYCHAIN_PROFILE=aria-notary ./build-dmg.sh
```

The script prints the DMG path under `build/dmg/run.*/dist/`. Create a draft GitHub Release with a `vX.Y.Z` tag at the matching source commit. Attach the DMG, `appcast.xml`, and `SHA256SUMS.txt` from the same directory, then publish it as the latest stable release. Installed copies read `releases/latest/download/appcast.xml`. The feed points to the signed DMG on its version-specific release.

Optional environment variables: `ARIA_VERSION`, `ARIA_BUILD_NUMBER`, `DEVELOPER_ID_APPLICATION` (certificate name or hash), and `NOTARY_KEYCHAIN_PATH` (for a nondefault keychain).
