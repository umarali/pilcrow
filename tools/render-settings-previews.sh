#!/bin/sh
# Build an offscreen renderer with the real Settings and export code. Never run Pilcrow itself.
set -eu
cd "$(dirname "$0")/.."
PREVIEW_SCRATCH="$(mktemp -d)"
trap 'rm -rf "$PREVIEW_SCRATCH"' EXIT INT TERM
PREVIEW_OUTPUT="${1:-/private/tmp/pilcrow-settings-preview}"

# Compile Core and the app sources with one package name, so the app can use Core's `package`
# API. SwiftPM names the package after the checkout folder, so its Core build can't be reused.
# Like Package.swift: macOS 26 and Swift 6 mode.
PACKAGE_NAME=pilcrow_tools
TARGET="$(uname -m)-apple-macosx26.0"
mkdir "$PREVIEW_SCRATCH/modules"
xcrun swiftc -parse-as-library -module-name PilcrowCore -package-name "$PACKAGE_NAME" -swift-version 6 \
  -target "$TARGET" -emit-module -emit-module-path "$PREVIEW_SCRATCH/modules/PilcrowCore.swiftmodule" \
  -emit-library -static -o "$PREVIEW_SCRATCH/libPilcrowCore.a" Sources/PilcrowCore/*.swift
set --
for source in Sources/PilcrowApp/*.swift; do
  [ "$source" = Sources/PilcrowApp/main.swift ] || set -- "$@" "$source"
done
xcrun swiftc -parse-as-library -package-name "$PACKAGE_NAME" -swift-version 6 -target "$TARGET" \
  -I "$PREVIEW_SCRATCH/modules" "$@" tools/render-settings-previews.swift "$PREVIEW_SCRATCH/libPilcrowCore.a" \
  -o "$PREVIEW_SCRATCH/render-settings"
env -i PATH="/usr/bin:/bin:/usr/sbin:/sbin" HOME="$PREVIEW_SCRATCH" CFFIXED_USER_HOME="$PREVIEW_SCRATCH" \
  "$PREVIEW_SCRATCH/render-settings" "$PREVIEW_OUTPUT"
