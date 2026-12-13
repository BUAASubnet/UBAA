#!/usr/bin/env bash
# 独立验证测试注入 feature 的开启/关闭编译边界，以及生产宿主默认 feature 构建。
set -euo pipefail

# shellcheck source=../lib/repo.sh
source "$(dirname "${BASH_SOURCE[0]}")/../lib/repo.sh"
repo_root=$(ubaa_repo_root)
fixtures="$repo_root/crates/ubaa_core/tests/compile"
test_root=$(mktemp -d "${TMPDIR:-/tmp}/ubaa-facade-contract.XXXXXX")
trap 'rm -rf -- "$test_root"' EXIT HUP INT TERM

cmp "$fixtures/facade_testing_feature_off/src/main.rs" \
  "$fixtures/facade_testing_feature_on/src/main.rs"

CARGO_TARGET_DIR="$repo_root/target" cargo check --locked --offline \
  --manifest-path "$fixtures/Cargo.toml" \
  -p facade-testing-feature-on

expect_feature_off_failure() {
  local target=$1
  if CARGO_TARGET_DIR="$repo_root/target" CARGO_TERM_COLOR=never cargo check --locked --offline \
    --manifest-path "$fixtures/Cargo.toml" -p facade-testing-feature-off \
    --bin "$target" >"$test_root/$target.log" 2>&1; then
    printf '%s\n' "错误：关闭 test-contract 后编译负例仍通过（${target}）" >&2
    exit 1
  fi
}

expect_feature_off_failure facade-testing-feature-off
off_log="$test_root/facade-testing-feature-off.log"

# 编译诊断中的反引号属于正则匹配文本。
# shellcheck disable=SC2016
if ! grep -Eq 'could not find `?testing`? in `?facade`?|no `?testing`? in `?facade`?' "$off_log"; then
  printf '%s\n' '错误：feature-off 夹具并非因 facade 测试注入面关闭而失败' >&2
  sed -n '1,120p' "$off_log" >&2
  exit 1
fi

# 构造器负例只导入默认公开类型，逐项校验方法缺失的编译诊断。
expect_feature_off_failure facade-test-constructors-off
constructors_log="$test_root/facade-test-constructors-off.log"
for method in with_transport with_transport_at with_transports with_routing with_routing_and_probe_ttl; do
  if ! grep -Fq "no associated function or constant named \`$method\`" "$constructors_log"; then
    printf '%s\n' "错误：构造器 $method 缺少单独的不可见诊断" >&2
    sed -n '1,120p' "$constructors_log" >&2
    exit 1
  fi
done

expect_feature_off_failure facade-app-service-queue-off
queue_log="$test_root/facade-app-service-queue-off.log"
for type in BatchDisposition FrozenBatch; do
  if ! grep -Fq "no \`$type\` in \`facade::app_service\`" "$queue_log"; then
    printf '%s\n' "错误：队列类型 $type 缺少单独的不可见诊断" >&2
    sed -n '1,120p' "$queue_log" >&2
    exit 1
  fi
done

# 不能让 workspace 测试依赖的 feature 合并掩盖生产宿主误用测试构造器。
cargo check --locked -p ubaa-tools --lib
cargo check --locked -p ubaa-ai --lib
cargo check --locked -p ubaa-command --lib
cargo check --locked -p ubaa-vault --lib
cargo check --locked -p ubaa-runtime --lib
cargo check --locked -p ubaa-cli --lib --bins
cargo check --locked -p ubaa-core-live --bins
cargo check --locked -p ubaa_flutter_bridge --lib

printf '%s\n' 'facade test-contract compile gate passed'
