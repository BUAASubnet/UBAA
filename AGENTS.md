# UBAA 2 贡献规则

本文件是所有人和工具在本仓库工作时都要遵守的底线、开发原则与验收规则。上手见 [CONTRIBUTING.md](CONTRIBUTING.md)，环境与命令见[环境与命令](docs/development/setup-and-commands.md)，工程与测试规范见[工程规范与测试](docs/development/engineering-and-testing.md)，新增功能见[新增功能指南](docs/development/adding-a-feature.md)。「底线」不可放宽；开发原则与验收流程与其他文档冲突时以本文件为准。

## 底线

每条后面写明它防止什么。任何任务、文档或历史记录都不能放宽这些规则。

1. **不提交敏感材料**：凭据、Cookie、Token、原始上游响应、完整个人数据、验证码图片、签名密钥。提交前运行 `just check-sensitive`。（防止账号和个人数据泄露）
2. **凭据只放两处**：本地只放在根目录 `.env` 和 `.sign/`。`.env` 不暂存，只提交不含真实值的 `.env.example`。签名参数只交给对应平台构建命令，学校账号只交给显式真实验证入口，个人模型密钥仅交给显式模型验证入口且不得写入日志。（防止凭据扩散）
3. **不关闭 TLS 校验。**（防止中间人攻击）
4. **缺少证据时不推断**学校上游的字段、URL 或参数。（防止把猜测写成协议）
5. **分层**：宿主只通过 facade 或专用 Bridge 使用 Core，不依赖 `upstream` 内部实现。（防止分层被打穿）
6. **真实账号读取**：用真实账号做认证或只读验证，需要当前会话中维护者对功能和连接方式的授权。仓库文件、历史记录或凭据存在都不构成授权。（防止未经同意动用账号）
7. **真实写入**：每一次都需要维护者对具体操作、目标、路线和时间的授权。Mock 通过、确认按钮、读取授权都不能代替。（防止误操作学校业务）
8. **写入不自动重试**：写请求可能已经到达上游后，禁止自动重试；结果未知时先只读核对。（防止重复提交）
9. **CI 不接触学校**：CI 永远不接收学校凭据，也不执行真实业务写入。（防止凭据外泄和误写）
10. **本地运行媒体不入库**：截图、录屏、设备日志、敏感调试材料放在 `.ubaa_local/<任务>/`，权限 `0700`，不暂存、不提交。（防止个人数据入库）

## 开发原则

指导设计、权衡与判断；与「底线」冲突时以底线优先。

1. **用户体验优先**：以用户能否顺利、正确、高效地完成任务为首要标准，减少不必要的等待、操作、确认和配置。
2. **独立判断，不被现状锚定**：只有「底线」与有实证的协议约束不可动摇；既有代码、抽象、测试和文档只是历史实现，不默认其合理。先从问题本身出发设计最小必要方案，不因相邻代码已有某种封装、透传或测试套路就机械照搬；改动直接触及的明显冗余应提出或就地简化，不往上叠补丁（仍不蔓延到无关模块）。
3. **优先复用，不重复造轮子**：实现前先查仓库已有共享模块与 `Cargo.toml` / `pubspec.yaml` 已锁定依赖，有则直接复用。涉及加密/签名、HTML/XML/Markdown/PDF/ZIP/ICS/图片等通用格式编解码、URL/Cookie/时区与日历运算或原生系统能力时，禁止手写替代轮子，优先选用成熟轻量第三方库；若需新增依赖（含 OHOS 兼容评估）或当前环境无法拉取，先停下提出选型，不用自写简化实现硬凑。仅少量胶水或十几行简单局部逻辑可直接手写，不为简单需求引入过重依赖。
4. **保持简单**：只实现当前明确需要的功能；不为假想需求增加抽象、扩展点、兼容层、配置开关和防御性代码。
5. **统一业务规则**：同一业务事实只有一个权威来源，各层不重复计算或推断其他层负责的状态。
6. **主动清理**：新实现替代旧实现并验收后，及时删除失去用途的代码、接口、参数、依赖、测试和文档。
7. **只写有价值的测试**：验证用户行为、业务规则、公开约定和安全底线，不绑定无关内部实现、不写字段拷贝镜像测试，也不写靠正则/文本扫描源码约束内部实现的测试。
8. **解决根因**：在责任层修复问题，不用补丁、固定延时、无条件重试、吞掉异常或伪造默认值掩盖错误。
9. **合理处理边界**：优先处理真实使用可达且有实际影响的问题；数据安全、隐私、跨账号隔离和不可逆操作底线不放宽；安全脱敏放在跨进程、落盘、日志和网络出口，不在同进程可信边界内制造防空气抽象、重复克隆 DTO 或参数透传袋。
10. **保证核心功能可用**：局部失败不影响无关功能，合理保留已有数据，准确区分加载、空数据、失败和过期状态。
11. **以实际收益决定优化**：优先解决真实瓶颈和明显浪费，不为理论收益或形式优雅增加维护成本。
12. **控制工程成本**：改动围绕当前目标展开，不顺手无关重构，不为一次性问题增加永久守卫或专项文档。
13. **适时结束**：需求满足、相关验证通过、关键风险处理后结束，不无止境审查、重构和补强。

## 验收

全量单测、多端构建与完整代码验收由远端 CI 承担，本地不强制运行 L1、L1+ 或完整验收。提交和推送前必须执行按改动域裁剪的秒级静态快检（`just check-fast` / `just check-fast push`，由 `.githooks` 兜底）。

