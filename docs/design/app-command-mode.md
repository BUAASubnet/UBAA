# App 命令模式设计

本文供实现桌面命令入口的开发者使用，说明统一 App 命令链路、输入输出、纯 `Auto` 软路由与各平台运行条件。产品行为见[桌面命令模式](desktop-shared-state.md)。

账号与授权的取舍见 ADR 0012（已归档至 Git 历史），面向用户的命令示例见[桌面命令模式](../site/features/command.md)。

## 公共链路与模块责任

三端都交付 `ubaa-cli`。从终端直接运行命令和通过 App 的 `--command` 分流，最终执行同一个 Rust 程序。命令不启动 Flutter Engine，不加载 Dart 或 FRB，也不占用 GUI 单实例锁。

| 层 | 责任 |
|---|---|
| 桌面原生入口 | 识别命令角色，保留工作目录、参数、标准流与退出码 |
| `crates/ubaa_cli` | 接入终端、管道、信号和总期限，准备输入，调度命令并交付结果 |
| `crates/ubaa_cli/src/command` | 唯一的 clap 命令树、执行计划、单次尝试、human/JSON 渲染与退出码 |
| `crates/ubaa_cli/src/session`、`vault` | 管理独立 CLI 和 MCP 的账号索引、会话、缓存及系统安全存储 |
| Core facade | `Auto` 软路由、学校协议、`AuthTree`、SQLite v9 仓储与 `CommandExecutor` 写入 |

生产入口 `ubaa_cli::run_desktop` 与可注入的 `run_with` 共用参数解析、输入准备和结果交付。无参数时显示帮助。帮助、版本、参数和输入错误都在打开账号前返回。命令不启动 `AppSession`、联网监听或首页预取。

