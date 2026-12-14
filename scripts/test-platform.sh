#!/bin/bash
# Exercise the real app module, workers, profile storage and WKWebView in an isolated bundle.
set -euo pipefail
cd "$(dirname "$0")/.."
derived="$PWD/build/platform-check/DerivedData"
mkdir -p build/platform-check
if [[ ${ARIA_TEST_PRODUCTS:-} == "" ]]; then
  xcodebuild -project Browser.xcodeproj -scheme Browser -configuration Debug \
    -destination "platform=macOS,arch=$(uname -m)" -derivedDataPath "$derived" \
    CODE_SIGNING_ALLOWED=NO ENABLE_TESTABILITY=YES build > build/platform-check/xcodebuild.log
fi
products=${ARIA_TEST_PRODUCTS:-"$derived/Build/Products/Debug"}
tmp=$(mktemp -d "$PWD/build/platform-check/probe.XXXXXXXX")
bundle="local.aria.probe.$(uuidgen)"
contents="$tmp/Probe.app/Contents"
cleanup() {
  rm -rf "$tmp"
  for parent in 'Application Support' Caches WebKit HTTPStorages; do
    rm -rf "$HOME/Library/$parent/$bundle"
  done
  rm -f "$HOME/Library/Preferences/$bundle.plist"
}
trap cleanup EXIT
mkdir -p "$contents/MacOS"
ln -s "$products/Aria.app/Contents/Resources" "$contents/Resources"
cp "$products/Aria.app/Contents/Info.plist" "$contents/"
plutil -replace CFBundleIdentifier -string "$bundle" "$contents/Info.plist"
plutil -replace CFBundleExecutable -string Probe "$contents/Info.plist"
swiftc -parse-as-library -swift-version 6 -target "$(uname -m)-apple-macos15.0" \
  -I "$products" -F "$products" tests/PlatformProbe.swift tests/ServiceProbe.swift tests/PackageProbe.swift \
  -Xlinker "$products/Aria.app/Contents/MacOS/Aria.debug.dylib" \
  -Xlinker -rpath -Xlinker "$products/Aria.app/Contents/MacOS" -Xlinker -rpath -Xlinker "$products" \
  -o "$contents/MacOS/Probe"
export ARIA_ADDON_CATALOG_URL
ARIA_ADDON_CATALOG_URL=$(python3 -c 'import pathlib; print(pathlib.Path("Addons").resolve().as_uri()+"/")')
python3 tests/fixtures.py "$contents/MacOS/Probe"
