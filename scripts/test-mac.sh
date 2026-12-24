#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
BUILD_DIR="$ROOT_DIR/build"
MODULES_DIR="$BUILD_DIR/modules"

cd "$ROOT_DIR"
"$ROOT_DIR/scripts/build-mac.sh" >/dev/null

swiftc -swift-version 6 \
  -parse-as-library \
  -target arm64-apple-macosx14.0 \
  -I "$MODULES_DIR" \
  -L "$MODULES_DIR" \
  -lYuanshuCore \
  -Xlinker -rpath -Xlinker "$MODULES_DIR" \
  -o "$BUILD_DIR/YuanshuCoreTests" \
  Tests/YuanshuCoreTests/*.swift

"$BUILD_DIR/YuanshuCoreTests"
