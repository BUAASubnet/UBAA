#!/usr/bin/env bash
# 在固定官方 SDK 下检查共享 package 与官方五平台宿主：格式与静态分析各执行一次，
# 测试默认逐包串行。
set -euo pipefail

script_dir=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=../lib/repo.sh
source "$script_dir/../lib/repo.sh"
repo_root=$(ubaa_repo_root)
# shellcheck source=../lib/toolchain.sh
source "$script_dir/../lib/toolchain.sh"
check_mode=${1:-check}
if [[ $# -gt 0 ]]; then shift; fi
if [[ "$check_mode" == test-non-golden ]]; then
  exec python3 "$script_dir/ci/plan.py" "$check_mode" "$@"
fi
if [[ "$check_mode" != check && "$check_mode" != dependencies && "$check_mode" != analyze ]]; then
  printf '%s\n' 'error: 只接受 check、analyze、dependencies 或 test-non-golden 模式' >&2
  exit 2
fi
flutter_root=${UBAA_FLUTTER_HOME:?请设置 UBAA_FLUTTER_HOME 为锁定 Flutter SDK 的绝对路径}
flutter_bin=$flutter_root/bin/flutter
dart_bin=$flutter_root/bin/dart

"$repo_root/scripts/check/flutter-toolchains.sh" official

package_list=$(python3 "$repo_root/scripts/lib/packages.py" "$@") || exit 2
packages=()
while IFS= read -r package_dir; do
  packages+=("$package_dir")
done <<<"$package_list"

# Pub workspace 由根 manifest 统一解析并生成唯一锁文件。OHOS 宿主没有加入
# 这个 workspace，仍由自己的工具链和锁文件独立处理。
cd "$repo_root"
ubaa_clear_git_context
if [[ -f pubspec.yaml ]] && grep -Eq '^workspace:' pubspec.yaml; then
  "$flutter_bin" pub get --enforce-lockfile
else
  for package_dir in "${packages[@]}"; do
    (cd "$package_dir" && "$flutter_bin" pub get --enforce-lockfile)
  done
fi
if [[ "$check_mode" == dependencies ]]; then
  exit 0
fi

format_targets=()
for package_dir in "${packages[@]}"; do
  for candidate in lib test integration_test test_ux store; do
    if [[ -d "$package_dir/$candidate" ]]; then
      format_targets+=("$package_dir/$candidate")
    fi
  done
done
printf '格式检查 %s 个包\n' "${#packages[@]}"
fmt_status=0
"$dart_bin" format --output=none --set-exit-if-changed "${format_targets[@]}" || fmt_status=$?

# 一个分析服务按各包自己的 analysis_options 分析全部目录，共享依赖只解析一次。
# flutter_lints 当前会把既有风格提示作为 info 输出；只让 error 阻断门禁，
# implementation_imports 等 analyzer error 仍然严格失败。
printf '静态分析 %s 个包\n' "${#packages[@]}"
analyze_status=0
"$flutter_bin" analyze --no-fatal-infos "${packages[@]}" || analyze_status=$?
if ((fmt_status != 0 || analyze_status != 0)); then
  exit 1
fi

if [[ "$check_mode" == analyze ]]; then
  exit 0
fi

# 依赖已在上面统一解析，测试不再各自运行 pub get。
for package_dir in "${packages[@]}"; do
  printf '测试 %s\n' "$package_dir"
  (cd "$repo_root/$package_dir" && "$flutter_bin" test --no-pub)
done
