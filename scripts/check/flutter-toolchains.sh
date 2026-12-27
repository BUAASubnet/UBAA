#!/usr/bin/env bash
# 验证 Flutter SDK 锁定提交；所有调用方都使用绝对路径，不依赖 shell PATH。
set -euo pipefail

# shellcheck source=../lib/versions.sh
source "$(dirname "${BASH_SOURCE[0]}")/../lib/versions.sh"

script_dir=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=../lib/repo.sh
source "$script_dir/../lib/repo.sh"
# shellcheck source=../lib/toolchain.sh
source "$script_dir/../lib/toolchain.sh"

ubaa_clear_git_context
mode=${1:-all}
official_root=${UBAA_FLUTTER_HOME:-}
ohos_root=${UBAA_OHOS_FLUTTER_HOME:-}
official_commit=$FLUTTER_COMMIT
ohos_commit=$OHOS_FLUTTER_COMMIT
ohos_tag=$OHOS_FLUTTER_VERSION

read_sdk_version() {
  local root=$1
  local version_json=$root/bin/cache/flutter.version.json
  local version_file=$root/version
  if [[ -f "$version_json" ]]; then
    python3 - "$version_json" <<'PY' 2>/dev/null || true
import json, sys
try:
    data = json.load(open(sys.argv[1], encoding='utf-8'))
    print(data.get('frameworkVersion') or data.get('flutterVersion') or '')
except Exception:
    pass
PY
    return
  fi
  if [[ -f "$version_file" ]]; then
    tr -d '\r\n' < "$version_file"
  fi
}

check_sdk() {
  local label=$1
  local root=$2
  local expected_commit=$3
  local expected_version=$4
  local variable=$5
  local strict_commit=${6:-1}

  if [[ -z "$root" ]]; then
    printf 'error: 请设置 %s 为 %s SDK 的绝对路径（版本 %s）\n' "$variable" "$label" "$expected_version" >&2
    return 1
  fi

  # CI 安装器向 GITHUB_ENV 导出 D:/... 原生绝对路径；在 Git Bash
  # 内先还原成 POSIX 绝对路径，再执行同一套版本和可执行文件检查。
  if command -v cygpath >/dev/null 2>&1; then
    root=$(cygpath -u "$root")
  fi

  if [[ "$root" != /* || ! -x "$root/bin/flutter" ]]; then
    printf 'error: %s 必须是包含 bin/flutter 的绝对路径（%s）：%s\n' "$variable" "$label" "$root" >&2
    return 1
  fi
  local actual_commit
  actual_commit=$(git -C "$root" rev-parse HEAD 2>/dev/null || true)
  if [[ "$actual_commit" == "$expected_commit" ]]; then
    printf '%s 已锁定：%s @ %s\n' "$label" "$expected_version" "$expected_commit"
    return 0
  fi
  if [[ "$strict_commit" == 0 ]]; then
    local actual_version expected_minor
    actual_version=$(read_sdk_version "$root")
    expected_minor=${expected_version%.*}
    if [[ -n "$actual_version" && "$actual_version" == "$expected_minor".* ]]; then
      printf '%s 本地兼容：%s（锁定参考：%s @ %s）\n' \
        "$label" "$actual_version" "$expected_version" "${expected_commit:0:12}"
      return 0
    fi
  fi
  printf 'error: %s commit 不匹配：期望 %s（版本 %s），实际 %s\n' \
    "$label" "$expected_commit" "$expected_version" "${actual_commit:-未知}" >&2
  return 1
}

official_strict=0
if [[ "${CI:-}" == true || "${GITHUB_ACTIONS:-}" == true ]]; then
  official_strict=1
fi

case "$mode" in
  official)
    check_sdk 官方Flutter "$official_root" "$official_commit" "$FLUTTER_VERSION" UBAA_FLUTTER_HOME "$official_strict"
    ;;
  ohos)
    check_sdk OHOS-Flutter "$ohos_root" "$ohos_commit" "$ohos_tag" UBAA_OHOS_FLUTTER_HOME 1
    ;;
  all)
    check_sdk 官方Flutter "$official_root" "$official_commit" "$FLUTTER_VERSION" UBAA_FLUTTER_HOME "$official_strict"
    check_sdk OHOS-Flutter "$ohos_root" "$ohos_commit" "$ohos_tag" UBAA_OHOS_FLUTTER_HOME 1
    ;;
  *)
    printf 'error: 未知工具链检查模式：%s\n' "$mode" >&2
    exit 2
    ;;
esac