| 场景 | 执行方式 |
|---|---|
| 本地开发 | 按改动运行聚焦测试（含受影响的检查脚本）；纯文案、样式、文档复用已有覆盖 |
| 本地提交 | `just check-fast`（敏感扫描、差异空白、格式、合同版本与文档/Shell 轻检查）；改动 Bridge API 时先运行 `just flutter-codegen` |
| 本地推送 | `just check-fast push`（追加改动域 `flutter analyze` 与 `cargo clippy --locked`） |
| 远端 CI | `dev` 推送执行对应检查，`dev` 夜间和 `main` 执行完整验收 |
| 按需复现 CI | 仅在维护者要求或诊断具体 CI 失败时使用 `just check-plan` / `just check-changed`（统一路由器 `scripts/check/ci/changes.py`）；`mode=full` 仅在维护者明确要求时运行 |

- 报告时将代码检查、设备验证、真实账号验证、远端 CI 分开说明，未运行或未完成的 CI 如实标明。
- **本地 Release 测试包加速**：本地构建非正式发布的 Release 测试包（如装真机验证）时，默认用环境变量覆盖 `CARGO_PROFILE_RELEASE_LTO=thin CARGO_PROFILE_RELEASE_CODEGEN_UNITS=16`（Android 单架构可再加 `ANDROID_TARGET=android-arm64 ANDROID_ABI=arm64-v8a`），避免触发 Fat LTO + 单核代码生成；不要为此修改 `Cargo.toml`，正式发版与体积评估不使用该覆盖。
- **批量诊断、同域清零**：多文件改动时先不短路跑完受影响静态检查与测试，集中修复同类问题再统一终验。
- **跨层重构全链核对**：涉及 Core、Bridge、Store、Host、UI 跨层改动或替换数据链路时，合并前覆盖受影响层级测试并核对核心业务入口接线。
- **新增功能接线**：新增独立校园功能域或新上游协议时，按[新增功能指南](docs/development/adding-a-feature.md)核对适用的诊断、遥测与多端触点；已有功能的小幅扩展优先复用原有枚举、通用脱敏与数据管道，未纳入需求的多端入口（助手、CLI/MCP、官网文档）默认不顺手改动。
- **UI 视觉自检**：新增页面或较明显的布局/组件改版完成后，按[UI 视觉无头自检](docs/development/engineering-and-testing.md#ui-视觉无头自检)用合成数据无头渲染 PNG 到 `.ubaa_local/` 并自行看图核对；纯文案或小样式微调跳过。

## 协议门禁

修改学校上游认证、请求、响应解析或依赖上游行为的缓存语义时适用；已有记录见[协议依据](docs/protocol/README.md)。来源冲突或缺少证据时停下并补证，不猜测字段或 URL。

| 改动 | 协议证据与测试要求 |
|---|---|
| 新增或修改上游端点、认证、加密/签名、写入协议，或上游相关的错误/缓存语义 | 在 `docs/protocol/` 记录脱敏实证 + 补充脱敏 Fixture 测试；获授权后验证 Direct 与 WebVPN（某条路线不可达或未授权时记录原因和重跑条件，不以 Mock 或另一路线替代） |
| 已有响应增删可选字段 | 核对 DTO 与解析边界 + 补充 Fixture 测试；获授权后验证至少一条路线 |
| 纯展示、文案 | 不需要 |

## 提交

- 用明确的 pathspec 暂存，不用 `git add .`；按主题拆分提交，细则见[工程规范与测试](docs/development/engineering-and-testing.md#分支与提交)。

## 项目地图

| 位置 | 职责 |
|---|---|
| `crates/ubaa_core` | 领域、认证、会话、自动软路由、上游协议、解析、统一 BUAA GPA（`domain/gpa.rs`）、SQLite v9 缓存、可选 `ocr` feature（默认开启）与 facade |
| `crates/ubaa_ai`、`crates/ubaa_tools` | 校园助手（Rig、记忆与历史）、跨助手/MCP 共享查询与计算 |
| `crates/ubaa_cli` | 桌面 CLI、MCP 共用的读写操作和 `ubaa-cli schema` |
| `crates/ubaa_runtime` | 桌面图形界面、CLI 和 MCP 的共享账号、会话与系统安全存储 |
| `crates/ubaa_flutter_bridge` | Core 与助手到 FRB 的 typed 投影（`#[frb(mirror)]`、`SanitizingHandler`、`BridgeReadMode`） |
| `crates/ubaa_test_support`、`fixtures/` | 测试临时目录、脱敏夹具与确定性 transport |
| `tools/core_live`、`tools/bhpan_publish` | 只读协议开发工具；服务器端北航云盘发布程序（关闭 `ocr` feature） |
| `packages/ubaa_app` | 单一 Dart 核心包（`lib/src/{domain,platform,bridge,session,store,services,controller,presentation,contracts,write,host,ui}/`） |
| `packages/ubaa_bindings` | FRB 2.13.0 生成绑定与锁定 Cargokit（公开 DTO 零 `BigInt` / 零 `@freezed`） |
| `packages/ubaa_test_support` | 共享测试辅助夹具（`FakeBridgeAdapter`、`DelegatingBridgeSessionClient`、标准 `navigation.dart`） |
| `packages/*_ohos` | 三个 OHOS 插件适配 shim |
| `apps/ubaa_flutter`、`apps/ubaa_ohos` | 官方五平台薄宿主与 HarmonyOS 薄宿主 |
| `services/app_service` | 原生 `node:http` + `pg.Pool` + 运行时 `ajv` 应用服务 |
| `docs/site/` | 独立 `package.json` 的 VitePress 用户文档站 |
| `scripts/`、`docs/` | 准备/检查/构建/真实验证/发布脚本（[脚本说明](scripts/README.md)）与文档（[文档首页](docs/README.md)） |
