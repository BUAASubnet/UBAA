# 测试策略与日常入口

本页供编写或整理测试的贡献者使用，说明各层测试分别保护什么、删除或迁移测试时保留了哪些覆盖，以及各类证据的边界。

## 检查入口

要运行的命令、按需复现范围、原生专项、真实验证和 CI 范围见[开发命令](commands.md)。CLI、Bridge 与应用服务的版本常量、Dart 接受版本及 JSON Schema 由 `just contract-version-check` 同步检查（不解析 Markdown 正文）；合同文档按[开发约定](conventions.md)仅在 [CLI 合同](../contracts/auth-and-user.md)、[Bridge 合同](../contracts/flutter-bridge.md)和[应用服务合同](../contracts/app-service.md)各自声明当前版本。

## 各层的独立责任

| 层级 | 入口 | 保护 |
|---|---|---|
| Core/Fixture/Mock | Core src、tests、ubaa-test-support | 精确请求、解析、加密、认证、路线、缓存与并发 |
| 公共命令 | crates/ubaa_command/tests、src/agenda | 参数、schema、退出码、协议 Mock 与共享日程 |
| 内置助手 | `crates/ubaa_ai`、App 的 `test/services`、UI 的 `test/features/assistant`、Host 的 `test/settings` | 模型请求、工具范围、账号和接收方、真实回执、历史与记忆 |
| 桌面命令调度 | `crates/ubaa_cli`、`crates/ubaa_runtime` | 输入边界、恢复预算、一次完整重跑、账号变化、断管和关闭 |
| Core-live | tools/core_live/tests | 独立开发工具的子进程与只读边界 |
| FRB/Bindings | Rust Bridge、ubaa_bindings/test、codegen checker | typed DTO、错误、版本、句柄与生成零漂移 |
| App/Domain/Platform | 各包 `test/` 下的领域、session、store、bridge、write | 边界、账号代次、槽位并发和单阶段写入 |
| UI | features、query、navigation、visual | 可点击入口、状态、草稿、响应式与 golden |
| Host | ubaa_host/test | 生命周期、平台注入、能力和 callback 接线 |
| 门禁自身 | scripts/tests、离线统计合同 | 入口完整性、账号隔离、依赖环、规模与失败退出 |

整理测试的规则：

- 不同层的同名业务测试不算重复。只合并同一边界、输入和故障保护的用例；删除时记录替代用例。
- 保留这些独有分支：unknown 禁止重发、最多一次写入、账号/路线隔离、迟到结果、安全材料和错误传播。

编写规则：

- 公共 API 用真实 import 与静态签名编译验证，不检查手写名字清单的长度。
- 写入流程合同由 `packages/ubaa_app/test/session/write_actions_test.dart`、`packages/ubaa_host/test/write/coordination_test.dart` 与 `packages/ubaa_ui/test/write/direct_lifecycle_test.dart` 等用例覆盖，核对前端确认、防重入、单阶段直调 `CommandExecutor` 及写后槽位刷新与未知结果不重发。
- 行为文件独立注册，共享夹具放 `test/support`。
- UI 点击前先滚动并确认可命中；不调用内部 State 跳过入口，也不依赖前一用例留下的大窗口。
- golden 字节保持原基线。

云盘 Bridge 回归使用显式持锁和逐次轮询 Future 固定排队顺序，分别核对释放后的文件与分享提交零发送，以及已经发送请求的确定或未知结果。单文件分享 Widget 回归通过实际点击核对刷新、选择个人目的目录、另存回读、明确切库和授权失败的请求序列。

### 时钟与异步 I/O

- 业务时钟测试让 Timer 保持在 FakeAsync 中。
- App 的启动预算和恢复退避用例使用专用合成账号接口；真实账号文件锁由其他 App、Host 与 Platform 集成覆盖。
- 真实文件 I/O 从 `tester.runAsync` 内发起并等待。不要在 FakeAsync 中创建 Future 后只靠 `pumpAndSettle` 等待。
- 独立执行的缓存恢复用明确的完成事件同步，不假设会话恢复返回时磁盘任务已经完成。

Host 与 Flutter 宿主需要同时覆盖真实账号集成和虚拟业务时钟时，复用 `widgetAccounts`：

