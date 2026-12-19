#!/bin/bash
# Builds the WidgetKit extension (universal) into "<app>/Contents/PlugIns" and ad-hoc signs it,
# then re-signs the app so its seal covers the extension.
# Usage: Widget/build.sh "<path to OMP Usage.app>"   (run from the project root)
set -euo pipefail

APP="${1:?usage: Widget/build.sh <path to .app>}"
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
[ -d "$APP/Contents/MacOS" ] || { echo "error: '$APP' is not an app bundle" >&2; exit 1; }
APP="$(cd "$APP" && pwd)"

NAME=OMPUsageWidget
SDK="$(xcrun --sdk macosx --show-sdk-path)"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/omp-widget.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT

for arch in arm64 x86_64; do
    xcrun swiftc -target "$arch-apple-macos14.0" -sdk "$SDK" -O -swift-version 6 \
        -parse-as-library -application-extension -module-name "$NAME" \
        -framework WidgetKit -framework SwiftUI \
        -Xlinker -e -Xlinker _NSExtensionMain \
        "$ROOT"/Widget/Sources/*.swift "$ROOT/Sources/WidgetPayload.swift" \
        -o "$WORK/$NAME-$arch"
done

APPEX="$APP/Contents/PlugIns/$NAME.appex"
rm -rf "$APPEX"
mkdir -p "$APPEX/Contents/MacOS"
xcrun lipo -create "$WORK/$NAME-arm64" "$WORK/$NAME-x86_64" -output "$APPEX/Contents/MacOS/$NAME"
xcrun strip -S -x "$APPEX/Contents/MacOS/$NAME"
cp "$ROOT/Widget/Info.plist" "$APPEX/Contents/Info.plist"
for key in CFBundleVersion CFBundleShortVersionString; do
    plutil -replace "$key" -string "$(plutil -extract "$key" raw "$APP/Contents/Info.plist")" "$APPEX/Contents/Info.plist"
done

codesign --force --sign - --entitlements "$ROOT/Widget/Widget.entitlements" "$APPEX"
codesign --force --sign - "$APP"
codesign --verify --strict --deep "$APP"
echo "Built $APPEX"
