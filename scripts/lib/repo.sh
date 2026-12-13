# shellcheck shell=bash
# 供仓库脚本共享的根目录定位；函数使用本文件位置，不依赖调用方当前目录。

ubaa_repo_root() (
  cd "$(dirname "${BASH_SOURCE[0]}")/../.." || return
  pwd -P
)

# Git 钩子会把当前工作树的仓库位置和索引传给子进程，连 git -C 也会沿用。
# 仅在切到外部 SDK 的子进程中调用；本仓检查仍须看到原索引。
ubaa_clear_git_context() {
  local names name
  names=$(git rev-parse --local-env-vars) || return
  while IFS= read -r name; do
    if [[ $name == GIT_* ]]; then unset "$name"; fi
  done <<<"$names"
}
