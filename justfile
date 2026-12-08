export PYTHONDONTWRITEBYTECODE := "1"

# 普通配方在启动 Bash 前过滤环境；专用入口自行选择加载范围。
set shell := ["python3", "scripts/lib/toolchain.py", "recipe-shell"]
set script-interpreter := ["bash", "-euo", "pipefail"]

# 项目级 SDK 转发使用位置参数，保留空格、空参数及 Shell 元字符。
[no-cd]
[script]
[positional-arguments]
dart *args:
    python3 "{{justfile_directory()}}/scripts/lib/toolchain.py" dart "$@"

[no-cd]
[script]
[positional-arguments]
flutter *args:
    python3 "{{justfile_directory()}}/scripts/lib/toolchain.py" flutter "$@"

[no-cd]
[script]
[positional-arguments]
flutter-ohos *args:
    python3 "{{justfile_directory()}}/scripts/lib/toolchain.py" flutter-ohos "$@"

default:
    @just --list

# 标注 [env("CARGO_INCREMENTAL", "0")] 的门禁只跑一次，不保留增量缓存；
# 否则每种 feature 组合各积累一份，单日可达数 GiB。日常 Rust 与 Flutter 运行仍保留增量。

# 只读汇总本机工具与锁定版本的差异；不联网、不安装。
doctor:
    python3 scripts/bootstrap/doctor.py

# 显式联网准备本机开发环境；已一致的工具跳过，不改写已有 SDK 或 .env。
setup:
    bash ./scripts/bootstrap/setup.sh

# 配置本仓库使用受版本控制的 .githooks（pre-commit / pre-push 秒级快检）。
install-hooks:
    git config core.hooksPath .githooks
    chmod +x .githooks/pre-commit .githooks/pre-push

# 本地提交/推送前的快检门禁：按改动域只跑敏感扫描、格式化、结构守卫与静态分析。
[positional-arguments]
check-fast *args:
    python3 scripts/check/fast.py "$@"

# 统一维护产品版本；无参数时按根 version.toml 同步。
[positional-arguments]
version *args:
    @python3 scripts/lib/recipe.py version "$@"

version-check:
    python3 scripts/release/version.py --check

fmt:
    cargo fmt --all -- --check

test:
    cargo test --locked --workspace

# Core 单元/集成只执行一次；默认配置保留编译、文档与关闭态负向合同。
[env("CARGO_INCREMENTAL", "0")]
core-test-contract:
    cargo check --locked -p ubaa-core --no-default-features --all-targets
    cargo test --locked -p ubaa-core --no-default-features --doc
    cargo test --locked -p ubaa-core --features test-contract --all-targets
    bash ./scripts/tests/facade-test-contract.sh

# 默认按改动选择提交检查；mode=full 显式执行完整验收。
[positional-arguments]
check-changed *args:
    @python3 scripts/lib/recipe.py check-changed "$@"

[positional-arguments]
check-plan *args:
    @python3 scripts/lib/recipe.py check-plan "$@"

[positional-arguments]
check *crates:
    cargo fmt --all -- --check
    bash scripts/build/rust-workspace.sh clippy "$@"
    bash scripts/build/rust-workspace.sh test "$@"

[positional-arguments]
[env("CARGO_INCREMENTAL", "0")]
check-risk *crates:
    just core-test-contract
    bash scripts/build/rust-workspace.sh risk "$@"

# 维护验收和 CI 使用的严格入口；ShellCheck 缺失或版本不是 0.12.0 时立即失败。
[env("CARGO_INCREMENTAL", "0")]
check-strict:
    just shell-check-strict
    just _rust-shell-contracts

# 文档、脚本与工作流使用独立轻检查，不编译 Rust 或原生宿主。
script-check scope="all":
    @if [ "{{scope}}" != all ] && [ "{{scope}}" != scoped ]; then echo "script-check 只接受位置参数 all 或 scoped（收到: {{scope}}）" >&2; exit 2; fi
    just shell-check-strict
    just _script-contracts
    if [ "{{scope}}" = all ]; then just _script-specialized; fi

_script-contracts:
    just script-test
    just integration-check
    python3 scripts/check/ci/changes.py check-build-inputs
    just structure-source-check
    just contract-version-check
    python3 scripts/tests/structure/contract_shape_fixtures.py ContractShapeTest.test_CLI字段类型变化必须升版并更新快照
    python3 scripts/check/structure/contract_shape.py cli
    just test-diff-check
    git diff --check

_script-specialized:
    bash ./scripts/tests/maintenance-gates.sh
    just privacy-policy-check
    just docs-link-check
    just tool-version-check
    just version-check
    just cargo-lock-check
    bash ./scripts/tests/live-launchers.sh

