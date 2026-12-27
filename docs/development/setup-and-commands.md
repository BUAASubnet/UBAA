# 开发环境与命令

本页汇总工具安装、`.env` 配置、目录命名、日常检查、按需 CI 复现、构建发布及真实验证命令。工程与测试规范见[工程规范与测试](engineering-and-testing.md)，新增功能路径见[新增功能指南](adding-a-feature.md)。除另有说明外，命令都在仓库根目录执行。

## 工具与版本

精确版本以 [`scripts/tools/versions.env`](../../scripts/tools/versions.env) 为准。

| 工具 | 版本或能力 | 用途 |
|---|---|---|
| Git、Bash、just | Git 支持 worktree；Bash 3.2+；just 1.59.0 已验证 | 脚本与任务入口；`just doctor` 核对 |
| Rustup、Rust、rustfmt、Clippy | `rust-toolchain.toml`：Rust 1.100.1 | Rust 构建、测试、文档与静态检查 |
| Python | 3.11+，含 venv、pip | 门禁与质量工具环境（依赖锁：`scripts/tools/requirements.txt`） |
| ShellCheck | 精确 0.12.0 | `check-strict`；可通过 `UBAA_SHELLCHECK_BIN` 指定 |
| cargo-deny | 精确 0.22.3 | `just dependency-audit`（显式联网 RustSec 审计） |
| 官方 Flutter / Dart | Flutter 3.50.1、Dart 3.14.0（锁定提交） | 根 Pub workspace（3 个正式包 + `ubaa_test_support`）与官方宿主 |
| FRB codegen / cargo-expand | 精确 2.13.0 / 1.0.129 | FRB 绑定生成与零漂移校验 |
| ripgrep、zip/unzip、file、tar、curl、SHA-256 | 平台可用版本；tar 支持 xz | 源码清单、归档与摘要校验 |
| Node.js、npm | Node 26（>= 26.13.1） | `docs/site/`（独立 `package.json`）、根目录内容校验工具及 `services/app_service/` |
| OHOS Flutter | tag `3.44.9+ohos-1.0.0`（锁定提交） | OHOS 独立 SDK，不可用官方 SDK 替代 |
| DevEco / SDK / JDK | DevEco/CLI 26.0.0.821、API26、Hvigor 6.26.4、ohpm 26.0.0.630、JDK 17+ | OHOS 检查与构建（Android 用对应 Gradle/JDK） |
| 平台构建工具 | Apple: Xcode/CocoaPods；Android: SDK/NDK；Linux: Clang/CMake/Ninja/GTK/libsecret；Windows: MSVC C++ 桌面工具 | 原生构建；用 `just flutter doctor -v` 核对 |

平台目标矩阵见[平台矩阵](../architecture/flutter-platforms.md)。

## 快速上手

整个过程不需要学校账号，也不请求学校服务。

```bash
git clone https://github.com/BUAASubnet/UBAA.git UBAA2
cd UBAA2
(umask 077; cp -n .env.example .env)   # 填写 UBAA_FLUTTER_HOME 为官方 Flutter SDK 绝对路径
just setup                              # 安装锁定工具、启用 .githooks 并准备依赖
just doctor                             # 只读核对锁定版本
just flutter doctor -v                  # 核对本机原生工具链
```

构建并启动本机桌面 Debug 版（`host` 按当前系统选 macOS / Linux / Windows，首次 Cargokit 编译较慢）：

```bash
just flutter-build platform=host mode=debug
cd apps/ubaa_flutter && just flutter run -d macos
```

HarmonyOS 使用独立 SDK 和 DevEco，步骤见 [OHOS 宿主说明](../../apps/ubaa_ohos/README.md)。macOS 本机开发钥匙串固定签名见[官方宿主说明](../../apps/ubaa_flutter/README.md)。

## 工具链调用规则