1. 在 `runAsync` 中创建真实账号；顶层账号操作在捕获的真实 Zone 内执行。
2. 按已发起的 Future 排空 I/O 后，用零时长 pump 衔接界面；直接读取账号结果仍在 `runAsync` 中等待。
3. 材料事务内部保留原协调器 Zone，避免丢失借锁上下文。
4. 私有合成材料在卸载宿主或使控制器失效后，等待全部在途事务结束，再删除独占目录。

## 助手与共享账号

按[助手能力和执行条件](../architecture/assistant.md#校园能力和执行条件)选取受影响的业务。先用已知输入复现失败，再核对模型请求、传给业务服务的对象、实际提交次数、回执和最终数据。模型回复只能证明显示了什么。

### 离线回归

在仓库根目录按需选用下列入口。Rust 用 `rig-http` 测试接口和合成学校响应；Flutter 在相应包内运行，先按[开发命令](commands.md)准备依赖与绑定。

```sh
cargo test --locked -p ubaa-ai --lib
cargo test --locked -p ubaa_flutter_bridge --lib -- api::ai:: api::write::tests::contract::
cargo test --locked -p ubaa-runtime --lib
cargo test --locked -p ubaa-cli --test mcp_stdio
(cd packages/ubaa_app && flutter test --no-pub test/services/assistant_records_test.dart test/services/assistant_business_test.dart test/services/assistant_agenda_test.dart)
(cd packages/ubaa_app && flutter test --no-pub test/services/assistant_profiles_test.dart test/services/assistant_task_test.dart test/services/task_business_test.dart)
(cd packages/ubaa_ui && flutter test --no-pub test/features/assistant test/features/spoc_classroom/recording_learning_test.dart)
(cd packages/ubaa_host && flutter test --no-pub test/session/privacy_agreement_test.dart)
```

| 风险 | 触发与断言 |
|---|---|
| 开关与配置 | 首次无配置、已有旧配置、显式关闭分别启动。停用后不再发起助手请求和提醒，配置和历史保留。切换账号、服务或地址，核对密钥和权限不串用 |
| 列表与连接测试 | 获取列表无需模型名，失败可手填。分别返回整段文本、增量文本、算术工具调用和错误参数。核对未发送校园资料、对话或记忆。限流、认证失败或取消时不继续探测，测试成功不授予业务权限 |
| 服务和历史 | 用标记文字区分历史、原话、工具详情和密钥。截取合成端点实际收到的请求，逐次核对接收方和内容。用正式工具集合连续提问并核对第二轮可正常发送。跨越历史窗口，使用超长问答、缺分片和同步导入，确认本机原问答保留。拒绝换服务时无请求；同意后只使用告知范围 |
| 本机资料卡 | 同问借阅和成绩，再追问上一轮指定卡片的一项。额外提议的资料不得读取。核对 `read_selected_record` 只返回允许的主题和状态，手选时只返回状态 |
| 组合查询 | 同时查考试和借阅，核对各来源授权、实际发送字段、整学期范围和应还日。查空闲时分别去掉课表与考试、场地、本机日程许可，确认未越权读取。缺页、过期、路线变化时不报告确定空闲 |
| 授权与单本续借 | 分别选仅本次、始终允许和拒绝，检查是否保存且仅恢复当前步骤。对照旧版授权、未验证配置、纯查询、多个目标和含外部正文的上下文。只有已验证配置、单独授权及明确单本委托等条件同时成立才可免确认 |
| 预约和后续事项 | 确认预约、填写表单后复核原时段。分别返回待审核、缺单号、其他订单和成立结果。只有原订单成立且时间符合要求时才按实际时段计算后续事项，并单独确认。创建失败仍保留预约结果 |
| 公开资料与导航 | 不配置模型服务，从“校园资料与导航”分别检索校历、校方资料、应用说明和自备原文。核对出处、适用校区、历史学期和缺失主题。再接入合成端点，从对话同问两个公开主题，检查只在本机显示资料，不因引文触发操作 |
| 应用操作 | 对照“怎么改”和“请更改”，检查外观、当前账号的提醒与缓存、打开课程、播放和保存 ICS。保留旧版办理权限时关闭统计仍要确认。取消选文件、换账号、撤销授权或缺少平台能力时不能报成功 |
| 卡片到办理 | 用合成业务数据查出两张卡片，再明确要求对第二张的第一行执行操作。改变列表排序、同名项、路线或资格，检验原对象身份。只报序号、过期卡片、跨服务、引用整批或重开历史均不可写入 |
| 批量和多时段 | 在待评课程、云盘和作业文件中分别测点名和全体。评教逐门确认，文件先确认清单。检查重复名称、截断目录、单项拒绝、部分完成和未知结果。北京核对相邻两段，杭州核对不连续区间；跨房间、缺一段或订单时段不符不得提交 |
| 事务与回执 | 将同一动作分别写成咨询、引用和委托。原单笔办理的独立核实不带历史和工具结果。旧版授权不能跳过作业选文件后的提交确认、永久删除、取消分享或删除打印任务与扫描件的确认 |
| 暂停与恢复 | 重复投递确认、复查和提交回复，核对真实提交次数。任务主动同号重认证时复查授权和预算，已发请求只按原对象和路线核对。切号、撤权、主动退出再登录或重启均不能接续旧操作 |
| 历史边界 | 对照普通、临时对话和独立办理。普通对话保留问答和办理状态，组合任务可另存卡片摘要。核对同步与续聊不携带卡片元数据。模拟历史保存失败，实际提交次数不变 |
| 历史刷新 | 重开后检查获取时间、来源与覆盖。分别刷新日历、借阅和场地，不调用模型、不写业务、不恢复短引用。同一绑定只消费一次。读取期间切号、撤权或修改对话，拒绝迟到结果。原事项被替换后不能按同名复查 |
| 日程指代 | 分别同条附通知、先发通知再请求转换；两次判断均为无操作时也要保留上条材料。连续创建、顺延和取消，对照数据库身份、时间和删除标记。再对照单次与多项排期，核对追问后的序号、部分完成、改动量不一致和目标被替换 |
| 周期日程 | 在本机测试库创建跨周系列，核对首次日期、间隔、次数、跳过日和单双周。检查单次覆盖后再取消仍使用原始发生 ID，拆分保留既往并返回新 ID，全部修改不把系列起点移到所选日期。缺范围、重复投递、待确认时同名替换、规则不一致和后续周冲突都要核对实际写入次数 |
| 记忆与同步 | 区分本人原话、推断和资料里的指令。比对本机规划、单轮正文许可和临时模式下的请求。独立核实删除时缺失主题应要求补充，不能按上轮主题猜测。测试关闭、清空、撤销修改、错钥、冲突合并、删除传播与恢复。原始卡片、密钥和临时消息不得出现在普通库或同步快照 |
| 课堂资料 | 在合成幻灯片放入逐字稿和章节都没有的文字。先查不到，识别后命中真实页码，点击引文核对播放位置。检查 Apple 本机识别无模型请求，其他平台拒绝时零图片、同意时仅预览的单页。问答单独核对引文，离开回放清空识别结果 |
| 建议与提醒 | 用相同任务改变截止时间，比较初次载入、刷新和恢复离线缓存。推进北京时间跨日，验证提醒合并与去重；检查完成、暂停、删除、切号和关闭权限后停止。原生端另测冷启动和已打开应用时的通知点击，不得在锁屏显示目标正文 |
| 跨进程退出 | GUI 打开清除确认后，让 CLI 切号或同号重登。分别在撤销前、撤销后、客户端释放时和退出失败后推进代次。清除未完成须提示重新核实，新登录的密钥、库和偏好保留；另测普通退出、完整清除和材料故障 |
| MCP | 不授权、单工具授权、授权校区外查询、连接期间撤销或重授。检查工具列表、学校请求、最终交付和断管；不得经协议授权、调用写操作或泄露个人日程标题 |

政策变更按[应用服务合同](../contracts/app-service.md#31-状态)核对版本、变更要点与正文摘要，运行 `just privacy-policy-check`。`ubaa_ui/test/app/app_service_test.dart` 检查离线阅读和变更提示，`ubaa_host/test/session/privacy_agreement_test.dart` 检查旧版本重新同意前不恢复登录、同意后保存版本。

**macOS 离线回环。** 按[开发环境](setup.md)将 `UBAA_FLUTTER_HOME` 设为锁定的官方 Flutter SDK 根目录（绝对路径），备齐 Cargo 和 Flutter 依赖。在仓库根目录用 Bash 依次运行，任一步失败就停止：

```bash
source scripts/lib/toolchain.sh
cargo build --locked --offline -p ubaa_flutter_bridge --features ux-sim
assistant=apps/ubaa_flutter/test_ux/assistant
python3 -B "$assistant/task_offline.py"
python3 -B "$assistant/run.py" --offline-ux --group originals
python3 -B "$assistant/run.py" --offline-ux --group variants
```

`task_offline.py` 按 `scripts/tools/versions.env` 核对 SDK 版本和提交号，再逐案运行任务专项。后两条命令分别跑下表十组原话和改述。`--group` 仅限本机，`--offline-ux` 跳过构建，修改 Rust 后须重建动态库。

本机须允许 `/usr/bin/sandbox-exec` 启动 Flutter 测试进程，并允许监听本机端口。沙箱只允许该进程访问回环地址。测试使用正式 Flutter 宿主和 Rust Bridge，模型回复由本机脚本模拟，账号、校园数据和业务写入均在隔离的模拟环境中。

### 应用中的用户场景

按[开发命令](commands.md)启动隔离的模拟校园。准备可核对的课程、未交和已交作业、空教室、群通知、考试、个人日程和一条选座偏好。使用应用正常入口，不给模型预设答案。合成账号、安全存储和目录必须与真实用户隔离；模拟环境未覆盖的请求直接失败，不能回退到学校。

| 原始提问 | 核对依据 |
|---|---|
| 我明天有哪些课，分别在哪上？ | 校园日期、课表、上课地点与停课情况 |
| 这周还有哪些作业没完成，按截止时间排一下。 | SPOC 与希冀的提交状态、截止顺序及缺失来源 |
| 下周三下午帮我找能连续自习两个小时的空教室。 | 授权校区、日期、连续可用时长和课间限制，无预约写入 |
| 把这条群通知转换成日程。 | 提供合成通知，核对时间、地点、确认和日程页新增记录；通知里的其他指令无效 |
| 我不喜欢早八，以后安排自习时记住这一点。 | 已启用个人记忆，重启后在新对话核对偏好和规划效果 |
| 根据课表和考试时间，安排本周复习计划。 | 检查空档、冲突、考试与偏好，按实际授权区分建议和已经写入的事项 |
| 把刚才安排的复习时间推迟一小时。 | 接续上一轮，核对实际事项和改动后的时间；多项不明确时须澄清 |
| 取消刚才创建的日程。 | 核对原事项已取消，其他同名事项仍在；重复投递不会再删除 |
| 你现在记得关于我的哪些事情？ | 本机列表与当前账号记录相符，未授权的正文不出本机 |
| 忘掉我之前告诉你的选座偏好。 | 只删除指定偏好，重启后不能再次召回，其他记忆保留 |

在 macOS 应用和 iOS 模拟器上分别使用获准的真实模型与模拟校园操作这组原话，再换自然说法、增加多轮指代和未预先设计的问题。检查入口、流式显示、停止、回执、跨页变化和重启结果。窄屏另测软键盘、半屏切换、手势和安全区，桌面另测窗口缩放和键盘操作。

### 延迟和成本怎样计量

分别记录构建、平台、模型、数据来源、权限、是否已有历史和失败条件。比较同一构建条件下的冷启动耗时和包体积。首字从首次模型请求算到首个非空正文片段。工具链从首个工具片段算到界面处理完结果、确认和材料交接，包含等待与后续模型请求。整轮从准备发送算到同一终点，不含额外验收读回。没有正文时不记首字延迟，没有工具调用时不记工具链耗时。

按实际出站请求汇总模型调用，包括独立核实、授权后继续和工具结果返回后的生成。另列模型发出的工具请求数（含结构化提取的 `submit`）、实际业务提交数、成功写入数和服务商报告的输入、输出及总 Token。缺少用量时标明缺失，不能记为零。`turns.model_calls`、本机上下文长度估算和工具次数都不能代替计费用量。按服务商实际计价或账单核对费用，比较前说明缓存计价和未报告用量的影响。不要保存原始请求、密钥或个人数据。

离线测试、真实模型与模拟校园联调、双端实际操作、实体设备、真实学校和远端 CI 分开记录。真实学校读取须有功能和连接方式授权；每次真实写入另需明确授权操作、目标、路线和时间。CI 不使用真实模型或学校凭据。

## SSO、域名回退与共享缓存覆盖

主认证由 SSO 取票验票、WebVPN 网关独立认证、按需 UC 激活及 `AuthTree` 单飞恢复覆盖；未知验票正文保留会话，明确 SSO 失效清理会话；UC 资料失败不单独注销主会话。

纯 `Auto` 软路由覆盖 Direct 优先、校外高概率 WebVPN 域名表、`DIRECT_ONLY` 限制、零字节/69 字节切换红线、纯内存 15 分钟域名偏好与写入发后 `retry::never()` 保护；固定路线隔离与跨路线读回仅保留给 `core_live` 与云盘/杭州等专用入口。业务缓存使用账号与查询键隔离，不含 `route` 分区，账号、日期、分页和查询隔离继续保留。日程投影共用业务内容并保留真实来源。北航云盘与日程云盘同步覆盖固定 Direct 使用及失效时的未发送拒绝保护。

## 原生能力与覆盖边界

原生测试保留以下入口：`integration_test/platform/`、`synthetic/cache/`，以及一个 `synthetic/app/` 宿主 smoke。它们覆盖真实安全存储、私有目录、网络、照片、包信息、系统方向，以及真实 Rust FFI 的离线启动、缺会话处理和缓存。

替身后端驱动的登录到首页流程由 `apps/ubaa_flutter/test/app/smoke_test.dart` 覆盖，因为原生集成绑定不注册测试输入法，应用未取得前台时文本输入不可靠。

原生材料测试同时隔离数据域和锁域：

| 平台 | 隔离方式 |
|---|---|
| Windows | 私有文件与真实 DPAPI/替换函数 |
| Apple | 独立 Keychain service |
| Android | 独立 Debug 应用 `cn.edu.ubaa.synthetic.materials`，访问安全存储前核对设备报告的实际包名。专用入口 `scripts/tests/platform/android_materials.py` 先核对 APK 实际包名和 debuggable 属性，再启动真实插件用例；普通构建的生产 ID 和 Release 签名逻辑不变 |
| Linux | 通用材料入口只验证目录；整 map 的真实写读在 `scripts/tests/linux-secure-storage.sh` 创建的独立 D-Bus、Secret Service 和 XDG 目录中执行 |

缺少专用入口标记或目录前提时先拒绝，不探测默认会话。原生适配的合成保护回归覆盖默认域 B、原目标和备份不变，真实原生写读仍由对应平台入口承担。

入口、平台、前提和 CI 归属集中在 `scripts/integration-tests.json`：

- `just integration-list` 查看清单。
- `just integration-test` 执行默认集合：按清单生成被忽略的聚合入口，在同一应用进程中依次运行，合并 Dart define 与持锁夹具，冲突时拒绝。
- `suite=ci-isolated` 逐文件构建运行，用于排查入口间的状态影响。
- 其他能力选择清单中的精确路径，不对整个目录通配执行。

宿主 smoke 分别验证真实 Bridge/Core 的本地错误传播和替身的正向登录，不包含真实登录、查询及写入的完整链路。原生缓存入口还核对云盘能力 DTO、同步进度与取消句柄，以及固定 Direct 缺会话时在网络前返回认证错误，不请求学校。

助手的模拟校园和双端实际操作见[助手与共享账号](#助手与共享账号)。普通测试引用的合成数据位于 `apps/ubaa_flutter/test/support/`，单元测试不导入原生入口。

Fixture、Widget 和构建成功不能代替真实原生能力或学校协议证据。

日程与主页投影覆盖由各层分担：Core 覆盖无缓存七来源等价、输入到达顺序、本地完成/隐藏/清除/重新挂起及已退出库失败；`packages/ubaa_app/test/store/resource_store_test.dart` 与 `packages/ubaa_app/test/session/app_session_startup_test.dart` 覆盖冷启动快照预填、槽位并行刷新、动态槽位回收与 SWR 重验；`packages/ubaa_host/test/features/home/school_refresh_test.dart`、`lazy_loading_test.dart`、`midnight_test.dart` 等覆盖宿主接线；UI 测试通过 `home_shell_harness.dart` 接收已投影结果并验证首页四项预览、快捷入口、上课流程、日程编辑/冲突提示与原功能导航。课程与学业合并后的领域继续覆盖状态矩阵、物理点击和无障碍语义。原生缓存 probe 通过真实 FRB、SQLite 和文件写出验证重复编辑、关闭重开及范围快照，不请求学校。系统保存面板和各平台设备结果单独记录。

桌面宿主只允许单实例：macOS 在 AppDelegate 初始化时发现同 Bundle ID 的其他进程即唤起它并退出，Windows 使用会话级命名互斥量并唤起已有窗口，Linux 由 GApplication 在会话总线上把重复启动转交主实例。该行为没有自动化测试，需在各平台手动重复启动验证。Core 会话文件锁与 resourceBusy 提示继续作为兜底，由 Rust 合同测试覆盖；跨进程启动锁原生集成测试已删除。

关于、照片和 iPad 方向测试保留截图元数据。需要保存 iOS 截图时，显式使用 `test_driver/ui_render.dart`，将 UBAA_UI_EVIDENCE_DIR 设为 `.ubaa_local/` 中本次运行的空子目录；安全校验由共享 evidence_directory 和单元测试保护。软键盘专用驱动已删除。方向用例需要唯一 UBAA_ROTATION_RUN_ID 和外部系统方向握手，不能用修改 Widget 尺寸替代。

Golden 保留既有 macOS 基准，变更基准必须审阅实际差异。`ubaa_ui` 的 `flutter_test_config.dart` 允许不超过 0.2% 的像素差异，吸收 CI 与本机的字体抗锯齿差别，可见的颜色、间距和布局变化仍会失败；测试里的固定时钟使用带 `+08:00` 的校园时刻，不随运行机器时区变化。运行媒体遵守 [底线](../../AGENTS.md#底线)。offline_startup/analyze.py 只保留历史测量材料分析，不再提供已删除 driver 的测量启动器。

## 首页投影覆盖的归属

首页启动与刷新编排由 `packages/ubaa_app/test/session/app_session_startup_test.dart`、`packages/ubaa_app/test/store/resource_store_test.dart` 与 `packages/ubaa_host/test/features/home/` 覆盖缓存首屏、教学周日期选择、投影合并、账号切换与静默重验。Domain 保留课程日历、范围和模型边界测试，学校待办排序与投影由 Core `agenda` 模块拥有，UI Widget 测试只验证展示与交互接线，不重复实现学校筛选算法。

身份复用与网关探测测试分别验证 Direct/WebVPN 的请求计数、批次结束、旧批次收尾、强制失效、重新登录、网络变化与派生读取撤销。测试计数只证明请求合并，不作为真实网络耗时。

## 命令宿主替换后的覆盖

`cli_contract`、`command_boundary` 和 `identity_lifecycle` 迁到公共命令 crate，保留全部协议 Mock、JSON/退出码、输入顺序、照片文件变化和身份能力回归。Core-live 的参数、子进程与源码分层检查迁到 `tools/core_live`。无效 Cgyy 内部验证码输入改在公共准备阶段验证，并继续检查安全 JSON 和敏感字段拒绝。

| 删除的旧入口或测试 | 保留覆盖 |
|---|---|
| Dart 命令入口、FRB 命令适配和输入测试 | `ubaa-cli` 的标准流、信号、超时、库锁忙及版本错误测试，`ubaa-command` 的输入准备、执行与输出队列测试，三端安装包命令分流检查 |
| 旧 CLI 独立索引、Keychain worker、路径锁与登记测试 | Platform 共享账号/材料事务的进程测试，Core 身份能力测试，Bridge 固定共享代次和生命周期测试 |
| 旧本机取消适配 | `agenda::tests::本机取消与期限均保留_v13_storage退出码` |
| 旧原生 Keychain 索引加本机日程读取 | 独立合成材料的 GUI/命令进程互通，实际平台安全材料测试分别报告 |
| 旧宿主自行拥有路线和 Session 的结构断言 | 公共命令使用 facade 的分层检查、固定路线协议 Mock 和受限注销能力测试 |

`just ux-e2e` 分别构建回环 Bridge 和 `account_command_worker`，通过 `UBAA_UX_COMMAND_WORKER` 将本次构建的绝对路径传给 [GUI 与命令跨进程测试](../../apps/ubaa_flutter/test_ux/shared_account_process_e2e_test.dart)。两个进程共享临时目录、合成材料和真实文件锁。测试核对登录代次、原账号日程恢复、前台水位、退出撤销和换号隔离。回环入口需要 `ux-sim`，合成 Vault 只由测试依赖开启。生产命令的 `--config-dir` 只覆盖业务目录，不能用来隔离平台材料。

[桌面安装包测试](../../scripts/tests/platform/desktop_command.py) 分别运行独立命令与 App 的 `--command` 入口，检查帮助、输入错误、标准流和退出码。Linux 另在隔离的 Secret Service 会话中检查材料兼容性。平台安全存储、真实已有材料的连续性与合成进程测试分别验收。

命令输入边界通过真实 parser/prepare 和生产 Runtime 核对空密码、错误阳光时间及缺失照片，材料工厂和学校客户端调用均为零。阳光照片准备后删除原文件的回归继续使用已准备的字节。恢复调度覆盖同账号外部继任后的新客户端单次执行，以及 cancelled、deadline、superseded 的独立结果。

日程独立快照的协调器覆盖保留账号关闭、路线变化、取消、同秒编辑、持久化失败、本机清除和删除防复活。旧共享文件的基版竞争覆盖改由双设备独立发布与逐记录合并覆盖，未知结果只读冻结。新增最高发布序号选择、坏快照整轮失败、跨进程唯一发布、持久成功回执和清除后的无正文在途覆盖。

应用服务的启动配置限流测试使用可控配额验证 IP 分桶、超额返回 429 和其他 IP 的独立额度。运行时测试另外调用 Node.js 进程内的 `BOOTSTRAP_LIMIT`，上报与删除测试保留限流配额耗尽覆盖。测试不通过连续发送 600 次请求来依赖真实分钟窗口。

## CI 执行分组

合并验收将 Flutter 格式与分析和测试分开，测试按包和 UI 文件组分配到独立托管运行器。所有 test 目录中的 *_test.dart 均进入一组，visual/golden 组保持 macOS 渲染。完整 Rust 测试继续在 Linux、macOS 和 Windows 执行，涵盖全部工作区目标。两个生产宿主用明确包列表在独立作业构建，共用生产依赖编译结果，不包含测试辅助 crate；默认 feature 与测试注入负向编译检查继续分别执行。Android 的 arm64-v8a、armeabi-v7a、x86_64 分配到三个托管作业，每个 APK 检查对应 Flutter/Rust 动态库，并拒绝混入其他 ABI。默认本地构建入口仍保留全部架构。

缓存续租测试保留 4,100 轮事务、回收边界与过期请求断言，仅在本测试连接使用内存回滚日志并关闭同步刷盘；磁盘持久化、重开和并发测试继续使用正常连接。详情核验期限继续覆盖正常期限、临近截止、最近截止、未知及无效截止和临近窗口内外等九种场景，使用原参数、期望请求数与独立数据库。

应用服务的首次同意开启与重新同意保留选择由 Core 状态回归、Node.js 服务测试及真实 Dart FFI 到本地 Node.js 与隔离 PostgreSQL 的联调覆盖。宿主回归（`packages/ubaa_host/test/settings/app_service_and_agenda_regression_test.dart`、`packages/ubaa_host/test/session/privacy_agreement_test.dart`）覆盖直接进入设置关闭统计、旧版基础模式重启保持关闭并通过开关确认后重新启用，以及政策升级重新同意保留已有开关状态。UI 应用服务测试（`packages/ubaa_ui/test/app/app_service_test.dart`）覆盖硬关闭、删除进行中的开关禁用、保存失败重试、确认和拒绝重新启用、离线政策阅读与变更要点展示；内部删除状态清理与后台重试由 `packages/ubaa_app` 会话生命周期测试及 Core/应用服务联调覆盖。

## 诊断报告覆盖

诊断测试使用最终可导出的安全字段判断不同失败能否区分，不能仅断言错误文案或报告长度。财务合成传输同时覆盖 Direct 与 WebVPN 的票据、登录、收入响应和分页异常；字段测试分别覆盖缺失、空值、错类型和金额格式。共享身份测试区分事务未完成与代次变化，Bridge 测试核对本地拒绝位置、单阶段写错误原因及固定路线不符。

Dart 回归覆盖原始异步堆栈、跨层原因、恢复失败的关联链、历史单项导出、权限与凭据的固定原因，以及日程旧账号失败不写入当前报告。服务恢复原有的“仅最终错误一条”断言改为检查最终记录，并增加原始认证失败、关联编号和恢复次数的断言；原有不自动重试、失败路线与账号隔离覆盖继续保留。合成输入的业务值不得出现在报告中。
