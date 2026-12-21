#!/usr/bin/env bash
# 独立验证生产宿主默认 feature 下不启用 ubaa-core/test-contract，并可独立编译。
set -euo pipefail

# shellcheck source=../lib/repo.sh
source "$(dirname "${BASH_SOURCE[0]}")/../lib/repo.sh"
repo_root=$(ubaa_repo_root)
cd "$repo_root"

prod_crates=(
  ubaa-tools
  ubaa-ai
  ubaa-command
  ubaa-vault
  ubaa-runtime
  ubaa-cli
  ubaa-core-live
  ubaa-bhpan-publish
  ubaa_flutter_bridge
)

for crate in "${prod_crates[@]}"; do
  tree_output=$(cargo tree --locked -p "$crate" -e normal,features)
  if grep -Fq 'ubaa-core feature "test-contract"' <<<"$tree_output"; then
    printf '%s\n' "错误：生产 crate ${crate} 默认启用了 ubaa-core/test-contract" >&2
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
cargo check --locked -p ubaa-bhpan-publish --bins
cargo check --locked -p ubaa_flutter_bridge --lib

printf '%s\n' 'facade test-contract compile gate passed'
