#!/usr/bin/env bash
# 使用独立 OHOS SDK 完成工具链、Dart 和 HAP/native library 门禁。
set -euo pipefail

mode=${1:-release}
mode=${mode#mode=}
script_dir=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=../lib/repo.sh
source "$script_dir/../lib/repo.sh"
repo_root=$(ubaa_repo_root)
# shellcheck source=../lib/toolchain.sh
source "$script_dir/../lib/toolchain.sh" build
: "${UBAA_OHOS_FLUTTER_HOME:?请设置 UBAA_OHOS_FLUTTER_HOME 为锁定 Flutter SDK 的绝对路径}"
flutter_command=(python3 "$script_dir/../lib/toolchain.py" flutter-ohos)
app_root=$repo_root/apps/ubaa_ohos
# shellcheck source=../lib/deveco.sh
source "$script_dir/../lib/deveco.sh"
ubaa_deveco_layout
export OHOS_SDK_HOME="$ohos_native_home"
export DEVECO_SDK_HOME="$hmos_sdk_home"
export DEVECO_NODE_HOME="$node_home"
export PATH="$deveco_hvigor_home/bin:$deveco_ohpm_home/bin:$node_home/bin:$PATH"

artifact=${UBAA_OHOS_ARTIFACT:-hap}
if [[ "$mode" != debug && "$mode" != release ]]; then
  printf 'error: 构建模式只能是 debug 或 release\n' >&2
  exit 2
fi
if [[ "$artifact" != hap && "$artifact" != app ]]; then
  printf 'error: UBAA_OHOS_ARTIFACT 只能是 hap 或 app\n' >&2
  exit 2
fi
if [[ "${UBAA_OHOS_NO_CODESIGN:-0}" == "1" && "$artifact" == app ]]; then
  printf 'error: UBAA_OHOS_NO_CODESIGN=1 只允许 hap 构建\n' >&2
  exit 2
fi

temp_files=()
agent_reminder_manifest=""
agent_reminder_backup=""
restore_agent_reminder_manifest() {
  if [[ -n "$agent_reminder_backup" && -f "$agent_reminder_backup" ]]; then
    if ! cp -- "$agent_reminder_backup" "$agent_reminder_manifest"; then
      printf 'error: 恢复 OHOS 清单失败，已保留备份：%s\n' "$agent_reminder_backup" >&2
      return 1
    fi
    rm -f -- "$agent_reminder_backup"
    agent_reminder_backup=""
  fi
}
cleanup() {
  local status=$?
  local file
  if ! restore_agent_reminder_manifest; then
    status=1
  fi
  for file in "${temp_files[@]+"${temp_files[@]}"}"; do
    rm -f -- "$file"
  done
  return "$status"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

verify_ohos_hap() {
  local hap_path=$1
  local lib tmp header dynamic symbols symbol
  local readelf="$ohos_native_home/llvm/bin/llvm-readelf"
  tmp=$(mktemp)
  temp_files+=("$tmp")
  for lib in libubaa_flutter_bridge.so libubaa_bg_napi.so; do
    if ! unzip -p "$hap_path" "libs/arm64-v8a/$lib" >"$tmp"; then
      printf 'error: HAP 内缺少或无法解压 arm64 动态库 %s\n' "$lib" >&2
      exit 1
    fi
    header=$("$readelf" -h "$tmp")
    if ! grep -Eq 'Class: +ELF64' <<<"$header" ||
       ! grep -Eq 'Machine: +AArch64' <<<"$header" ||
       ! grep -Eq 'Type: +DYN' <<<"$header"; then
      printf 'error: HAP 内 %s 不是 arm64 ELF 动态库\n' "$lib" >&2
      exit 1
    fi
    if [[ "$lib" == libubaa_flutter_bridge.so ]]; then
      symbols=$("$ohos_native_home/llvm/bin/llvm-nm" -D --defined-only "$tmp")
      for symbol in ubaa_bg_run_poll ubaa_bg_ack_deliveries ubaa_bg_revoke_account ubaa_bg_free_string; do
        if ! grep -Eq " T ${symbol}$" <<<"$symbols"; then
          printf 'error: Rust Bridge 缺少后台通知导出符号 %s\n' "$symbol" >&2
          exit 1
        fi
      done
    else
      dynamic=$("$readelf" -d "$tmp")
      if grep -Eq '\(NEEDED\).*libubaa_flutter_bridge\.so' <<<"$dynamic"; then
        printf 'error: %s 必须通过 dlopen 加载 Rust Bridge\n' "$lib" >&2
        exit 1
      fi
    fi
  done
  rm -f -- "$tmp"
  printf 'OHOS HAP 通过 arm64 Rust 与后台通知 N-API 动态库检查：%s\n' "$hap_path"
}

"$repo_root/scripts/check/flutter-toolchains.sh" ohos
(
  cd "$app_root"
  if [[ "${UBAA_OHOS_SKIP_PUB_GET:-0}" != "1" ]]; then
    "${flutter_command[@]}" pub get --enforce-lockfile
  fi
  "${flutter_command[@]}" analyze
  "${flutter_command[@]}" test
)

(ubaa_clear_git_context && cd "$app_root" && ./scripts/check-toolchain.sh)
bash "$repo_root/scripts/tests/secure-storage-ohos.sh"
bash "$repo_root/scripts/tests/platform-plugins-ohos.sh"
if [[ ! -d "$app_root/ohos" ]]; then
  printf 'error: 缺少由锁定 fork 生成的 OHOS runner\n' >&2
  exit 1
fi

# 只有签名 Profile 已开通代理提醒时才显式启用，构建结束或被中断时恢复原始清单。
if [[ "${UBAA_OHOS_ENABLE_AGENT_REMINDER:-}" == true ]]; then
  agent_reminder_manifest="$app_root/ohos/entry/src/main/module.json5"
  backup=$(mktemp)
  cp -- "$agent_reminder_manifest" "$backup"
  agent_reminder_backup=$backup
  python3 - "$agent_reminder_manifest" <<'PY'
import json
import sys
from pathlib import Path

path = Path(sys.argv[1])
profile = json.loads(path.read_text(encoding="utf-8"))
permissions = profile["module"].setdefault("requestPermissions", [])
permission = "ohos.permission.PUBLISH_AGENT_REMINDER"
if not any(isinstance(entry, dict) and entry.get("name") == permission for entry in permissions):
    permissions.append({"name": permission})
path.write_text(json.dumps(profile, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
PY
fi

(
  cd "$app_root"
  build_args=(--"$mode" --target-platform ohos-arm64)
  for key in UBAA_APP_SERVICE_URL UBAA_DISTRIBUTION_CHANNEL; do
    if [[ -n "${!key:-}" ]]; then
      build_args+=("--dart-define=$key=${!key}")
    fi
  done
  if [[ "${UBAA_OHOS_NO_CODESIGN:-0}" == "1" ]]; then
    if [[ "$mode" != "debug" ]]; then
      printf 'error: UBAA_OHOS_NO_CODESIGN=1 只允许 debug 构建\n' >&2
      exit 2
    fi
    build_args+=(--no-codesign)
    printf 'warning: 以无签名 debug 模式构建 OHOS HAP；该产物不可作为发布或实体设备验收证据\n' >&2
  fi
  "${flutter_command[@]}" build "$artifact" "${build_args[@]}"
)
restore_agent_reminder_manifest

# OHOS fork 会移动 buildinfo 模板；从本次配置恢复，保留本地的渲染选项。
buildinfo=apps/ubaa_ohos/ohos/entry/src/main/resources/base/profile/buildinfo.json5
if [[ ! -e "$repo_root/$buildinfo" ]]; then
  cp "$app_root/ohos/entry/src/main/resources/rawfile/buildinfo.json5" "$repo_root/$buildinfo"
fi

if [[ "$artifact" == app ]]; then
  signed_apps=()
  while IFS= read -r -d '' candidate; do
    signed_apps+=("$candidate")
  done < <(find "$app_root/build/ohos" -type f -name '*-signed.app' -print0)
  if (( ${#signed_apps[@]} != 1 )); then
    printf 'error: 未生成唯一的签名 APP（实际 %s 个）\n' "${#signed_apps[@]}" >&2
    exit 1
  fi
  extracted_hap=$(mktemp)
  temp_files+=("$extracted_hap")
  python3 - "${signed_apps[0]}" "$extracted_hap" <<'PY'
import shutil
import sys
import zipfile
with zipfile.ZipFile(sys.argv[1]) as archive:
    haps = [name for name in archive.namelist() if name.endswith('.hap')]
    if len(haps) != 1:
        raise SystemExit(f'error: 签名 APP 中未包含唯一的 HAP（实际 {len(haps)} 个）')
    with archive.open(haps[0]) as source, open(sys.argv[2], 'wb') as target:
        shutil.copyfileobj(source, target)
PY
  verify_ohos_hap "$extracted_hap"
else
  haps=()
  while IFS= read -r -d '' candidate; do
    haps+=("$candidate")
  done < <(find "$app_root/build/ohos/hap" -type f -name '*.hap' -print0)
  if (( ${#haps[@]} != 1 )); then
    printf 'error: 未生成唯一的 HAP（实际 %s 个）\n' "${#haps[@]}" >&2
    exit 1
  fi
  verify_ohos_hap "${haps[0]}"
fi