_rust-shell-contracts:
    just _script-contracts
    just _script-specialized
    just structure-dart-check
    just structure-rust-check
    cargo metadata --locked --no-deps --format-version 1 >/dev/null
    cargo fmt --all -- --check
    cargo clippy --locked --workspace --all-targets --all-features -- -D warnings
    just core-test-contract
    cargo test --locked --workspace --exclude ubaa-core
    # 生产宿主各自按默认 feature 链接；--workspace 会被测试辅助 crate 统一打开 test-contract。
    cargo build --locked -p ubaa-core-live
    cargo build --locked -p ubaa_flutter_bridge
    cargo doc --locked --workspace --no-deps

check-sensitive:
    bash ./scripts/check/sensitive.sh

# 检查目录命名和结构违例；脚本合同由 just script-check 执行。
layout-check:
    bash ./scripts/check/layout.sh
    PYTHONDONTWRITEBYTECODE=1 python3 scripts/check/directory_names.py

structure-check: structure-source-check structure-dart-check structure-rust-check

structure-source-check: layout-check module-check

structure-dart-check:
    python3 scripts/check/structure/dart_guard.py
    python3 scripts/tests/structure/dart_fixtures.py
    python3 scripts/tests/structure/cli_guard_fixtures.py
    python3 scripts/check/structure/cli_guard.py
    python3 scripts/tests/structure/contract_shape_fixtures.py ContractShapeTest.test_Bridge字段类型变化必须升版并更新快照
    python3 scripts/check/structure/contract_shape.py bridge

structure-rust-check:
    python3 scripts/check/structure/rust_guard.py
    python3 scripts/tests/structure/rust_fixtures.py

# 纯静态交叉校验 CLI、Bridge 和应用服务的合同版本。
contract-version-check:
    bash ./scripts/check/contract-versions.sh

# 有比较基线时，核对测试断言收窄与对应提交说明。
test-diff-check:
    python3 scripts/check/structure/test_assertions.py

# 用锁定依赖构建应用服务，并在隔离 PostgreSQL 中验证接口合同。
app-service-check:
    python3 scripts/check/app_service/enums.py
    bash scripts/check/app_service/npm-install.sh services/app_service
    npm --prefix services/app_service run check

# 显式启动回环 Node.js 服务，联调 Core、Bridge 和宿主；不进入 CI。
app-service-e2e:
    python3 scripts/tests/app_service/e2e.py

# 构建回环仿真 Rust 动态库，并运行真栈跨层用户体验端到端测试与全页面视觉不变量巡检。
# 仿真测试仅连接本机 127.0.0.1 回环服务，清空 CI/UBAA_TELEMETRY 以与真实用户设备开关语义一致。
ux-e2e:
    cargo build --locked -p ubaa_flutter_bridge --features ux-sim
    cd apps/ubaa_flutter && env -u CI -u UBAA_TELEMETRY just flutter test --no-pub test_ux/ test/ux/all_screens_ux_invariants_test.dart

# 校验发布内容，并用合成内容构建网站、用假 CLI 验证发布边界。
app-service-content-check:
    bash scripts/check/app_service/npm-install.sh .
    node scripts/check/app_service/content.mjs
    node --test scripts/tests/app_service/content_test.mjs scripts/tests/app_service/announcements_site_test.mjs scripts/tests/app_service/release_test.mjs

# 校验内容并触发 dev 的渠道与公告发布；普通检查不调用。
[script]
app-service-publish:
    python3 scripts/lib/toolchain.py release publish

# 显式触发 main 的服务器部署；普通检查不调用。
[script]
app-service-deploy:
    python3 scripts/lib/toolchain.py release deploy

# 生成使用情况看板 JSON，不联网，部署见应用服务手册。
app-service-dashboard output="dist/app_service_dashboard/ubaa.json":
    python3 scripts/release/app_service_dashboard.py --output "{{output}}"

# 生成供维护者查看的错误诊断看板 JSON。
app-service-diagnostics-dashboard output="dist/app_service_dashboard/diagnostics.json":
    python3 scripts/release/app_service_dashboard.py --maintenance --output "{{output}}"

# 只读核对网站正文摘要和应用内嵌入的政策。
privacy-policy-check:
    bash scripts/tools/python.sh scripts/check/app_service/privacy_policy.py

# 显式更新应用内政策；修改正文后须先更新来源中登记的摘要。
privacy-policy-generate:
    bash scripts/tools/python.sh scripts/check/app_service/privacy_policy.py --write

docs-link-check:
    python3 scripts/check/docs_links.py

