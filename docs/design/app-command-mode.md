# App 命令模式设计

本文供实现桌面命令入口的开发者使用，说明统一 App 命令链路、输入输出、纯 `Auto` 软路由与各平台运行条件。产品行为见[桌面命令模式](desktop-shared-state.md)。

账号与授权的取舍见 ADR 0012（已归档至 Git 历史），面向用户的命令示例见[桌面命令模式](../site/features/command.md)。

## 公共链路与模块责任

三端都交付 `ubaa-cli`。从终端直接运行命令和通过 App 的 `--command` 分流，最终执行同一个 Rust 程序。Rust 命令进程不加载 Flutter、Dart 或 FRB，也不占用 GUI 单实例锁。需要本机验证窗口时，单独启动配套的 Flutter 子进程。

| 层 | 责任 |
|---|---|
| 桌面原生入口 | 识别命令角色，保留工作目录、参数、标准流与退出码 |
| `crates/ubaa_cli` | 接入终端、管道、信号和总期限，准备输入，调度命令并交付结果 |
| [ops](../../crates/ubaa_cli/src/ops/mod.rs) | 注册类型化操作，定义命令路径、工具名、读写类型、恢复目标和执行函数 |
| [command](../../crates/ubaa_cli/src/command/mod.rs) | 从操作目录生成 clap 命令树和 JSON Schema，处理 CLI 输出格式与退出码 |
| [mcp](../../crates/ubaa_cli/src/mcp/server.rs) | 列出共享业务和独立认证工具，通过标准流返回结构化结果和已授权的验证码图片 |
| `crates/ubaa_cli/src/session`、`vault` | 管理独立 CLI 和 MCP 的账号索引、会话、缓存及系统安全存储 |
| Core facade | `Auto` 软路由、学校协议、`AuthTree`、SQLite v9 仓储与 `CommandExecutor` 写入 |

生产入口 `ubaa_cli::run_desktop` 与可注入的 `run_with` 共用参数解析、输入准备和结果交付。无参数时显示帮助。帮助、版本、参数和输入错误都在打开账号前返回。命令不启动 `AppSession`、联网监听或首页预取。

CLI 和 MCP 都通过 `OperationContext::dispatch` 执行操作。每项操作的输入和输出架构从同一个 Rust 函数签名推导。例如，`agenda.free_slots` 对应命令 `ubaa-cli agenda free-slots` 和工具 `ubaa_agenda_free_slots`。

CLI 和 MCP 共享业务操作。统一认证单独注册 MCP 入口，直接按工具定义解析与执行。

| 范围 | 主要操作 |
|---|---|
| 身份与本机管理 | 登录与交互式认证、用户资料、账号、缓存、应用服务 |
| 教学 | 课表、考试、成绩、空教室、SPOC 作业与文件、录播、希冀、二维码签到、评教 |
| 校园业务 | 博雅、图书借阅与续借、图书馆座位、阳光打卡、北京和杭州场馆预约、门锁码查询 |
| 校园生活 | 门户、校园网、宿舍与电量、财务、健康云、网页读取、iHome、报修 |
| 邮箱与文件 | 邮箱绑定、别名管理、邮件读写与附件、北航云盘全部 28 项操作、云打印 |
| 日程 | 本机日程读写、空档查询、ICS 导出、云盘同步 |

学校请求使用 Core 的 `Auto` 软路由。固定路线调试见 `tools/core_live`。CLI 和 MCP 均直接执行写入，不设置额外的权限管理或交互确认步骤。所有写入错误和部分失败中的错误均标记为 `retryable=false`。若写入结果未知，保留 `OutcomeUnknown`，先只读核对，绝不自动重发。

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

`OperationContext` 绑定当前账号和会话。本机日程保存在独立的明文 SQLite 库中，清理业务缓存不会删除日程。日程查询可通过 `--school-cache` 合并同账号的学校缓存，显式同步才访问云盘。