- Dart/Flutter 一律通过 `just dart`、`just flutter` 调用，OHOS 用 `just flutter-ohos`；不直接使用 PATH 中的 SDK。转发保留调用目录与自由参数。
- 脚本通过 `scripts/lib/toolchain.py` 按白名单加载根目录 `.env`；已导出的同名环境变量优先。
- 机密只交给需要它的入口：普通命令只读非机密键；签名参数只交给对应平台构建命令；学校账号只交给显式真实验证入口；部署密钥仅用于受保护部署作业；云盘发布账号仅由服务器读取，不进 CI。
- Python 质量工具缺失时显式重跑 `just quality-tools-bootstrap`；普通检查不会隐式安装依赖。
- 按需环境：文档站 `npm --prefix docs/site ci && npm --prefix docs/site run build`（或根目录 `npm ci && npm run docs:build`）；应用服务 `just app-service-check`（需 PostgreSQL 17 工具）；OHOS `rustup target add aarch64-unknown-linux-ohos && bash apps/ubaa_ohos/scripts/check-toolchain.sh`。
- Cargokit Rust 版本在 `crates/ubaa_flutter_bridge/cargokit.yaml` 维护，与 `rust-toolchain.toml` 由 `just tool-version-check` 同步核对；`just cargokit-test` 运行其独立锁文件测试。Windows MSVC 目标已在 CMake 设置 `/utf-8`。

## 环境变量与签名

根目录 `.env` 是本机唯一环境配置文件（macOS/Linux 权限 `0600`，严禁暂存），完整键表见 [`.env.example`](../../.env.example)。语法只支持 `KEY=value`、引号和注释（不经 Shell 执行）；非机密值支持 `$HOME` 和 `${VAR}`，账号和 Token 按字面读取。

| 变量 | 说明 |
|---|---|
| `UBAA_FLUTTER_HOME` | 必填：官方 Flutter SDK 根目录（含 `bin/flutter`） |
| `UBAA_OHOS_FLUTTER_HOME`、`UBAA_DEVECO_HOME`、`UBAA_HMOS_SDK_HOME`、`UBAA_OHOS_NODE_HOME` | OHOS 工具链路径；`UBAA_OHOS_NO_CODESIGN=1` 仅允许无签名 debug HAP |
| `UBAA_FRB_CODEGEN`、`UBAA_SHELLCHECK_BIN` | 可选：覆盖锁定 FRB codegen / ShellCheck 0.12.0 路径 |
| `UBAA_QUALITY_TOOLS_DIR`、`UBAA_RELEASE_REPORT_DIR`、`UBAA_UI_EVIDENCE_DIR` | 质量环境缓存、发布 preflight 输出与 `.ubaa_local/` 下的 UI 媒体目录 |
| `UBAA_APP_SERVICE_URL`、`UBAA_DISTRIBUTION_CHANNEL` | 客户端应用服务地址与渠道（`github`、`app_store`、`app_gallery`）；任一为空则停用 |
| `UBAA_TEST_USERNAME`、`UBAA_TEST_PASSWORD` | 学校账号凭据主名称（兼容旧名 `UBAA_USERNAME`、`UBAA_PASSWORD`），仅交给显式真实验证入口 |

其他配置来源：渠道清单在 [`services/app_service/config/channels.json`](../../services/app_service/config/channels.json)，公告与隐私政策在 `docs/site/`，工具链版本在 `scripts/tools/versions.env`，产品版本在 `version.toml`。

### 构建签名参数

- Android 使用 `ANDROID_STORE_FILE`、`ANDROID_STORE_PASSWORD`、`ANDROID_KEY_ALIAS`、`ANDROID_KEY_PASSWORD`；OHOS 使用 `OHOS_*` 六项（加 `OHOS_CERT_FILE`、`OHOS_PROFILE_FILE`，可选 `OHOS_SIGN_ALG` 默认 `SHA256withECDSA`），Debug 用独立 `OHOS_DEBUG_*`。
- 每组参数按整组从进程环境或 `.env` 取值，不混用；二进制证书/keystore 保存在 `.sign/`（`.env` 只引用路径）。仅最终 SDK 构建步骤读取签名环境变量；Apple 签名继续使用 Keychain/Xcode，详情见[签名手册](../runbooks/app-signing.md)。

### 调用时与测试内部变量

常用调用期覆盖：`UBAA_VERIFY_DATE`、`UBAA_VERIFY_CAMPUS_ID`（live CLI）、`UBAA_CONFIG_DIR`（私有隔离目录）、`UBAA_CORE_LIVE_BINARY` / `UBAA_CORE_LIVE_BUILD` / `UBAA_CORE_LIVE_SCRIPT`。旧配置可用 `python3 scripts/lib/toolchain.py migrate` 迁移。`UBAA_CODESIGN_BIN`、`UBAA_CONTRACT_ROOT`、`UBAA_TYPESCRIPT`、`UBAA_NETWORK_PLUGIN_SOURCE`、`UBAA_RUST_CRATE_DIR` 等仅供测试或构建内部使用。

### HarmonyOS 的 GitHub 托管构建