# 显式联网读取服务器上指定构建的公开清单，校验后写入文档站下载页数据。
[positional-arguments]
docs-download-sync *args:
    @python3 scripts/lib/recipe.py docs-download-sync "$@"

tool-version-check:
    python3 scripts/check/tool_versions.py

# 与 CLI 二进制合同相同的命令扫描，文档和脚本改动也必须执行。
cargo-lock-check:
    python3 scripts/lib/cargo_locks.py

# 显式联网更新 RustSec advisory 数据库并运行 cargo-deny；不属于纯校验门禁。
dependency-audit:
    bash ./scripts/release/dependency-audit.sh

# 检查仓库候选 Shell，显式排除锁定 Cargokit；路径全程使用 NUL 分隔。
shell-check:
    bash ./scripts/check/shell.sh lenient

# 与 shell-check 扫描范围相同，但要求 ShellCheck 0.12.0 可执行文件存在。
shell-check-strict:
    bash ./scripts/check/shell.sh strict

# 生成不含签名、账号或真实响应的无签名 RC 依赖/源码校验报告。
[positional-arguments]
release-preflight *args:
    @python3 scripts/lib/recipe.py release-preflight "$@"

[script]
[positional-arguments]
verify-live *args:
    bash ./scripts/live/verify.sh "$@"

[positional-arguments]
core-live *args:
    bash ./scripts/live/core-live.sh "$@"

# 固定 SDK 下重生成 FRB 绑定并要求零漂移。
[env("CARGO_INCREMENTAL", "0")]
flutter-codegen-check:
    bash ./scripts/check/flutter-codegen.sh

# 固定官方 Flutter SDK 下统一解析依赖、一次格式与静态分析，再逐包测试。
flutter-check:
    bash ./scripts/check/flutter-workspace.sh

# Cargokit 独立于 Pub workspace，使用自己的锁文件运行构建工具回归。
cargokit-test:
    cd packages/ubaa_bindings/cargokit/build_tool && just dart pub get --enforce-lockfile
    cd packages/ubaa_bindings/cargokit/build_tool && just dart test

# 显式准备根 Pub workspace 的正式包和测试辅助包锁定依赖，供离线材料收集使用；不运行测试。
flutter-dependencies:
    bash ./scripts/check/flutter-workspace.sh dependencies

# 普通测试快速入口，例如 just flutter-test ubaa_host test/features/grades。
[positional-arguments]
flutter-test *args:
    @python3 scripts/lib/recipe.py flutter-test "$@"

# 默认定位手写源码；历史验收元数据不混入结果。
source-files:
    @python3 scripts/lib/source_files.py

prune-target:
    python3 scripts/build/cache.py prune-target

# 不访问学校或设备的 Python 行为合同。
script-test:
    bash scripts/tools/python.sh scripts/tools/run_python_tests.py
    node --test scripts/tests/checks/ohos_hvigor_test.cjs

# 显式联网准备固定开发依赖；检查入口本身不安装依赖。
quality-tools-bootstrap:
    bash scripts/bootstrap/quality-tools.sh

module-check:
    bash scripts/tools/python.sh scripts/check/module_graph.py

# 在当前原生 runner 构建指定平台；例如 platform=macos、android-apk、ios-simulator。
[positional-arguments]
[script]
flutter-build *args:
    python3 scripts/lib/recipe.py flutter-build "$@"

# 构建桌面命令入口，Linux 产物不依赖图形会话。
command-build platform="host" mode="release":
    python3 scripts/build/command.py {{platform}} {{mode}}

# 只读显示仓库内各类构建缓存占用；不删除任何文件。
cache:
    python3 scripts/build/cache.py show

# 按范围清理可重建缓存，例如 just cache-clean rust-incremental ohos；范围见 just cache。
[positional-arguments]
cache-clean *args:
    @python3 scripts/build/cache.py clean "$@"

# 检查已构建 Flutter 产物结构；macOS 还核验实际签名权限，不执行签名或安装。
[positional-arguments]
flutter-artifact-check *args:
    @python3 scripts/lib/recipe.py flutter-artifact-check "$@"

# 固定 OHOS fork、CLI/API26、native SDK 和 HAP 构建门禁。
[positional-arguments]
[env("CARGO_INCREMENTAL", "0")]
[script]
ohos-check *args:
    python3 scripts/lib/recipe.py ohos-check "$@"

# 登记原生能力、FFI 和最小宿主 smoke，默认设备由平台回退。
integration-check:
    python3 scripts/check/integration_catalog.py check

integration-list:
    python3 scripts/check/integration_catalog.py list

[positional-arguments]
[env("CARGO_INCREMENTAL", "0")]
integration-test *args:
    @python3 scripts/lib/recipe.py integration-test "$@"