只有 `SchoolRead` 允许读取恢复。指定 `RecoveryTarget` 的读取在身份一致且允许恢复时可补跑一次。`SchoolReadNoRetry`、认证和写入不走读取恢复流程。写入前的会话准备由 Core 负责，写请求一旦可能到达上游就不得重发。

## 输入、输出、期限与退出码

操作参数可以逐项提供，也可用 `--input <路径|->` 或 `--input-json <对象>` 传入 JSON。单项参数优先。密码使用终端隐藏输入或 `--password-stdin`，后者不能与 `--input -` 共用标准输入。

`ubaa-cli schema` 输出 [CLI JSON Schema v30](../../crates/ubaa_cli/src/command/io/schema.rs)，包含 CLI 结果结构、`operations` 目录与优先于同名操作的 `mcpOverrides`。仅 MCP 提供的交互工具使用空 `cli_path`。`ubaa-cli schema [op_id]` 指定操作 ID 或 MCP 工具名时只输出该项定义，包括 `cli_path`、`mcp_name`、`kind`、`destructive`、`retryable`、`input_schema` 和 `output_schema`。

操作返回 `OpSuccess` 或 `OpError`。CLI 的 `--json` 输出包含 `schemaVersion`、`op` 和 `ok`，按结果附带 `data`、`meta` 和 `error`。部分失败时 `ok=false`，已取得的数据和错误一并返回。路由信息来自实际请求，结果未知时 `error.outcomeUnknown=true`。

有界输出采用拉取与确认：每块最多 64 KiB，每条流的队列及在途块合计最多四块；stdout/stderr 两条流合计最多 512 KiB。每条流每次只有一个尚未确认的块。生产线程在队列满时等待，消费端完成实际写入及刷新后才确认。不得使用无界 StreamSink 或先构造完整输出字符串代替背压。短写继续写入剩余字节，断管或刷新失败停止输出并返回 7，两条流都刷新完成后才允许返回 0。

Rust 直接读写继承的标准流，管道读写在阻塞任务中执行。消费端失败、取消或到期必须唤醒等待中的生产线程。交付开始前先核对作用域；开始交付后发生身份变化、取消或 I/O 错误就停止后续字节，不重跑、不追加第二个 JSON。

命令默认共用 120 秒总预算，从原生单调时钟起算。stdin、锁排队、材料、恢复、业务重跑和输出共享剩余时间，阶段不重置预算。Ctrl+C、SIGTERM、完成通道断开和期限都撤销本消费者，不执行 logout。停止后最多两秒收尾。

Rust `CommandControl` 控制异步尝试和输出队列。Core 的操作作用域读取同一个控制柄，在材料锁释放后的最终发送边界及对象流块同步检查原绝对期限。任意同步 `BufRead`、`Write` 或原生材料调用不能由 async select 抢占，宿主必须提供可取消的适配器，并由进程收尾上限处理仍阻塞的本进程线程。

| 退出码 | 行为 |
|---|---|
| 0 | 成功，输出及必要收尾完成；help/version 按原 clap 语义成功 |
| 2 | 参数或 typed 输入错误 |
| 3 | 认证失败、缺登记、旧身份能力 |
| 5 | 网络、超时、服务不可用或写入结果未知 |
| 6 | 不支持、业务拒绝、上游变化或解析失败 |
| 7 | 本机材料/存储、内部故障、输出失败、在线取消、本机取消或期限 |
| 8 | 需要升级客户端（应用服务强更门控生效） |

<a id="桌面-mcp-方案-a"></a>

## 桌面 MCP

本机客户端启动 `ubaa-cli mcp serve`，通过 `rmcp` 标准流交换 JSON-RPC 消息。服务不监听网络端口，也不加载 Rig 或模型配置。

`initialize`（2025-11-25）与 `server/discover`（2026-07-28）从同一份服务配置返回 `instructions`。只注册一次服务。`tools/list` 始终列出完整的 `ubaa_*` 目录，桌面服务首次执行工具时才打开账号会话。客户端可按任务检索工具，按需提供输入架构。是否缓存目录、注入哪些定义、逐项审批哪些操作由客户端决定。