完整原生验收与 Release 在 GitHub Ubuntu 24.04 runner 由 `scripts/bootstrap/ohos.sh` 安装锁定 Flutter OHOS、DevEco CLI 26.0.0.821、API26 与 runner 预装 JDK 21；归档校验 `versions.env` 中的固定摘要。检查作业构建无签名 Debug HAP，Release 在 `release-production` 环境签名并构建商店 APP 包。

## 检查选择与完成条件

日常开发运行聚焦测试；提交前运行 `just check-fast`，推送前运行 `just check-fast push`（`.githooks` 自动兜底，安装入口 `just install-hooks`，紧急跳过设 `UBAA_SKIP_FAST_HOOK=1`）。全量单测、多端构建与完整验收由远端 CI 承担，规则见 [AGENTS.md](../../AGENTS.md#验收)。

需要按需查看检查范围或复现 CI 失败时，使用单一变更路由器 `scripts/check/ci/changes.py` 驱动的入口（基线传入开始工作的提交）：

```bash
just check-plan base=<开始提交>
just check-changed base=<开始提交>
just check-changed base=<开始提交> mode=full   # 仅在维护者明确要求时运行
```

| 改动域 | 按需 `check-changed` 范围 |
|---|---|
| Markdown、文档图片 | L1：敏感扫描、差异空白、文档断链；文档站或其配置变化时另构建站点 |
| 脚本、justfile、workflow | L1：敏感扫描、差异空白、`just script-check scoped` 及专项检查 |
| 应用服务源码、配置、Schema、样例 | 追加 `just app-service-check`；Schema/样例变化触发完整验收 |
| 公告、渠道、内容校验与发布工具 | `just app-service-content-check`；涉及站点时另构建文档站 |
| 网站隐私政策或应用内生成物 | `just privacy-policy-check`（摘要、元数据与生成物） |
| 普通 Rust / CLI 展示代码 | L1：敏感扫描、差异空白与 `just check` |
| 普通 Dart 展示代码或测试 | 按 Workspace 依赖选择受影响包 |
| 安全、协议、并发、存储、Bridge/FFI、依赖或未知影响 | L1+（追加 `check-risk`）或完整验收；OHOS 改动另提示 `just ohos-check` |

FRB 生成检查在 Bridge API、生成文件、生成配置或依赖锁变化时触发；Core 内部改动不额外重生成。

常用命令一览：

| 命令 | 作用 |
|---|---|
| `just check-fast [commit\|push]` | 按改动域秒级快检：`commit` 跑敏感扫描、差异空白、格式、合同版本与文档/Shell 轻检查；`push` 追加 `flutter analyze` 与 `cargo clippy --locked` |
| `just check-sensitive` | 分别扫描 Git index blob 与未忽略工作区候选，错误失败关闭 |
| `just docs-link-check` | 只读检查全部受跟踪及新增 Markdown 的本地文件、站内路由和标题锚点 |
| `just tool-version-check` / `just version-check` | 校验工具链版本镜像、Action SHA 与根 `version.toml` 同步状态 |
| `just contract-version-check` | 核对 CLI `CLI_JSON_SCHEMA_VERSION` 与 Core/服务端/`app-service.schema.json` 版本 |
| `just app-service-check` | 按独立锁文件安装依赖，运行格式、类型、构建、运行时 `ajv` Schema 样例与隔离 PostgreSQL 测试 |
| `just app-service-content-check` | 校验渠道配置与正式公告，用合成公告和假 `gh` 验证站点构建与发布边界 |
| `just privacy-policy-check` / `just privacy-policy-generate` | 只读核对或显式生成应用内离线隐私政策 Dart 常量 |
| `just app-service-e2e` | 显式回环联调 Core、Dart FFI、Node.js 与隔离 PostgreSQL（不进 CI；`CI` 非空或 `UBAA_TELEMETRY=0` 直接失败） |
| `just dependency-audit` | 显式联网运行锁定 cargo-deny（advisories/licenses/bans/sources），不随普通检查隐式执行 |
| `just shell-check` / `just shell-check-strict` | `bash -n` 与 ShellCheck 0.12.0 检查 |
| `just script-check [all\|scoped]` | 严格 ShellCheck、脚本自测、原生清单、构建输入闭合、合同版本与专项检查 |
| `just check` / `just check-risk` / `just check-strict` | L1 Rust 检查 / 追加 `core-test-contract` / 严格全套脚本与 Rust workspace 验收 |
| `just flutter-check` | 对根 Pub workspace 4 个成员执行一次锁定 `pub get`、格式、静态分析与逐包 test |
| `just flutter-test ubaa_app test/<路径>` | 固定 SDK 的包内聚焦测试 |
| `just flutter-codegen` / `just flutter-codegen-check` | 清空并重生成 FRB 2.13.0 绑定（禁用 Web），或校验与 HEAD 零漂移 |
| `just core-test-contract` | 关闭 `ocr` 检查 Core 编译/文档/手动验证码，再开 `test-support` 全目标测试并核对生产未启用测试接口 |
| `just integration-list` / `just integration-check` / `just integration-test` | 查看、校验并运行 `scripts/integration-tests.json` 登记的原生能力与 FFI/smoke 用例（`suite=ci-isolated` 逐文件运行） |
| `just script-test` / `just cargokit-test` / `just source-files` | Python/OHOS 脚本合同测试、Cargokit 测试、手写源码清单 |

`scripts/lib/recipe.py` 规范化的带参数 recipe（`flutter-build`、`flutter-test`、`check-plan`、`check-changed`、`ohos-check`、`integration-test`、`release-preflight`、`version`、`docs-download-sync`）同时支持位置参数和 `key=value`；`check-fast`、`script-check` 等仅接受位置参数。

## 当前 CI 的实际范围

| 工作流 | 触发与作用 |
|---|---|
| [`dev.yml`](../../.github/workflows/dev.yml) | 推送 `dev`、目标为 `dev` 的 PR 或手动：按改动检查脚本、Rust、受影响 Flutter 包与应用服务 |
| [`dev-nightly.yml`](../../.github/workflows/dev-nightly.yml) | 定时或手动固定 `dev` 候选，未通过时复用 `ci.yml` 执行完整验收 |
| [`ci.yml`](../../.github/workflows/ci.yml) | `main` PR、手动、发布与夜间复用：完整 Rust/Flutter、FRB、依赖审计、应用服务、文档站与原生矩阵，`main-required` 汇总 |
| [`flutter-platforms.yml`](../../.github/workflows/flutter-platforms.yml) | 构建 Linux/Windows/macOS/iOS simulator、Android 三架构 APK，macOS 原生与 FFI 集成，Linux 安全存储，OHOS 无签名 Debug HAP |
| [`worker.yml`](../../.github/workflows/worker.yml) | PR 仅检查；`main` 在 `app-service-production` 环境部署 Node.js 应用与 PostgreSQL Schema |
| [`app-content.yml`](../../.github/workflows/app-content.yml) | `dev` 渠道/公告改动：校验后在 `docs-production` 替换线上渠道和公告 |
| [`docs.yml`](../../.github/workflows/docs.yml) | `dev` 文档站改动构建并部署至自有服务器 + Cloudflare CDN；PR 仅构建 |
| [`release.yml`](../../.github/workflows/release.yml) | `main` 手动：固定候选、复用完整验收、构建正式包、上传草稿/服务器/云盘与商店；另有 `release-distribute.yml` 与 `release-published.yml` |

第三方 Action 使用完整 SHA 锁定；`main` 完整验收无路径过滤；Rust 静态检查/测试覆盖 Linux、Windows、macOS；文档站本地检查为 `npm run docs:build`。

## 桌面命令构建

在目标系统运行 `just command-build host release`（使用根 `Cargo.lock` 与 `version.toml`）：

| 平台 | 独立构建输出 | App 内位置 |
|---|---|---|
| Linux | `dist/command/linux/ubaa-cli`（可由 `UBAA_COMMAND_BUILD_DIR` 覆盖） | `bundle/ubaa-cli` |
| macOS | `dist/command/macos/ubaa-cli` | `UBAA.app/Contents/MacOS/ubaa-cli` |
| Windows x64 | `apps/ubaa_flutter/build/windows/x64/runner/Release/ubaa-cli.exe` | 与 `UBAA.exe` 同目录 |

Linux 需 `pkg-config`、`g++`、`libsecret-1-dev`、`libglib2.0-dev`；Windows 需 MSVC C++ 桌面工具与 `rc.exe`；macOS 单独构建用本机目标，App 内按 Xcode `ARCHS` 构建。

## 构建与发布命令

| 命令 | 作用 |
|---|---|
| `just version [<版本号> <构建号>]` | 按根 `version.toml` 同步产品版本与构建号（也支持 `version=… build=…`） |
| `just flutter-build platform=<目标> mode=debug` | 官方目标（`host`/`macos`/`linux`/`windows`/`android-apk`/`ios-simulator`）原生构建 |
| `just cache` / `just cache-clean <范围…>` | 查看或按范围清理可重建缓存；`.ubaa_local` 只显示不清理 |
| `UBAA_OHOS_NO_CODESIGN=1 just ohos-check mode=debug` | 固定 OHOS fork 与 DevEco/API26 无签名 Debug HAP（不可用于发布或设备证据） |
| `just flutter-artifact-check macos <路径>/UBAA.app` | 只读检查产物结构与签名权限（macOS 要求 `Sandbox=false` 与联网权限） |
| `just release-preflight [绝对目录]` | 默认 `mode=strict` 生成 Dart/OHOS 许可材料（`mode=report` 不以状态 3 阻断） |
| `bash scripts/release/store-screenshots.sh [--all-sizes\|--appgallery\|--appgallery-tablet]` | 无头合成数据渲染商店宣传图到 `dist/store_screenshots/` |
| `just app-service-publish` / `just app-service-deploy` | 校验并触发 `dev` 内容发布 / `main` 应用部署 |
| `just app-service-dashboard` / `just app-service-diagnostics-dashboard` | 生成使用情况与维护者错误诊断 Grafana 看板 JSON（`dist/app_service_dashboard/`） |
| `just docs-download-sync <tag> <构建号>` | 读取公开 `release.json` 校验后同步 `docs/site/download.json` |

`ios-simulator` 探测到 Xcode 27.2 的 `lipo -verify_arch` 参数解析错误时，自动按本机架构回退 `FLUTTER_XCODE_ARCHS`（显式值优先）。本地构建非正式发布的 Release 测试包时，可叠加 `CARGO_PROFILE_RELEASE_LTO=thin CARGO_PROFILE_RELEASE_CODEGEN_UNITS=16`（Android 单架构可配合 `ANDROID_TARGET=android-arm64 ANDROID_ABI=arm64-v8a`）跳过 Fat LTO 与单核代码生成，避免修改 `Cargo.toml`。发布、签名与回退细节见[发布手册](../runbooks/flutter-release.md)。

## 来源对照与真实验证

认证、读取或写入协议变更按[协议门禁](../../AGENTS.md#协议门禁)完成脱敏实证与 Fixture 测试后，按授权串行执行两条路线（只接受 `direct`/`webvpn`，禁止用 `auto` 代替）：

```bash
just verify-live mode=direct
just verify-live mode=webvpn
```

可用 `feature=auth route=direct` 缩小授权范围。`verify-live` 只读、不验证写入；凭据经 stdin 交给 `tools/core_live`，只输出安全摘要。详细操作与失败记录见[只读验证手册](../runbooks/live-readonly-verification.md)。纯展示、文档或测试整理不请求学校。

## 网络与写入边界

- 普通检查不访问学校服务；`just dependency-audit`、`just docs-download-sync`、`just app-service-publish`、`just app-service-deploy`、`just setup` 与 `just quality-tools-bootstrap` 属于显式联网入口。
- `just app-service-check` 与 `just app-service-content-check` 的 `npm ci` 可能访问 npm registry；测试本身仅用本地 Node.js、PostgreSQL 与合成夹具。
- `just app-service-e2e` 仅在 `target/test_tmp/` 创建隔离回环环境，不进 CI。
- 门禁 recipe 设置 `CARGO_INCREMENTAL=0` 避免积累一次性缓存；日常开发保留增量。
- 锁文件、parser、lint 或生成检查失败时排查根因，不通过放宽规则、删除测试或手改生成物绕过。

## 目录命名

- 项目自有目录用下划线分隔（如 `crates/ubaa_core`、`scripts/live/offline_startup`）；保留 `packages/ubaa_bindings/cargokit/`（第三方源码）和 Android `res/drawable-*` 等框架限定目录。
- 交付产物放 Git 忽略的 `dist/<类别>/`；本地运行证据放 `.ubaa_local/<任务>/`（权限 `0700`）；测试临时文件放 `target/test_tmp/<测试套件>/<运行>/`（可通过 `UBAA_TEST_TMP` 覆盖）。
- 较早 checkout 若 CocoaPods 仍使用旧脚本，在 `apps/ubaa_flutter/macos` 或 `ios` 执行 `pod install --no-repo-update`。

## 文档链接范围

`docs-link-check` 只读检查当前全部受跟踪及新增 Markdown 的本地文件、站内路由和标题锚点（排除锁定的 `packages/ubaa_bindings/cargokit/`），不请求外站。
