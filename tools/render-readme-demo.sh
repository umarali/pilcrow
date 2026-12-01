#!/bin/sh
# Build and run an offscreen tool with the real Pilcrow exporter.
set -eu
cd "$(dirname "$0")/.."
mkdir -p .build
DEMO_SCRATCH="$(mktemp -d "$PWD/.build/readme-demo.XXXXXX")"
trap 'rm -rf "$DEMO_SCRATCH"' EXIT INT TERM
DEMO_OUTPUT="${1:-$PWD/docs/images}"

# Compile Core and the app sources with one package name, so the app can use Core's `package`
# API. SwiftPM names the package after the checkout folder, so its Core build can't be reused.
# Like Package.swift: macOS 26 and Swift 6 mode.
PACKAGE_NAME=pilcrow_tools
TARGET="$(uname -m)-apple-macosx26.0"
mkdir "$DEMO_SCRATCH/modules"
xcrun swiftc -parse-as-library -module-name PilcrowCore -package-name "$PACKAGE_NAME" -swift-version 6 \
  -target "$TARGET" -emit-module -emit-module-path "$DEMO_SCRATCH/modules/PilcrowCore.swiftmodule" \
  -emit-library -static -o "$DEMO_SCRATCH/libPilcrowCore.a" Sources/PilcrowCore/*.swift
set --
for source in Sources/PilcrowApp/*.swift; do
  [ "$source" = Sources/PilcrowApp/main.swift ] || set -- "$@" "$source"
done
xcrun swiftc -parse-as-library -package-name "$PACKAGE_NAME" -swift-version 6 -target "$TARGET" \
  -I "$DEMO_SCRATCH/modules" "$@" tools/render-readme-demo.swift "$DEMO_SCRATCH/libPilcrowCore.a" \
  -o "$DEMO_SCRATCH/render-readme-demo"

env -i PATH="/usr/bin:/bin:/usr/sbin:/sbin" HOME="$DEMO_SCRATCH" \
  CFFIXED_USER_HOME="$DEMO_SCRATCH" TMPDIR="$DEMO_SCRATCH" \
  "$DEMO_SCRATCH/render-readme-demo" "$DEMO_OUTPUT" "$DEMO_SCRATCH/export"