每次 `tools/call` 调用一个独立操作。只读、破坏性和外部访问标记供客户端判断风险。成功结果在 `structuredContent.data` 中。若 `isError` 为真，区分直接返回的错误与保留了 `data` 的 `partialError`。两者都要检查 `outcome_unknown`。接入方式见[桌面命令模式](../site/features/command.md#为本机-mcp-客户端授权)。

### 本机授权和认证恢复

统一认证密码仅从 CLI 本机输入、本机窗口或当前账号的安全存储取得。MCP 登录和补验不会接受客户端传入的账号、密码或授权标志。记住密码、允许自动登录、在对话中展示验证码均由用户在本机选择。只记住密码时需本机确认，自动登录还须核对账号和配置。退出或切换账号会撤销旧授权。

本机窗口由 CLI 按当前可执行文件的路径启动同目录的 `UBAA --cli-auth`。桌面 runner 在 GUI 单实例检查前核对调用来源，使用独立的 Flutter 引擎，只装载表单、主题和验证码组件，跳过插件注册、主应用引导和账号存储。CLI 与子进程通过专用管道交换表单和像素帧，不共用 MCP 的标准流，不向窗口发送已保存的密码。登录、刷新和验证复用同一窗口，命令结束、取消或超时后关闭窗口。

显式登录使用 Core 的 `prepare_quiet_login_for` 和 `submit_quiet_login`。没有必需路线时任一路就绪即可登记，不固定后续业务路线。`for_operation` 只接受有 `RecoveryTarget` 的只读操作，由 Core 复用读取恢复的选路结果，在原账号内完成单路补验，不重放操作。

尚需人工验证时，授权过的对话用 PNG 图片块传递验证码。文本和结构化结果仅含状态、图片序号、有效期、交互标识与路线版本。未授权时只用本机窗口。交互凭据在服务内短暂保留，完成、取消、重开登录、账号代次变化或超时后失效。命令和迁移示例见[通过 MCP 登录](../site/features/command.md#通过-mcp-登录)。

### 客户端 Code Mode 示例

下面的只读示例在客户端组合两次查询。假设服务名为 `ubaa`，客户端提供 `tools` 和 `text`。工具前缀按实际客户端调整。`areaId` 来自区域列表，`day`、`startTime`、`endTime` 来自用户指定的日期和时间。找不到唯一匹配时返回当天时段供选择。

```js
function problem(reply) {
  const body = reply.structuredContent
  if (body?.partialError) return body.partialError
  if (reply.isError || body?.data == null) return body?.code ? body : "未取得有效结果"
  return null
}

async function candidates(area_id, day, start, end) {
  const schedule = await tools.mcp__ubaa__ubaa_libbook_area_schedule({ area_id })
  const plan = schedule.structuredContent
  const date = plan?.data?.days.find(d => d.day === day)
  const slots = date?.timeSlots ?? []
  const matches = slots.filter(t => t.start === start && t.end === end)
  const error = problem(schedule)
  if (error || matches.length !== 1) {
    return { day, slots, route: plan?.meta?.resolved_route, error: error ?? "请核对日期和时段" }
  }
  const [slot] = matches
  const query = { area_id, day, start_time: slot.start, end_time: slot.end }
  const result = await tools.mcp__ubaa__ubaa_libbook_seats(query)
  const body = result.structuredContent
  const eligible = (body?.data ?? []).filter(s =>
    s.reserveEligibility === "allowed" && s.reserveTarget && s.reserveTarget === s.id.trim())
  return {
    query, segment: slot.id, route: body?.meta?.resolved_route, error: problem(result),
    count: eligible.length,
    seats: eligible.slice(0, 5).map(s => ({ no: s.no, seat_id: s.reserveTarget }))
  }
}

text(await candidates(areaId, day, startTime, endTime))
```

客户端只把候选摘要交给模型。发现错误时保留原因，不能把空候选解释为满座。选定座位后，将 `query` 的四个字段加上 `segment` 和 `seat_id` 传给 `ubaa_libbook_reserve_preflight`。预检和正式预约各自独立，服务端不执行脚本。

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
