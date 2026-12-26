#!/usr/bin/env bash
set -euo pipefail

if [[ "$(uname -s)" != Darwin ]]; then
  printf '%s\n' '请在装有 Xcode 的 macOS 上运行此脚本。' >&2
  exit 1
fi
if [[ $# != 1 ]]; then
  printf '用法：%s /absolute/path/UBAA.dmg\n' "$0" >&2
  exit 2
fi

destination="$(cd "$(dirname "$1")" && pwd)/$(basename "$1")"
repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
arch="$(uname -m)"
cd "$repo_root"
config=apps/ubaa_flutter/macos/Runner/Configs/LocalSigning.xcconfig
if [[ -e "$config" || -L "$config" ]]; then
  printf '请先将已有的 %s 移出构建目录。\n' "$config" >&2
  exit 1
fi
staging="$(mktemp -d)"
cleanup() {
  rm -f -- "$config"
  rm -rf -- "$staging"
}
trap cleanup EXIT
cat > "$config" <<CONFIG
UBAA_CODE_SIGN_STYLE = Manual
CODE_SIGNING_ALLOWED = NO
ARCHS = $arch
ONLY_ACTIVE_ARCH = YES
CONFIG
export FLUTTER_XCODE_ARCHS="$arch"
bash scripts/build/flutter.sh macos release

app="$staging/UBAA.app"
ditto apps/ubaa_flutter/build/macos/Build/Products/Release/UBAA.app "$app"
codesign --force --deep --sign - \
  --entitlements apps/ubaa_flutter/macos/Runner/Release.entitlements "$app"
codesign --verify --deep --strict "$app"
lipo "$app/Contents/MacOS/UBAA" -verify_arch "$arch"
ln -s /Applications "$staging/Applications"
hdiutil create -volname UBAA -srcfolder "$staging" -format UDZO "$destination"
hdiutil verify "$destination"
