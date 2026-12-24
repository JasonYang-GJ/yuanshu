#!/usr/bin/env bash
# Builds Yuanshu and installs or updates /Applications/元枢.app.
#   --no-open               do not start the app afterwards
#   YUANSHU_INSTALL_DIR     install somewhere else, e.g. ~/Applications
#   YUANSHU_SIGN_IDENTITY   sign with a specific certificate
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
SOURCE="$ROOT_DIR/build/Yuanshu.app"
INSTALL_DIR="${YUANSHU_INSTALL_DIR:-/Applications}"
TARGET="$INSTALL_DIR/元枢.app"
STAGED="$INSTALL_DIR/.元枢.app.installing"
BUNDLE_ID="com.yuanshu.mac"

OPEN_AFTER=true
for argument in "$@"; do
  case "$argument" in
    --no-open) OPEN_AFTER=false ;;
    *) echo "未知参数：$argument" >&2; exit 2 ;;
  esac
done

bundle_id() { /usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$1/Contents/Info.plist" 2>/dev/null || true; }
code_hash() { codesign -dvvv "$1" 2>&1 | sed -n 's/^CDHash=//p'; }

mkdir -p "$INSTALL_DIR"
if [ ! -w "$INSTALL_DIR" ]; then
  echo "没有写入 $INSTALL_DIR 的权限。可以改装到个人目录：YUANSHU_INSTALL_DIR=~/Applications $0" >&2
  exit 1
fi
if [ -e "$TARGET" ] && [ "$(bundle_id "$TARGET")" != "$BUNDLE_ID" ]; then
  echo "$TARGET 已存在，但不是元枢，没有改动它。" >&2
  exit 1
fi

"$ROOT_DIR/scripts/build-mac.sh"

OLD_HASH=""
if [ -e "$TARGET" ]; then OLD_HASH="$(code_hash "$TARGET")"; fi

# Copy completely before touching the installed app, so a failed copy leaves it working.
rm -rf "$STAGED"
trap 'rm -rf "$STAGED"' EXIT
ditto "$SOURCE" "$STAGED"
codesign --verify --deep --strict "$STAGED"

# Two running copies would fight over the hotkey, so stop the build copy as well.
for app in "$TARGET" "$SOURCE"; do
  pkill -f "^$app/Contents/MacOS/YuanshuApp" 2>/dev/null || true
done
for _ in $(seq 1 30); do
  pgrep -f "^$TARGET/Contents/MacOS/YuanshuApp" >/dev/null || break
  sleep 0.1
done

rm -rf "$TARGET"
mv "$STAGED" "$TARGET"
echo "已安装：$TARGET"

if [ -n "$OLD_HASH" ] && [ "$OLD_HASH" != "$(code_hash "$TARGET")" ] \
  && codesign -dv "$TARGET" 2>&1 | grep -q '^Signature=adhoc'; then
  echo "注意：这台 Mac 没有开发证书，更新后的签名变了。如果权限失效，请在系统设置的"
  echo "「屏幕录制」和「辅助功能」里移除元枢，再重新添加。"
fi

if $OPEN_AFTER; then open "$TARGET"; fi