- **纯 `Auto` 软路由**：生产 CLI 移除了 `LoginArgs` 中的 `--mode`（`CliConnectionMode`），全线运行与 GUI 相同的纯 `Auto` 软路由（15 分钟内存 `DomainRoutes`、`DIRECT_ONLY` 拦截、零字节/69 字节切换 WebVPN）。显式固定路线调试能力独立保留在 `tools/core_live`。
- **直接写入与独立存储**：常规学校写入（`bykc select/deselect/sign`、`libbook reserve/cancel`、`library renew`、`cgyy submit/cancel`、`ygdk submit`、`spoc submit`、`bhpan`、`ihome`、`cloud-print`）直接调用 Core `CommandExecutor`（写前 401 单飞重放 1 次、发后固定 `retry::never()`），废除通用两阶段 `WriteIntent` / `readback_hints` / `OutcomeUnknown` 包装；仅教学评教与日程同步保留各自业务级 `outcome_unknown` 状态。写成功后 Core 立即调用 `repo.invalidate` 推进 CLI 自身 SQLite v9 的 `control.mutation_seq`。`signin perform` [已弃用](../protocol/parity/signin.md#2026-11-26-停用-stu_auto_sign签到统一为二维码)，保留原有学校写入分类。

CLI 与 MCP 使用与桌面 GUI 隔离的独立数据目录和系统安全存储命名空间，互不干扰。公共协议和命令回归位于 `crates/ubaa_cli/tests`，`core-live` 位于独立的 `tools/core_live`，覆盖归属见[命令宿主替换后的覆盖](../development/engineering-and-testing.md#命令宿主替换后的覆盖)。

学校客户端读取已保存的安装级更新门控，不主动刷新启动配置。两条标准流刷新成功后，命令按当前隐私政策和安装级统计授权记录启动事件。只有已确认的账号才能附带身份统计，入队时再次核对原账号代次。发送或重试删除最多占用两秒，且不得超过命令剩余期限。取消或断管时跳过收尾，应用服务失败不改变业务退出码。

## CLI 会话与凭据适配

CLI 与 MCP 通过 `crates/ubaa_cli/src/session` 与 `crates/ubaa_cli/src/vault` 管理自身独立的账号、会话和系统安全存储，与桌面 GUI 的数据目录和钥匙串/Vault 命名空间完全分离。Core facade 通过进程内 `AccountFence` 核对当前代次；只有显式指定 `RecoveryTarget` 的可重复读取才能通过 `read_with_recovery` 补跑一次，下载、挑战和写入不走这条路径。

| 系统 | CLI 数据目录 | CLI 安全存储命名空间 |
|---|---|---|
| macOS | `~/Library/Application Support/cn.edu.ubaa.cli` | 登录钥匙串 `service = "cn.edu.ubaa.cli.vault"`、前缀 `ubaa.cli.v1.` |
| Windows | `%APPDATA%\cn.edu.ubaa\ubaa-cli` | 当前用户 DPAPI 密文文件 `vault.dpapi`、前缀 `ubaa.cli.v1.` |
| Linux | `${XDG_DATA_HOME:-~/.local/share}/cn.edu.ubaa.cli` | libsecret `schema = "cn.edu.ubaa.cli.vault"`、`account = "cn.edu.ubaa.cli"`、前缀 `ubaa.cli.v1.` |

显式 `--config-dir` 或 `UBAA_CONFIG_DIR` 覆盖目录时，通过 `.ubaa-profile.v1` 自动隔离安全存储命名空间。学校密码只经凭据许可交给认证请求；模型 API 密钥不进入 CLI 或 MCP。全部六个 Flutter 平台统一使用[平台安全存储适配](../architecture/flutter-platforms.md#42-安全材料)。

## 身份、本机数据与恢复

命令工厂从安全索引捕获不可自行构造的活动账号快照，核对身份、恢复许可、持久代次及目录，然后绑定账号客户端。argv 用户名、裸 alias、普通 profile 和旧 JSON 均不能建立合法账号映射。显式登录登记继续使用真实成功 profile/Core 身份能力，普通状态查询不能兑换登记能力。`canRestore` 表示命令进程和下次启动的恢复许可，不记住密码的 GUI 本次登录授权只保存在发起登录的 `AppSession` 中。

`Local` 计划只取得合法本机账号和 `AgendaStore`。仅显式 `--school-cache` 才取得同账号已有 SQLite v9 缓存，不创建网络客户端、不探测网关、不调用认证状态或恢复服务。缺索引、坏库、缺 `CacheKey` 或冲突时保留原件并失败，不新造 alias 或密钥。关闭自动登录不阻止合法本机日程访问。业务缓存使用 SQLite v9 加密四表（非淘汰 `user_state` 保留用户配置与基线），日程保持独立明文 SQLite，普通清缓存不删除日程。

网络前后、提交凭据前、学校写入前及交付前均核对账号作用域。材料锁只覆盖短本机事务，不跨网络、交互和慢管道持有。主会话通过双槽 `session.json` CAS 与 GUI 协同。

启动对账与 GUI 共用重置规则。需要重置时，先发布撤销代次，再逐个删除索引内账号的模型配置和缓存密钥，全部完成后才清空别名。删除中断时保留索引以便续办。正常退出或可续接的保存事务保留模型配置。

**退出和清除**要区分用户名与登录代次。例如 CLI 用同一账号重新登录后，旧 GUI 仍可能显示原确认框。`AccountLifecycle` 撤销前核对快照，删除账号数据库及密钥前在材料事务中复核撤销代次。`AppSession` 在释放客户端后再次核实，再调用 Host 清理偏好。普通退出遇到新登录保留新绑定；清除时的 `LocalAccountConflict` 向上传递，Host 提示“本机数据清除未完成”，不按旧别名继续删除。已完成的步骤不保证回滚。

只读恢复规则如下：

1. 在线只读计划复用已有会话或在需要时走 `AuthTree` 恢复所需会话，再执行读取。
2. 首次尝试明确返回 `authentication_required`，且身份一致、作用域有效、允许恢复时，丢弃整条尚未交付的尝试并执行一次认证恢复后完整重跑；第二次过期直接失败。网络错误、解析错误和异身份均不提交密码。
3. 同账号外部会话更新且允许续接时刷新客户端重读，并消耗同一重跑额度。退出、切号和许可撤销均停止旧命令。
4. 显式登录、退出和聚合状态走认证服务。学校写入仅允许在发送非幂等 POST 之前执行单飞重认重放 1 次或命令入口级切 WebVPN；一旦发出 POST，严格 `retry::never()`，超时或网络失败直接返回错误，绝不自动重发。

## 输入、输出、期限与退出码

输入由宿主注入，支持逐行、EOF、错误和取消。密码由宿主的隐藏输入能力准备，不新增明文密码 argv，也不把密码交给普通回显输入。文件路径由 Rust 解释一次，保持相对当前目录语义。Windows 分流时保留角色标记之后的 UTF-16 原文，不经过 shell。

执行返回 typed 结果，不向 stdout 渲染。最终尝试确认后才能输出。Rust renderer 遵循 [认证与用户合同](../contracts/core-and-session.md#认证与用户) 及 `ubaa-cli schema` 输出的 JSON Schema 规定的当前 envelope、human 格式和帮助参数树：元数据保留 `schemaVersion` 与 `resolvedRoute` / `networkState` / `usedFallback` 事实观测，移除 `routePolicy` 与 `hints`。评教与日程同步保留 `outcome_unknown` 状态及可供核对的结果。本机结果继续使用 `feature=agenda`、operation、accountState，不伪造 `resolvedRoute`。云盘传输进度最多每 500 毫秒向 stderr 交付一行，逐次等待实际写入，不占用 stdout 的最终结果。进度输出失败取消同一命令并返回 7，总期限停止仍保留在线退出码 5。

有界输出采用拉取与确认：每块最多 64 KiB，每条流的队列及在途块合计最多四块；stdout/stderr 两条流合计最多 512 KiB。每条流每次只有一个尚未确认的块。生产线程在队列满时等待，消费端完成实际写入及刷新后才确认。不得使用无界 StreamSink 或先构造完整输出字符串代替背压。短写继续写入剩余字节，断管或刷新失败停止输出并返回 7，两条流都刷新完成后才允许返回 0。

Rust 直接读写继承的标准流，管道读写在阻塞任务中执行。消费端失败、取消或到期必须唤醒等待中的生产线程。交付开始前先核对作用域；开始交付后发生身份变化、取消或 I/O 错误就停止后续字节，不重跑、不追加第二个 JSON。

命令默认共用 120 秒总预算，从原生单调时钟起算。stdin、锁排队、材料、恢复、业务重跑和输出共享剩余时间，阶段不重置预算。Ctrl+C、SIGTERM、完成通道断开和期限都撤销本消费者，不执行 logout。停止后最多两秒收尾。

Rust `CommandControl` 控制异步尝试和输出队列。Core 的操作作用域读取同一个控制柄，在材料锁释放后的最终发送边界及对象流块同步检查原绝对期限。任意同步 `BufRead`、`Write` 或原生材料调用不能由 async select 抢占，宿主必须提供可取消的适配器，并由进程收尾上限处理仍阻塞的本进程线程。

| 退出码 | 行为 |
|---|---|
| 0 | 成功，输出及必要收尾完成；help/version 按原 clap 语义成功 |
| 2 | 参数或 typed 输入错误 |
| 3 | 认证失败、缺登记、旧身份能力 |
| 5 | 网络、在线期限、上游不可达 |
| 6 | 上游变化或解析失败 |
| 7 | 本机材料/存储、内部故障、输出失败、在线取消、本机取消或期限 |
| 8 | 需要升级客户端（应用服务强更门控生效） |

在线取消映射 `internal_error/7`，在线期限映射 `timeout/5`，本机取消或期限映射 `storage/7`。准确原因进入 stderr 和 JSON 错误消息。语言入口装载前的动态库/OS 故障保留原生诊断，不能伪造成功信封。

## 桌面 MCP 方案 A

`ubaa-cli mcp serve` 由桌面客户端作为子进程启动，使用 `rmcp` 标准流。stdout 只传 JSON-RPC，诊断写入 stderr，标准输入关闭后退出。MCP 在普通命令解析前独立分派，不接受 Shell 命令，不改变普通 CLI 的 JSON Schema。服务直接调用 [ubaa_tools](../../crates/ubaa_tools/src/backend/)，不加载 Rig、模型配置、个人记忆或学校写入工具。

在独立终端执行 `ubaa-cli mcp grant --agenda-read --spaces --campus 沙河`，核对账号和范围后输入“确认授权”。三个标准流都必须连接终端。许可对同一系统账户下能启动服务的程序生效。`--all-readonly --campus 沙河` 包含所有只读域，不含个人标题和写入。`mcp status` 显示当前范围，`mcp revoke` 撤销许可并清除旧键，不退出学校账号。

| 选项 | 工具 | 范围 |
|---|---|---|
| `--agenda-read` | `campus_agenda` | 个人安排、缓存课表、考试、作业，日期含首尾，最多 31 天。仅同时授予 `--include-personal-titles` 且请求指定 `include_personal_titles: true` 时返回个人标题 |
| `--agenda-write` | `manage_local_agenda` | 增删改本机事项、完成状态、全天安排、重复范围及校内条目的本地覆盖。仅写本机日程，若已开启日程云同步则可能随后自动同步至北航云盘 |
| `--spaces --campus 校区` | `campus_spaces` | 学院路、沙河或杭州三选一，查询空教室、场馆、图书馆座位和我的预约，不返回门锁码 |
| `--academic` | `campus_academic` | 课程、成绩与 GPA、学分、博雅、评教状态、课程资料。按空档筛选还须有日程读取许可 |
| `--loans` | `campus_loans` | 在借图书、到期时间与续借条件 |
| `--campus-info` | `campus_info` | 概况、一卡通、校园网、未读邮件数、打卡进度、学生收入与报销款、体测、宿舍与电表和静态指南 |
| `--files` | `campus_files` | 北航云盘、云打印和 SPOC 列表。云盘和课程文件详情限 1 MiB 以内的 UTF-8 纯文本（txt、csv、md） |
| `--recordings` | `campus_recordings` | 按课程列出录播，按单课节取摘要或搜索字幕。关键词 2～64 字符，最多返回 8 个带时间点的片段，每段至多 192 字符 |

`campus_info` 的 `dormitory` 和 `electricity` 分别返回宿舍位置与房间电表（剩余电量、单价和预估电费），省略床位编码、电表 ID 与表号，且查宿舍位置不请求电表服务。`finance` 和 `reimbursements` 分别返回学生收入与报销款。两类明细都省略内部流水号，金额以两位小数的元字符串返回。`finance_summary` 分别合计应发、扣税和实发金额，`reimbursements_summary` 只合计成功且金额已知的报销款。两类记录使用独立的加密缓存，在线时 30 分钟内可复用，离线读取时标记 `stale`。

`mcp-grant.v3` 绑定账号数据标识、登录代次和随机授权标识。旧版许可不生效。退出、切号、撤销或重新授权后必须重连。未授权工具不列出，按名称直接调用也会拒绝。在线读取只使用已有会话，不提交保存的密码。云盘列表和详情在同一连接内复用客户端句柄。

每次调用的 120 秒总期限包括串行排队。读取期间定期复核授权，等待网络时释放 Vault 锁，交付前再次核对。写入前在同一材料事务内核对原授权、账号代次、取消状态和期限，再同步操作本机日程库。已提交的变更不会因断开连接而回滚，结果不明时先读取核对。操作示例见[桌面命令模式](../site/features/command.md)。

## macOS

采用 Developer ID 分发并关闭 App Sandbox。保留 Bundle ID、Team 和产品身份，分别保留 Debug JIT 与 Release 实际需要的 Hardened Runtime 权限，不为加载便利扩大 library validation 豁免。

同一 `.app` 主程序在 `NSApplicationMain`、XIB 和 GUI 锁之前分流。命令角色通过 `execv` 将当前进程替换为 `Contents/MacOS/ubaa-cli`，保留进程号和信号。GUI 角色继续正常界面启动。GUI 专有角色锁放固定 OS 用户私有目录，O_NOFOLLOW、0600、非阻塞 flock，持有到 GUI 退出，不删除或替换锁文件。第二 GUI 只能经本机激活端点唤起持有者，不能按 Bundle ID 把命令误认作 GUI。

推荐把 `~/.local/bin/ubaa-cli` 链接到包内的同名文件。已有指向主程序的同名链接和 `UBAA --command` 脚本仍然有效。CocoaPods 构建阶段按 `ARCHS` 嵌入命令，发布时先用同一 Developer ID 签署命令，再签署外层应用并公证。

目录保持既有 path_provider 算法。钥匙串优先原位延续 service/account、材料键和 ACL。Release 性能目标：热启动本机命令 P95≤0.5 秒、正常冷启动 P95≤1.5 秒、峰值 RSS≤150 MiB。

## Linux 与 SSH 部署

`UBAA --command` 从 `/proc/self/exe` 确定同目录的 `ubaa-cli`，在 GTK/GApplication 初始化前调用 `execv`。SSH 可单独安装同版本命令程序，不需要 GUI 的 `lib/`、`data/`、DISPLAY、Wayland 或 Xvfb。

目录显式复现 GUI applicationId 和历史兼容逻辑，保留 `UBAA_CONFIG_DIR` 业务覆盖，材料协调锁固定在 OS 当前用户的私有域。材料强制 Secret Service（`org.freedesktop.secrets`），Vault 通过 libsecret 访问已有材料。

首批发行版为 Debian 12 amd64/arm64，以及 Ubuntu 24.04 LTS amd64。SSH 部署与无图形 Docker 验收遵循同布局验证与非特权隔离规则。

## Windows

`ubaa-cli.exe` 使用控制台子系统，`UBAA.exe` 保持 WIN32 子系统。App 收到首个参数 `--command` 时，在创建 GUI 互斥量前用 `CreateProcessW` 启动同目录命令，继承标准句柄并等待子进程退出。脚本应直接使用控制台程序，以便 shell 等待命令结束。两者共用 Windows 版本资源、图标和兼容性清单，安装器仍按原目录整体安装和卸载。

## 验收

`crates/ubaa_cli/tests` 覆盖命令进程、输入与退出码。`scripts/tests/platform/desktop_command.py` 在三端检查包内命令和 App 分流，单独复制命令验证无参数帮助，并检查 JSON 错误、标准流和退出码。账号恢复和共享材料另用合成数据验证，详见[工程规范与测试](../development/engineering-and-testing.md#测试策略与各层职责)。
