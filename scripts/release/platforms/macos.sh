#!/usr/bin/env bash
# 按架构构建 Developer ID 应用，公证后生成 DMG。
set -euo pipefail
repo_root=$(pwd)
arch=${RELEASE_ARCH:?需要发布架构}
output="$repo_root/target/release_macos"
reports="$repo_root/dist/release/macos"
mkdir -p "$output" "$reports" "$repo_root/dist/release/public"
config=apps/ubaa_flutter/macos/Runner/Configs/LocalSigning.xcconfig
cat > "$config" <<CONFIG
UBAA_CODE_SIGN_STYLE = Manual
CODE_SIGNING_ALLOWED = NO
ARCHS = $arch
ONLY_ACTIVE_ARCH = YES
CONFIG
export FLUTTER_XCODE_ARCHS="$arch"
just flutter-build platform=macos mode=release
app=apps/ubaa_flutter/build/macos/Build/Products/Release/UBAA.app
# 控制台程序与内部动态库先签，最后签署外层应用。
command="$app/Contents/MacOS/ubaa-cli"
lipo "$command" -verify_arch "$arch"
codesign --force --options runtime --timestamp --sign "$APPLE_SIGNING_IDENTITY" "$command"
while IFS= read -r -d '' library; do
  codesign --force --options runtime --timestamp --sign "$APPLE_SIGNING_IDENTITY" "$library"
done < <(find "$app/Contents" -name '*.dylib' -type f -print0)
while IFS= read -r -d '' framework; do
  codesign --force --options runtime --timestamp --sign "$APPLE_SIGNING_IDENTITY" "$framework"
done < <(find "$app/Contents/Frameworks" -depth -name '*.framework' -type d -print0)
codesign --force --options runtime --timestamp --sign "$APPLE_SIGNING_IDENTITY" \
  --entitlements apps/ubaa_flutter/macos/Runner/Release.entitlements "$app"
codesign --verify --deep --strict "$app"
lipo "$app/Contents/MacOS/UBAA" -verify_arch "$arch"
ditto -c -k --keepParent "$app" "$output/notarize.zip"
xcrun notarytool submit "$output/notarize.zip" \
  --key "$API_PRIVATE_KEYS_DIR/AuthKey_${APPSTORE_KEY_ID}.p8" \
  --key-id "$APPSTORE_KEY_ID" --issuer "$APPSTORE_ISSUER_ID" --output-format json > "$reports/submission.json"
submission=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["id"])' "$reports/submission.json")
printf 'Apple 公证提交：%s\n' "$submission"
xcrun notarytool wait "$submission" \
  --key "$API_PRIVATE_KEYS_DIR/AuthKey_${APPSTORE_KEY_ID}.p8" \
  --key-id "$APPSTORE_KEY_ID" --issuer "$APPSTORE_ISSUER_ID" --timeout 2h --output-format json > "$reports/notary.json"
python3 -c 'import json,sys; r=json.load(open(sys.argv[1])); print("公证状态："+r["status"]); sys.exit(0 if r["status"]=="Accepted" else 1)' "$reports/notary.json"
xcrun stapler staple "$app"
xcrun stapler validate "$app"
mkdir -p "$output/image"
ditto "$app" "$output/image/UBAA.app"
ln -s /Applications "$output/image/Applications"
dmg="$repo_root/dist/release/public/UBAA-${RELEASE_VERSION}-macos-${arch}.dmg"
for attempt in 1 2 3 4 5; do
  rm -f "$dmg"
  if hdiutil create -volname UBAA -srcfolder "$output/image" -ov -format UDZO "$dmg"; then
    break
  fi
  if [[ "$attempt" == 5 ]]; then
    exit 1
  fi
  printf 'hdiutil 创建 DMG 遇忙，5 秒后重试（%s/5）\n' "$attempt" >&2
  sleep 5
done
