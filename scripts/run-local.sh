#!/bin/bash
# Try this checkout without switching the installed browser's profile or publishing a catalog.
set -euo pipefail
cd "$(dirname "$0")/.."
derived="$PWD/build/local"
mkdir -p "$derived"
node scripts/addon-catalog.mjs verify
bundle=local.aria.development
# Keep the development build out of macOS's list of HTTP and browser:// handlers.
plist="$derived/Local-Info.plist"
cp Browser/Info.plist "$plist"
plutil -remove CFBundleURLTypes "$plist"
plutil -replace CFBundleDisplayName -string "Aria Local" "$plist"
plutil -insert SUEnableAutomaticChecks -bool NO "$plist"
xcodebuild -project Browser.xcodeproj -scheme Browser -configuration Debug \
  -destination "platform=macOS,arch=$(uname -m)" -derivedDataPath "$derived" \
  INFOPLIST_FILE="$plist" PRODUCT_BUNDLE_IDENTIFIER="$bundle" CODE_SIGNING_ALLOWED=NO ENABLE_TESTABILITY=YES \
  build > "$derived/build.log" || { tail -n 35 "$derived/build.log"; exit 1; }
app="$derived/Build/Products/Debug/Aria.app"
[[ $(plutil -extract CFBundleIdentifier raw "$app/Contents/Info.plist") == "$bundle" ]]
export ARIA_ADDON_CATALOG_URL
ARIA_ADDON_CATALOG_URL=$(python3 -c 'import pathlib; print(pathlib.Path("Addons").resolve().as_uri()+"/")')
echo "Aria Local uses $ARIA_ADDON_CATALOG_URL"
if [[ ${1:-} == "--build-only" ]]; then exit 0; fi
exec "$app/Contents/MacOS/Aria"
