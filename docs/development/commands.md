# 开发命令与门禁

本文供开发者和维护者查找命令：日常开发、提交前检查、PR/CI 和发布验收各该运行什么、会产生哪些副作用。内容与当前 [justfile](../../justfile) 和工作流一致；实际验证结果见[状态页](../project/status.md)，术语见[术语表](glossary.md)。

## 工具与准备

Dart/Flutter 一律经项目转发调用，规则见 [工具链调用规则](setup.md#工具链调用规则)；安装步骤和变量见[开发环境](setup.md)。转发保留参数、空参数与调用目录，Shell 参数仍须正常加引号：

```bash
just dart --version
just flutter doctor -v
just flutter-ohos --version
```

| 命令 | 实际作用 |
|---|---|
| `just setup` | 显式联网准备本机环境：依次安装缺失的锁定工具、启用 `.githooks` 并执行下列准备命令，已一致项跳过；不改写已有 SDK 或 `.env` |
| `just install-hooks` | 配置本仓库 `core.hooksPath=.githooks`，在 `pre-commit` / `pre-push` 自动执行 `just check-fast`（紧急跳过可设 `UBAA_SKIP_FAST_HOOK=1`） |
| `just doctor` | 只读对照本机工具与 `versions.env`，不联网；必需项不符时退出 1 |
| `just quality-tools-bootstrap` | 显式安装带版本与哈希锁的 Python 质量依赖 |
| `cargo fetch --locked` | 显式预取锁定 Cargo 依赖 |
| `just flutter-dependencies` | 准备根 Pub workspace 的八个成员（七个正式包、`ubaa_test_support`）锁定依赖，不运行测试 |

## 模拟校园调试应用

在 Mac 上准备 Flutter、CocoaPods、Xcode 和对应的 Rust 目标。iOS 先在 Simulator 启动一台 iPhone。两个入口都使用独立的调试应用 `cn.edu.ubaa.campussim`，保留终端进程，按 Ctrl+C 结束本次运行。

```bash
just campus-sim macos
just campus-sim ios
just campus-sim ios --device <已启动的模拟器UDID> --no-build
just campus-sim macos --no-build --reset
```

- 仅用合成账号 `fixture-user`、`fixture-peer`，口令均为 `fixture-password`。通过应用登录、切号。学校请求和应用服务只到本机；未提供的资源和外链不能打开。`--fault` 支持 `offline`、`timeout`、`expired`、`ineligible`、`business` 或 `unknown`，不传则正常运行。
- 每个账号初次打开助手时有 A、B 两个独立收件方，默认都是本机模拟。需要真实模型时显式传 `--model`，例如 `just campus-sim macos --model`。只有 A 经主机中继请求真实模型，B 仍使用本机模拟。仅发送合成数据，不在应用里填入真实凭据。中继只读取主树权限为 `0600` 的 `.env` 中的 `UBAA_AI_API_URL`、`UBAA_AI_API_MODEL`、`UBAA_AI_API_KEY`，CI 禁止启用。
- 模型列表和授权保存在独立 Keychain 服务中。重启会更换临时票据，原收件方的设置不变。A 切换模拟和真实模型、服务地址或模型变化时会更换服务标识并清除原授权。删除全部模型后重启仍保持空列表。需要恢复两个默认收件方时，用 `--init-models` 启动并打开助手，已有非空列表不变。
- `--no-build` 复用该端上次的专用构建。修改应用、Rust 或构建参数后应去掉该选项。模拟学校状态与构建产物按端保存在 `.ubaa_local/campus-sim/`。macOS 应用数据位于 `macos/config/`，iOS 位于独立模拟器应用容器。`--reset` 重置当前端的模拟学校、应用配置和偏好。iOS 同时重置模拟应用的专用 Keychain。多台模拟器之间切换时，学校状态仍按 iOS 端共享，应用数据各自独立。
- macOS 在 `macos/config/.campus-keychain` 记录目录归属和随机服务标识，密钥只保存在系统钥匙串。普通启动复用该服务。已有数据缺少有效标识或目录变更时，应用停止启动。要保留历史，请保留原目录和标识；确认放弃本目录旧模拟数据后，才使用 `--reset`。
- macOS 重置会换用新服务，只请求删除能确认属于当前目录的旧服务条目。不会读取或删除旧版共享服务、其他目录的服务或无法确认归属的条目。若系统提示授权，请核对应用和服务后自行决定；可在终端按 Ctrl+C 退出。旧服务清理失败时应用停止重置，不会自动重试。启动器可能已重置模拟学校和中继状态。

**演练博雅上下课。** 分别用两个账号选修“图论与城市交通”。`fixture-user` 的课程没有签到点，“已选”中的上课、下课按钮均置灰，助手在逐条确认和全部权限下都不能办理。`fixture-peer` 的课程配有合成签到点，可以依次上课、下课，刷新“已选”核对考勤状态。两个账号都不请求设备定位。模拟学校不判定迟到、早退或考核结果。

默认模拟模型不识别上下课委托。[助手考勤测试](../../apps/ubaa_flutter/test_ux/sim_campus_boya_test.dart)直接提供办理决定和用户交互回调，验证无签到点时，助手在逐条确认和全部权限下都不询问、不提交；有签到点时，用户拒绝、办理成功或回执丢失后，助手都不会重复执行同一请求。

## 检查选择与完成条件

本地开发运行所需的聚焦测试；提交前运行 `just check-fast`，推送前运行 `just check-fast push`（或通过 `.githooks` 自动拦截）以提前拦住敏感信息、格式、结构守卫与静态分析问题。全量单测、多端构建与完整验收由远端 CI 承担，具体规则见 [AGENTS.md](../../AGENTS.md#验收)。

以下入口用于按需查看检查范围或复现 CI。基线传入开始工作时的提交，这样即使工作树已干净，已提交的改动也会被纳入：

```bash
just check-plan base=<阶段开始提交>
just check-changed base=<阶段开始提交>
```

- `just check-changed` 默认覆盖暂存、未暂存、未跟踪、移动与删除；显式基线还覆盖分支上的提交。它调用 `scripts/check/changed_checks.py`，自动选择 L1 或 L1+。
- 手写源码或自有 Dart 包的 pubspec 改动会选中 `just structure-source-check`。手写 Dart 源码、Pub 清单或 Dart AST 检查器改动还会选中 `just structure-dart-check`。手写 Rust 源码、Cargo 工作区配置或 Rust 结构检查器改动会选中 `just structure-rust-check`。脚本或完整验收已包含的检查只执行一次。
- `mode=full` 用于完整确定性验收，本地仅在维护者明确要求时运行。仓库没有 `mode=push`。

| 改动 | 按需运行 `check-changed` 时的选择范围 |
|---|---|
| 根目录或已知工程目录中的 Markdown、文档图片 | L1：敏感扫描、差异空白、文档断链与静态 Cargo 命令锁定扫描。文档站及其 npm 配置另运行站点构建 |
| 普通脚本、justfile、workflow | L1：敏感扫描、差异空白、`just script-check scoped` 和 Cargo 命令锁定扫描。按路径追加专项检查 |
| 应用服务源码、配置、Schema、共享样例及相关门禁脚本 | 在原有检查范围上增加 `just app-service-check`；Schema 和共享样例仍触发完整验收 |
| 公告来源、渠道配置、应用服务发布工具或内容校验及其依赖 | 运行 `just app-service-content-check`；公告来源、站点代码或共用解析器变化时另构建文档站 |
| 网站隐私政策或应用内政策生成物 | 检查正文摘要、元数据和生成物；完整与脚本门禁已包含政策检查 |
| 普通 Rust / CLI 展示代码 | L1：敏感扫描、差异空白、`just structure-source-check`、`just structure-rust-check` 和 `just check` |
| 普通 Dart 展示代码、资源或测试 | Dart 手写源码执行结构检查。生产代码沿本地普通依赖和开发依赖选择消费者，普通测试只检查所属包 |
| 原生平台目录或原生测试 | 官方宿主按路径选择 Flutter 包和对应原生集成用例。FFI 或安全边界按高风险路径追加专项检查，OHOS 另行验证 |
| 安全、协议、并发、存储、公共合同、跨语言边界、依赖配置或未知影响 | L1+ 或完整确定性验收，由选择脚本按路径和依赖结果决定；无法判断时进入完整验收 |

认证与会话、缓存持久化、写入、Bridge/FFI、凭据和签名等路径由选择器判定为 L1+。L1+ 在相关 Rust 检查上增加 `check-risk`，并按改动选中 Flutter 消费者和原生专项。依赖配置或无法识别的路径可能触发完整验收。

- 路径选择不能判断所有语义。发现具体覆盖缺口时补充相应测试，并由远端 CI 验收；不因安全、协议、并发、存储或跨语言分类自动运行本地完整验收。
- 按需运行选择器时，未知路径或无法解析的本地依赖会选中完整验收；本地是否执行仍遵循维护者明确要求的规则。
- OHOS 改动另外提示 `just ohos-check` 和对应设备验证。

FRB 生成检查的触发条件：

- Bridge API 源码、生成文件、生成配置及依赖配置/锁文件变化时执行。Bridge 测试和平台接线不单独触发重生成。
- Core 的认证、缓存等内部变化执行完整相关测试，未改变生成输入时不额外重生成。
- 未知影响和显式 `mode=full` 保留生成检查，使用 `CARGO_INCREMENTAL=0 CARGO_BUILD_JOBS=1`。

按需复现检查时使用同一基线，确保覆盖已经提交的改动。全量 Flutter、原生集成和生成检查由远端 CI 按候选提交执行，分别记录本地聚焦测试与远端结果。

修改门禁或测试框架时，本地运行受影响的脚本级测试和新增失败反例。完整确定性清单交给远端工作流；维护者明确要求本地运行时使用：

```bash
just check-changed base=<阶段开始提交> mode=full
```

该入口依次运行敏感扫描、差异空白、应用服务内容检查、应用服务检查、一次 `check-strict`、全部 Flutter 包、原生集成和一次 FRB 生成检查。文档站受影响时再构建站点。

- `check-strict` 已包含布局、脚本合同、版本及文档检查，不再另跑普通 `check`、`script-check` 或默认 `check-changed`。
- 维护者明确要求时，空工作树也可执行 `mode=full`。
- `check` 是 L1 的 Rust 部分，`check-risk` 是 L1+ 的 Rust 部分；`check-strict` 供 CI 和完整验收使用。
- PR/CI 保留完整相关检查，发布验收继续执行完整清单与平台专项。

原生与发布候选还要执行对应平台专项，见下文。测试、构建、设备、学校实测和发布分别记录结果。普通工程检查不请求学校服务。

各入口的实际范围：

| 入口 | 实际范围和失败条件 |
|---|---|
| `just check-fast [commit\|push]` | 按改动域执行本地快检：`commit` 覆盖敏感扫描、差异空白、格式检查、布局/目录/模块/Dart AST 守卫与文档/Shell 轻检查；`push` 追加 `flutter analyze`、`cargo clippy --locked` 与 `rust_guard`，不跑全量单测与原生构建 |
| `just structure-check` | 运行源码布局、Dart 依赖图、Dart AST 和 Rust 结构检查 |
| `just structure-source-check` | 运行 `layout-check` 和 `module-check` |
| `just structure-dart-check` | 用根 Pub 工作区的 analyzer 核对手写生产 Dart 的函数行数、参数数、构造参数数和自有枚举或 sealed 类型的 switch 兜底 |
| `just structure-rust-check` | 离线运行 Clippy 枚举通配专项，检查 Rust lint 抑制属性的理由 |
| `just layout-check` | 手写源码 1000 行以及目录命名。现有超限由 A1 baseline 限定 |
| `just check-sensitive` | 分别扫描 index blob 与未忽略工作区候选；读取或工具失败非零 |
| `just docs-link-check` | 只读检查 Markdown 相对目标、站内路由及标题锚点；历史范围见下文 |
| `just tool-version-check` | 校验版本镜像及全部第三方 Action 的 SHA 锁定 |
| `just version-check` | 只读核对根 `version.toml`、各平台与自有包声明，以及锁文件中的自有包版本 |
| `just dependency-audit` | 显式联网运行锁定版本的 cargo-deny，检查 Rust advisories、licenses、bans 和 sources；缺少固定工具或版本不符失败 |
| `just contract-version-check` | 核对 CLI/Bridge 代码常量、JSON Schema 和 Dart 接受版本，以及应用服务 Schema、Core 与服务端的版本 |
| `just app-service-check` | 检查 `feature` 与 `error_kind` 枚举，按应用服务的独立锁文件安装 npm 依赖，运行格式、类型、构建、Schema 样例与隔离 PostgreSQL 测试。使用 `scripts/tools/versions.env` 中的 Node 主版本 |
| `just app-service-content-check` | 按站点 npm 锁文件安装依赖，校验渠道配置与正式公告；用合成公告验证网站构建和列表，用模拟的 `gh` 命令验证发布与部署的触发和前置条件 |
| `just privacy-policy-check` | 使用固定 Python 工具只读核对网站政策的版本、正文摘要、变更要点和应用内生成物；由按改动检查、`script-check` 与 `check-strict` 调用 |
| `just privacy-policy-generate` | 更新应用内的 Dart 政策常量，供各宿主编译使用。修改正文后按校验提示更新来源摘要，按[合同第 3.1 节](../contracts/app-service.md#31-状态)判断是否升版，再生成并提交。正文使用标题、段落、无序列表及普通行内标记；加粗样式和外部链接的可读地址均保留 |
| `just app-service-e2e` | 显式联调 Core、真实 Dart FFI 与宿主。先准备锁定 Node 主版本、应用服务依赖（`just app-service-check`）和 Flutter 依赖（`just flutter-dependencies`）。用 Debug 构建、回环 HTTP 和隔离的本地 PostgreSQL/JSON 配置验证上传、丢响应重试、关闭清理、删除交错、跨进程重启、更新门控及公告已读；用本机 `openssl` 生成自签证书检查 TLS 拒绝。`CI` 非空或 `UBAA_TELEMETRY=0` 时直接失败，普通检查和 CI 不调用 |
| `just shell-check` / `just shell-check-strict` | 全部候选 Shell 运行 bash -n；严格模式必须存在 ShellCheck 0.12.0，宽松模式缺失时明确 SKIP |
| `just cargo-lock-check` | 静态扫描文档、Shell、workflow 与 justfile 中的 Cargo 命令锁定要求，与 CLI 二进制合同使用相同范围和规则，无需编译 Rust |
| `just script-check` | 严格 ShellCheck、脚本自测、原生清单、源码布局和依赖图、合同版本。默认还执行文档、版本、Cargo 命令锁定和脚本专项，`scoped` 由选择器按变更补专项 |
| `just check` | Rust 格式、选定 crate 的 Clippy 和测试 |
| `just check-risk` | 追加 Core 测试边界合同和选定 crate 的高风险检查 |
| `just check-strict` | 严格 ShellCheck、全套脚本检查和 Rust workspace 完整验收 |
| `just flutter-check` | 对根 Pub workspace 的八个成员执行一次锁定 pub get、一次 format 检查和一次多目录 analyze，再逐包 test（`UBAA_FLUTTER_TEST_JOBS` 可设并行包数，默认 1：8 核本机并行反而更慢）；golden 使用 macOS 基准 |
| `just flutter-codegen-check` | 锁定 FRB codegen 2.13.0 重生成，只写 FRB 生成路径并格式化生成 Rust 文件，默认以 HEAD 检查 index、工作区及未跟踪生成文件。验收尚未提交的候选时，设置 `UBAA_FRB_BASELINE=worktree` 比较重生成前后的文件。禁用 Web 输出 |
| `git diff --check` | 检查当前差异中的空白错误；提交前另查 `git diff --cached --check`，验收提交范围时传入基线 |

`script-check` 与 `check-strict` 共用 `_script-contracts`，执行脚本自测、原生清单、源码布局和依赖图、合同版本和差异空白检查。两者也通过 `_script-specialized` 执行维护与 live launcher 合同、隐私政策、文档断链、工具版本、产品版本和 Cargo 命令锁定检查。`script-check scoped` 由按改动检查分开选择专项。`check-strict` 还执行 Dart AST 与 Rust 结构检查、Cargo metadata、fmt、Clippy、Core 合同、其余 workspace 测试、构建和 Rustdoc。

结构 baseline 放在 `scripts/check/structure/baseline/`。实测值超过默认阈值且没有存量额度，或超过已登记额度时，检查失败。实测值降低后可收紧额度，额度清空后保留内容为 `{}` 的文件。按改动检查将显式基线用于比较额度，默认与本地 HEAD 比较。dev 推送检查使用推送前提交，PR 使用目标提交。各规则的执行入口和失败夹具见[结构与合同规则登记](guard-rules.md)。

Dart AST 检查复用 `just flutter-dependencies` 准备的根包配置，分别核对暂存区与工作区。A3 的函数行数上限是 100，B1 的普通形参上限是 7，B2 的构造形参上限是 15。B2 同时冻结 `UbaaMainShell`、`FeatureDetailView`、`FeatureDetailList`、`UbaaAppHost` 和 `AgendaView` 的构造形参名，可以删除既有名称。Dart C1 按声明、被分派表达式和显式分支比对 AST，阻断相对于比较提交新增的自有枚举或 sealed 类型无条件 `default:` 或 `_` 兜底。确需兜底时，在对应分支紧上一行写 `// structure: open-set <理由>`，该分支会从计数中排除。

Rust C1 读取当前平台上 Cargo 工作区各构建目标的 Clippy JSON 诊断，只计手写源码中直接报告的自有枚举通配。dev 推送及完整验收的 Rust C1 作业使用 Linux 编译目标，覆盖范围不含 Windows、Android 专属代码及宏展开。F1 在同一作业检查手写 Rust 中的 `allow` 和 `expect` 属性，包括 `cfg_attr` 里的条件属性。新增抑制在属性内写非空的 `reason`。

`just check-fast push` 用一次工作区 Clippy 的 JSON 诊断同时检查 `-D warnings` 和 C1-Rust 的两项 `--force-warn` 规则。暂存区或基准提交的 Rust 源码不同时，结构守卫按需单独测量。

P3 通过 `just script-check` 核对 CLI JSON Schema，通过 `just structure-dart-check` 核对已生成的 Bridge Dart 公开 DTO 与签名。检查脚本从 `UBAA_STRUCTURE_BASE` 指定的提交（默认 `HEAD`）提取合同形状和版本，分别与工作区、暂存区比较。合同形状变化时必须提升 `CLI_JSON_SCHEMA_VERSION` 或 `BRIDGE_CONTRACT_VERSION`，版本不得回退。Bridge 变更还需按 [Bridge 合同](../contracts/flutter-bridge.md)同步 Rust 与 Dart，用 `just flutter-codegen-check` 核对生成结果。

live launcher 合同使用假程序和虚构凭据，不请求学校。

`just dependency-audit`（由 `scripts/release/dependency-audit.sh` 实现）是独立的联网入口：

- `check`、`check-strict` 和其他纯校验命令不会隐式调用它。
- 它检查 `CARGO_DENY_VERSION` 锁定的 cargo-deny，并允许 cargo-deny 按配置从 RustSec advisory 数据库获取或更新安全公告。CI 安装同一版本后显式调用。
- 没有网络时如实记录未运行。离线 Cargo metadata 或 release-preflight 的许可证材料不等于 advisory 审计通过。

`check`、`check-risk` 和 `check-strict` 均无需完整 Flutter、FRB 生成、原生设备或学校实测。`fmt` recipe 也只执行格式检查，不写文件。

## 聚焦回归与原生验证

| 命令 | 用途 |
|---|---|
| `just source-files` | 列出 Git 跟踪和未被忽略的手写源码，包括 `tools/` 与 `.mjs`。排除 FRB 生成文件和 Cargokit |
| `just flutter-test ubaa_host test/features/grades` | 固定 SDK 的包内普通测试，不解析依赖或选择设备 |
| `cargo test --locked -p ubaa-command --all-targets` | 公共命令、输入、JSON/退出码与共享日程回归 |
| `cargo test --locked -p ubaa-core-live --all-targets` | Core-live 参数、真实子进程拒绝路径与 facade 分层 |
| `just command-build host debug` | 单独构建当前平台的 Rust 命令，不需要 Flutter、Dart 或 FRB。打包和输出位置见[桌面命令构建](#桌面命令构建) |
| `just core-test-contract` | 默认 Core 编译/Rustdoc、启用 test-contract 的全目标测试，以及注入关闭时的预期编译失败合同 |
| `just test` / `just fmt` | 前者执行 Core test-contract 合同及其余 workspace 测试；后者仅执行 Cargo 格式检查，不写文件 |
| `just module-check` | 全量自有 Dart library 聚合行数与 part 归属，生产包依赖方向，以及全部自有 Dart library 的依赖环。依赖环零容忍。使用锁定的 Python 质量工具 |
| `just integration-check` / `just integration-list` | 校验并查看保留的原生能力和宿主 smoke 入口 |
| `just integration-test` | 默认 macOS：宿主 smoke、网络恢复、插件、FFI 缓存、共享账号生命周期、命令输入边界。按清单生成一个临时聚合入口，一次构建、一次启动依次运行，`suite=ci-isolated` 改为逐文件运行以便定位 |
| `just integration-test suite=synthetic/cache/bridge_test.dart platform=macos` | 按精确路径与平台执行；device 未填时回退为平台 |
| `just script-test` | 运行 `scripts/tests/` 中以 `_test.py` 结尾的 Python 测试，以及离线启动分析测试 |
| `just cargokit-test` | 使用独立锁文件运行 Cargokit 构建工具测试 |

集成清单 `scripts/integration-tests.json` 的字段：

- `environment`：当前进程或工具链配置必须提供的非空环境变量，缺失时入口在启动 Flutter 前失败。
- `defines`：逐项转换为 `--dart-define=...` 传给 Flutter。
- `runner`：`test` 或 `run`，执行对应的 Flutter 子命令；`ci` 入口只能使用 `test`。

原生集成保留真实原生能力、FFI 和最小宿主 smoke。保留覆盖与自动化缺口见[测试策略](testing.md)。各平台构建、设备验收和发布证据分别记录。

OHOS 宿主与三个 `*_ohos` 插件不属于官方 Pub workspace 的八个成员：

- `ohos-check` 执行 OHOS 宿主 analyze/test、工具链预检、HUKS 与 connectivity 的合成合同及 HAP 构建。
- package_info_plus_ohos 只被间接编译，没有独立的自动合同。
- 普通 Flutter 检查通过不能代替 OHOS 结果。

## 当前 CI 的实际范围

CI 分为三层：

| 层级 | 工作流 | 当前作用 |
|---|---|---|
| dev 推送检查 | [dev.yml](../../.github/workflows/dev.yml) | 推送 dev、目标为 dev 的 PR 或手动运行；按改动检查脚本、Rust、受影响 Flutter 包、真实 FFI 用户体验测试（`ux-e2e`）和应用服务 |
| dev 夜间完整验收 | [dev-nightly.yml](../../.github/workflows/dev-nightly.yml) | 定时或手动固定 dev 候选；未通过时调用完整验收工作流 |
| main 完整验收 | [ci.yml](../../.github/workflows/ci.yml) | main PR、手动调用、发布和 dev 夜间复用；执行完整 Rust/Flutter、真实 FFI 用户体验测试（`ux-e2e`）、FRB、依赖、应用服务、文档和原生矩阵，并由 `main-required` 汇总 |

| 工作流 / 作业 | 当前触发与实际执行 |
|---|---|
| [dev.yml](../../.github/workflows/dev.yml) | 推送 dev、目标为 dev 的 PR 或手动运行。执行脚本和敏感材料检查，按改动选择 Rust 格式、Clippy 与测试，Dart 格式、分析与受影响包的非 golden 测试，真实 FFI 全栈用户体验与视觉不变量测试（`just ux-e2e`），以及应用服务内容与合同检查 |
| [ci.yml](../../.github/workflows/ci.yml) | 目标为 main 的所有 PR、手动调用、发布和 dev 夜间完整验收复用：完整 Rust/Flutter、真实 FFI 全栈用户体验与视觉不变量测试（`just ux-e2e`）、按生成输入选择 FRB、依赖审计、应用服务合同、文档构建和原生矩阵。main-required 要求全部必要作业成功，FRB 仅在计划明确不需要时允许跳过，不使用顶层路径过滤 |
| [flutter-platforms.yml](../../.github/workflows/flutter-platforms.yml) | 由完整验收调用或手动运行；构建 Linux/Windows/macOS/iOS simulator，Android 的三个 ABI 分别构建 APK。macOS 执行原生能力与 FFI 集成，Linux 执行隔离安全存储，HarmonyOS 使用托管 Linux runner 构建无签名 Debug HAP |
| [dev-nightly.yml](../../.github/workflows/dev-nightly.yml) | 定时或手动运行。固定 dev 候选，若该提交尚未通过完整验收，则调用 `ci.yml` 验收 |
| [worker.yml](../../.github/workflows/worker.yml) | 推送 main 的服务相关改动、目标为 main 的 PR 或手动运行。PR 只运行检查作业。main 的部署作业在 `app-service-production` 环境通过 SSH 通知服务器下载本次产物，更新 Node.js 应用与 PostgreSQL Schema |
| [app-content.yml](../../.github/workflows/app-content.yml) | dev 的渠道配置或公告改动，以及 dev 手动调用：校验内容后在 docs-production 环境通知服务器只替换渠道和公告；单独并发组，由服务器部署锁与应用部署串行 |
| [release.yml](../../.github/workflows/release.yml) | main 手动运行：固定主线候选，复用完整验收，构建分架构正式包，上传 GitHub Release 草稿与服务器、北航云盘，上传 Apple 与 AppGallery 并等待处理完成；维护者手动发布草稿 |
| [release-distribute.yml](../../.github/workflows/release-distribute.yml) | 在 main 手动指定已有构建运行，复用其产物，重跑 GitHub Release 草稿准备和服务器分发 |
| [release-published.yml](../../.github/workflows/release-published.yml) | Release 公开发布后自动运行，或在 main 手动指定已公开的标签，同步下载页与应用渠道 |
| [docs.yml](../../.github/workflows/docs.yml) | dev 文档站相关改动构建并部署至自有服务器，经 Cloudflare CDN 提供访问。PR 只构建，dev 也可手动触发部署 |

- 开发检查只在 PR 中取消同一 PR 的旧运行。文档站部署、应用服务部署、内容发布、dev 夜间验收和 Release 分发保留已开始的运行。
- main 的完整验收覆盖每个 PR，不使用路径过滤。
- 第三方 Action 使用完整 SHA，工具版本来自 `scripts/tools/versions.env`，Flutter 由同一脚本安装。
- 网站的本地检查是 `npm run docs:build`，它不检查站外的工程文档。

Rust 的静态检查、生产宿主编译和完整测试分别在 Linux、Windows 和 macOS 的独立运行器执行，通用格式与文档检查只执行一次。Flutter 统一格式与分析后按包分配独立运行器，UI 普通测试分为两组，visual/golden 组保持 macOS。分组脚本枚举所有测试文件，测试验证每个文件恰好进入一组。FRB 选择复用按改动检查的生成输入规则，工作流、工具版本或生成脚本变化同样触发生成检查，手动完整验收始终执行生成检查。

Rust 编译缓存按操作系统、架构、工具链、锁文件和检查用途隔离。固定版本 cargo-expand 与 cargo-deny 使用预编译工具，FRB 安装结果按工具版本缓存。Flutter SDK 按精确提交缓存，Pub 下载按锁文件缓存。缓存命中后仍核对锁定工具版本，所有正式编译与测试照常执行。

## 桌面命令构建

在目标系统运行 `just command-build host release`。构建脚本使用根 `Cargo.lock` 和 `version.toml`，将应用版本、构建号及已配置的公开应用服务地址和渠道传给 Rust。`just flutter-build` 构建桌面 App 时也调用同一脚本。

| 平台 | 独立构建输出 | App 内位置 |
|---|---|---|
| Linux | `dist/command/linux/ubaa-cli`，可用 `UBAA_COMMAND_BUILD_DIR` 指定 SSH 包目录 | `bundle/ubaa-cli` |
| macOS | `dist/command/macos/ubaa-cli` | `UBAA.app/Contents/MacOS/ubaa-cli` |
| Windows x64 | `apps/ubaa_flutter/build/windows/x64/runner/Release/ubaa-cli.exe`，调试模式为 `Debug` | 与 `UBAA.exe` 同目录 |

Linux 需要 `pkg-config`、`g++`、`libsecret-1-dev` 和 `libglib2.0-dev`。Windows 使用 Visual Studio C++ 桌面工具和 Windows SDK 的 `rc.exe`。macOS 单独构建使用本机 Rust 目标，App 内的命令按 Xcode 的架构列表构建。

## 构建与发布命令

| 命令 | 作用 |
|---|---|
| `just version` | 按根 `version.toml` 同步产品版本与构建号；只写入有变化的声明，按需调用包管理器刷新自有包锁定记录 |
| `just version 2.0.1 2004` | 保存新的版本与构建号并完成上述同步，也接受 `version=2.0.1 build=2004` |
| `just flutter-build platform=<平台> mode=debug` | 官方目标 host/macos/linux/windows/android-apk/ios-simulator 的原生构建，具体目标由脚本白名单限定 |
| `just cache`、`just cache-clean <范围…>` | 只读显示仓库内构建缓存占用；按范围删除可重建产物（如 `rust-incremental`、`flutter-macos`、`ohos`），任一目录受跟踪或未被忽略时整体拒绝；`.ubaa_local` 只显示不清理 |
| `UBAA_OHOS_NO_CODESIGN=1 just ohos-check mode=debug` | 固定 OHOS fork 与 DevEco/API26 的无签名 Debug HAP；无签名模式不能用于发布或实体设备验收 |
| `just flutter-artifact-check macos <私有绝对路径>/UBAA.app` | 只读检查产物；macOS 从真实签名读取并要求 `Sandbox=false` 与客户端联网权限，不修改或重签 |
| `just release-preflight [绝对报告路径]` | 默认 `mode=strict`，要求工作树干净、报告目录为空。省略路径时在 `dist/release/licenses.*/` 生成临时报告，材料缺口保留报告并以状态 3 阻止发布 |
| `just release-preflight mode=report` | 收集 Dart/OHOS 许可证材料并保留报告，列明材料缺口与发布阻塞项。材料缺口不改变退出码，生成错误仍会失败 |
| `bash scripts/release/store-screenshots.sh` | 无头绘制手机、平板和桌面三组宣传图，在 `dist/store_screenshots/` 输出原图和 RGB PNG；`--appgallery` 和 `--appgallery-tablet` 分别生成 AppGallery 手机图和平板图，`--all-sizes` 生成全部规格。见[生成商店宣传图](../runbooks/flutter-release.md#生成商店宣传图) |
| `just app-service-publish` | 校验渠道和公告，触发 dev 的内容发布工作流 |
| `just app-service-deploy` | 校验公告与渠道配置后，触发 main 的服务器部署工作流；配置见[应用服务部署手册](../runbooks/app-service.md) |
| `just app-service-dashboard` | 生成 PostgreSQL 数据源的 Grafana 使用情况看板 JSON，默认写入 `dist/app_service_dashboard/`；不联网，部署见[应用服务部署手册](../runbooks/app-service.md#使用情况看板) |
| `just app-service-diagnostics-dashboard` | 生成维护者专用的错误诊断看板 JSON，默认写入同一目录；不联网 |

两种报告模式均不签名、不上传、不使用真实账号。OHOS embedding HAR 的许可证从锁定的 OHOS Flutter SDK 推导，规则见[OHOS 原生依赖材料](../runbooks/flutter-release.md#ohos-原生依赖材料)，仓库内类型声明单独记录；实际 HAP、动态库与签名仍需产物验收。

Release 作业在收集许可证前分别准备根 Pub workspace、OHOS 宿主和 Cargokit 构建工具的锁定依赖。Cargokit 的独立锁文件包含构建工具开发依赖，普通应用依赖准备不会下载这些源码。许可材料报告在预检失败时也保留为 Actions artifact，便于定位缺失来源。

Android/OHOS 构建的签名参数统一从根 `.env` 或同名进程变量读取，按平台和模式选择，规则见[构建签名参数](setup.md#构建签名参数)。构建脚本中的依赖准备、分析和测试不取得这些环境变量。iOS/macOS 的原生签名及商店上传仍按[签名手册](../runbooks/app-signing.md)执行。

`ios-simulator` 的架构回退：发现 `lipo` 报出 `-verify_arch requires exactly one input file` 参数解析错误时，默认通过 `FLUTTER_XCODE_ARCHS` 只构建本机架构，避免 Xcode 27.2 的 `lipo` 导致 Flutter 的 `debug_unpack_ios` 误报缺少架构。

- 正常工具链保留默认架构，其他探测错误不触发回退。
- 调用者显式设置的 `FLUTTER_XCODE_ARCHS` 优先。
- 回退只作用于该构建入口，不修改 SDK；本机单架构产物不用于另一种架构的模拟器。

构建、签名、安装、实体设备和发布准入详见[发布流程](../runbooks/flutter-release.md)。无签名构建、模拟器、Mock 和 CI artifact 均不能代替实体设备、安全存储、签名或发布证据。

## 来源对照与真实验证

认证、读取或写入功能变更先按[协议依据目录](../protocol/README.md)完成对照，补齐来源差异并通过失败反例和聚焦回归。之后：

1. 本地提交与推送按 [AGENTS.md](../../AGENTS.md#验收)执行 `just check-fast` / `just check-fast push`（含敏感扫描、`flutter analyze`、`cargo clippy --locked` 与结构守卫）；完整确定性验收交给远端 CI，或仅在维护者明确要求时于本地运行 `just check-changed mode=full`。
2. 桌面产品 CLI 二进制端到端证据由平台构建流程与桌面命令验收测试（`.github/workflows/flutter-platforms.yml`、`scripts/tests/platform/desktop_command.py`）覆盖，不包含在 `just check-strict` 内。
3. 取得 Direct/WebVPN 两条路线的真实只读证据，按 [来源对照与真实验证](commands.md#来源对照与真实验证)执行：

```bash
just verify-live mode=direct
just verify-live mode=webvpn
```

纯展示、文档或测试整理没有协议变更时，不执行学校请求。常规发布也不以学校真实账号验证为前置条件。

运行规则：

- 两条路线逐条串行执行，只接受 direct/webvpn，不能用 auto 代替。
- 可用 `feature=auth route=direct` 等参数缩小到已获授权的范围；缩小运行不等于完整验收。
- 授权或网络条件不足时，如实登记未运行或失败以及重跑条件。双路线要求保持，不静默豁免。
- 以上入口只读，不能验证写入成功；真实写入须逐次具体授权。

`verify-live` 按真实验证白名单取得非空学校凭据，经 stdin 交给 [Core-live](glossary.md#core-live)；Cloudflare API Token 不进入真实验证进程。每条路线使用一个固定策略的 `UbaaClient`，复用客户端的静默认证后串行执行只读操作，只输出安全摘要。图片验证码由 Core 自动识别，耗尽后以 `captcha_required` 失败退出，不等待人工输入。Core-live 只是脚本化只读验证的联网程序，真实 App 另行按授权验收。具体操作和失败记录见[只读手册](../runbooks/live-readonly-verification.md)。

## 网络与写入边界

- `just version` 更新根产品配置和自有版本声明。只改构建号时不调用包管理器；产品版本变化时，Cargo/pub 使用本机缓存，CocoaPods 只更新本地绑定包且不刷新仓库索引。缺少工具或缓存时按错误提示准备后重跑，不运行测试或构建。`just version-check` 始终只读。
- 普通检查不访问学校服务。Cargo/Rustup/Flutter 可能补齐工具或依赖缓存，flutter-check 会执行锁定 pub get；依赖源访问与学校请求分别管理。质量 Python 工具缺失时明确失败，安装只经显式 bootstrap。
- `just app-service-check` 的 `npm ci` 可以访问 npm registry，重建 `services/app_service/node_modules/`。构建生成校验器，测试只运行本地 Node.js、PostgreSQL 与 JSON 配置，不访问生产服务器。
- `just app-service-content-check` 的 `npm ci` 可以访问 npm registry，重建根目录 `node_modules/`。公告校验读取版本库内容，站点测试使用隔离夹具和构建目录，发布测试只调用假 CLI。
- `just docs-download-sync <tag> <构建号>` 只读访问 `https://download.ubaa.top:10443` 上该构建的公开 `release.json`，校验通过后改写 `docs/site/download.json`；校验失败时不写入。普通检查和 CI 不调用。
- `just app-service-publish` 和 `just app-service-deploy` 校验内容并通过 GitHub CLI 分别触发 dev 内容发布和 main 应用部署。应用部署作业使用受保护环境中的 SSH 密钥发送短期产物 URL，服务器直连下载；内容发布直接随运行描述发送渠道和公告。普通检查不调用部署入口。
- `just app-service-e2e` 在 `target/test_tmp/` 创建私有隔离配置、本地 PostgreSQL 和 JSON 配置，临时监听回环地址。脚本只用合成数据，不访问学校或生产服务器；`CI` 非空或遥测硬关闭时直接失败。
- 按改动检查本身只读 Git/pubspec，所选子命令仍可能写缓存；FRB 生成检查的写入副作用见上表，并非所有 check 都只读。
- 门禁 recipe 统一设置 `CARGO_INCREMENTAL=0`，不积累只用一次的增量缓存；日常 Rust 与 Flutter 运行保留增量。开发构建只带行号调试信息，需要查看变量时临时设 `CARGO_PROFILE_DEV_DEBUG=true`。
- 日志、stdout/stderr 和报告遵守[统一日志脱敏规则](conventions.md#日志与诊断脱敏)，禁止全局 trace。仅在已获授权的窄范围诊断使用 RUST_LOG，原始 stderr 不进入共享文档。
- 锁文件、parser、lint 或生成检查失败时定位原因，不通过放宽规则、删除测试或手改生成物获得通过。upstream_changed 只表示响应不满足已证明合同，不能据此猜字段或绕过挑战。

## 文档链接范围

`docs-link-check` 检查当前 Markdown 的本地文件、站内路由和标题锚点，不请求外站。

- 锁定的 Cargokit 上游文档不纳入检查。
- 协议对照中的旧来源路径保留原文，检查器跳过这些已删除的历史目标。

仅经 `scripts/lib/recipe.py` 规范化的带参数 recipe（如 `flutter-build`、`flutter-test`、`check-plan`、`check-changed`、`ohos-check`、`integration-test`、`release-preflight`、`version`、`docs-download-sync`）同时接受位置参数和 `key=value`（关键字可换序，重复或未知参数失败，例如 `just flutter-build mode=debug platform=linux`）。`check-fast`、`script-check` 等直接位置参数入口只接受位置参数（例如 `just check-fast push`、`just script-check scoped`）。Dart/Flutter 的自由参数仍原样透传。
