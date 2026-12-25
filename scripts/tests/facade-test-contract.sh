#!/usr/bin/env bash
# 独立验证生产宿主默认 feature 下不启用 ubaa-core/test-support，并可独立编译。
set -euo pipefail

# shellcheck source=../lib/repo.sh
source "$(dirname "${BASH_SOURCE[0]}")/../lib/repo.sh"
repo_root=$(ubaa_repo_root)
cd "$repo_root"

prod_crates=(
  ubaa-tools
  ubaa-ai
  ubaa-cli
  ubaa-core-live
  ubaa-bhpan-publish
  ubaa_flutter_bridge
)

for crate in "${prod_crates[@]}"; do
  tree_output=$(cargo tree --locked -p "$crate" -e normal,features)
  if grep -Fq 'ubaa-core feature "test-support"' <<<"$tree_output"; then
    printf '%s\n' "错误：生产 crate ${crate} 默认启用了 ubaa-core/test-support" >&2
    exit 1
  fi
done

# 不能让 workspace 测试依赖的 feature 合并掩盖生产宿主误用测试构造器。
# 用一次 Cargo 调用检查全部生产 crate 的默认目标，避免逐包启动 Cargo。
cargo check --locked --workspace --exclude ubaa-core --exclude ubaa-test-support

printf '%s\n' 'facade test-support compile gate passed'
