# App 命令模式设计

本文供实现桌面命令入口的开发者使用，说明统一 App 命令链路、输入输出、纯 `Auto` 软路由与各平台运行条件。产品行为见[桌面命令模式](desktop-shared-state.md)。

文中 H1、H2 等编号是命令模式开发时的任务编号：H1 指共享账号与恢复服务，H2 指公共命令运行时与各平台入口单元，H3、H4 分别指命令库迁移和 `core-live` 迁出，用于对应决策记录与历史证据。

## 公共链路与模块责任

原生入口保留 argv 和标准流，识别 GUI 或命令角色，然后将参数数组传给纯 Dart 命令入口。Rust 只解析一次，返回不透明计划及能力需求。Dart 按计划取得最少的目录、材料和账号能力，通过 `BridgeClient::open` / `open_account` 与 `CommandRuntime` 获取客户端句柄；Rust 执行一次命令尝试（直连 `CommandExecutor` 与 `Repository`），Dart 按规则处理认证过期或外部状态更新，最后由 Rust 统一渲染。

| 层 | 责任 |
|---|---|
| 原生 | 角色分流、标准流和信号、单调起点、消息循环、本进程强制收尾 |
| 纯 Dart 命令运行时 | 最少能力初始化、账号绑定、一次恢复和重跑编排、普通关闭（严禁引入 Flutter/UI 闭合依赖，`D1-CLI`） |
| `crates/ubaa_command` | 唯一 clap 命令树、计划、typed 输入、direct backend、单次执行、结果与 human/JSON v24 渲染、退出码 |
| Bridge 命令适配器 | 在 Rust 内共享单槽 `Arc<UbaaClient>`（无 `ClientPool` 与 `barrier.write()`）与可选 `AgendaStore` |
| Core facade | 纯 `Auto` 软路由、学校协议、`AuthTree`、SQLite v9 仓储与 `CommandExecutor` 直接写入 |

原生只识别角色标记，Dart 不复制命令语法。命令入口不启动 `bootstrapUbaaHost`、`AppSession`、联网监听或首页预取。句柄通过 opaque 引用传递，不传裸指针、密码、Cookie 或序列化 Session。Bridge 依赖命令库，命令库不依赖 Bridge。

公共 Rust 接口按以下阶段组织：

```text
parse(argv) -> CommandPlan
CommandPlan.requirements() -> CommandRequirements
prepare_input(plan, input, control) -> PreparedCommand
execute_attempt(prepared, backend, control) -> AttemptOutcome
AttemptOutcome = Completed(ResultHandle) | AuthExpired(target, route, result) | SharedStateChanged(target, result)
ResultHandle.render(control, stdout, stderr) -> exitCode
```

- **纯 `Auto` 软路由**：生产 CLI 移除了 `LoginArgs` 中的 `--mode`（`CliConnectionMode`），全线运行与 GUI 相同的纯 `Auto` 软路由（15 分钟内存 `DomainRoutes`、`DIRECT_ONLY` 拦截、零字节/69 字节切换 WebVPN）。显式固定路线调试能力独立保留在 `tools/core_live`。
- **直接写入与双进程同步**：学校写入（`bykc select/deselect/sign`、`libbook reserve/cancel`、`library renew`、`cgyy submit/cancel`、`ygdk submit`、`evaluation submit`、`spoc submit`、`bhpan`、`ihome`、`cloud-print`）直接调用 Core `CommandExecutor`（写前 401 单飞重放 1 次、发后固定 `retry::never()`），废除两阶段 `WriteIntent` / `readback_hints` / `OutcomeUnknown`。写成功后 Core 立即调用 `repo.invalidate` 推进 SQLite v9 `control.mutation_seq`；GUI 切回前台通过 `check_mutation_seq()` 即可实时同步 CLI 写入变更。`signin perform` [已弃用](../protocol/parity/signin.md#2026-11-26-停用-stu_auto_sign签到统一为二维码)，保留原有学校写入分类。

生产命令使用 App 共享材料和当前账号，不使用旧独立 Rust 宿主、专用账号索引或材料 worker。公共协议和命令回归位于 `crates/ubaa_command/tests`，`core-live` 位于独立的 `tools/core_live`，覆盖归属见[测试策略](../development/testing.md#命令宿主替换后的覆盖)。

## 身份、本机数据与恢复

命令工厂从安全索引捕获不可自行构造的活动账号快照，核对身份、恢复许可、持久代次及目录，然后绑定账号客户端。argv 用户名、裸 alias、普通 profile 和旧 JSON 均不能建立合法账号映射。显式登录登记继续使用真实成功 profile/Core 身份能力，普通状态查询不能兑换登记能力。`canRestore` 表示命令进程和下次启动的恢复许可，不记住密码的 GUI 本次登录授权只保存在发起登录的 `AppSession` 中。

`Local` 计划只取得合法本机账号和 `AgendaStore`。仅显式 `--school-cache` 才取得同账号已有 SQLite v9 缓存，不创建网络客户端、不探测网关、不调用认证状态或恢复服务。缺索引、坏库、缺 `CacheKey` 或冲突时保留原件并失败，不新造 alias 或密钥。关闭自动登录不阻止合法本机日程访问。业务缓存使用 SQLite v9 加密四表（非淘汰 `user_state` 保留用户配置与基线），日程保持独立明文 SQLite，普通清缓存不删除日程。

网络前后、提交凭据前、学校写入前及交付前均核对账号作用域。材料锁只覆盖短本机事务，不跨网络、交互和慢管道持有。主会话通过双槽 `session.json` CAS 与 GUI 协同。

只读恢复规则如下：

1. 在线只读计划复用已有会话或在需要时走 `AuthTree` 恢复所需会话，再执行读取。
2. 首次尝试明确返回 `authentication_required`，且身份一致、作用域有效、允许恢复时，丢弃整条尚未交付的尝试并执行一次认证恢复后完整重跑；第二次过期直接失败。网络错误、解析错误和异身份均不提交密码。
3. 同账号外部会话更新且允许续接时刷新客户端重读，并消耗同一重跑额度。退出、切号和许可撤销均停止旧命令。
4. 显式登录、退出和聚合状态走认证服务。学校写入仅允许在发送非幂等 POST 之前执行单飞重认重放 1 次或命令入口级切 WebVPN；一旦发出 POST，严格 `retry::never()`，超时或网络失败直接返回错误，绝不自动重发。

## 输入、输出、期限与退出码

输入由宿主注入，支持逐行、EOF、错误和取消。密码由宿主的隐藏输入能力准备，不新增明文密码 argv，也不把密码交给普通回显输入。文件路径由 Rust 解释一次，保持相对当前目录语义。Windows 逐项传参数，不重新拼接命令字符串。

执行返回 typed 结果，不向 stdout 渲染。最终尝试确认后才能输出。Rust renderer 遵循 [CLI JSON 合同（v24）](../contracts/auth-and-user.md) 及 [`cli-json.schema.json`](../contracts/cli-json.schema.json)（`CLI_JSON_SCHEMA_VERSION = 24`）规定的 envelope、human 格式和帮助参数树：元数据保留 `schemaVersion: 24` 与 `resolvedRoute` / `networkState` / `usedFallback` 事实观测，移除 `routePolicy` 与 `hints`。评教与日程同步保留 `outcome_unknown` 状态及可供核对的结果。本机结果继续使用 `feature=agenda`、operation、accountState，不伪造 `resolvedRoute`。云盘传输进度最多每 500 毫秒向 stderr 交付一行，逐次等待实际写入，不占用 stdout 的最终结果。进度输出失败取消同一命令并返回 7，总期限停止仍保留在线退出码 5。

有界输出采用拉取与确认：每块最多 64 KiB，每条流的队列及在途块合计最多四块；stdout/stderr 两条流合计最多 512 KiB。每条流每次只有一个尚未确认的块。生产线程在队列满时等待，消费端完成实际写入及刷新后才确认。不得使用无界 StreamSink 或先构造完整输出字符串代替背压。短写继续写入剩余字节，断管或刷新失败停止输出并返回 7，两条流都刷新完成后才允许返回 0。

macOS/Windows 在 Engine 初始化前复制继承的标准流句柄，将 Engine/VM/CRT 日志送至 stderr。Dart 通过专用通道传递字节，原生在非消息线程写管道。Linux AOT 直接使用继承 fd。消费端失败、取消或到期必须唤醒等待中的生产线程。交付开始前先核对作用域；开始交付后发生身份变化、取消或 I/O 错误就停止后续字节，不重跑、不追加第二个 JSON。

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

## macOS

采用 Developer ID 分发并关闭 App Sandbox。保留 Bundle ID、Team 和产品身份，分别保留 Debug JIT 与 Release 实际需要的 Hardened Runtime 权限，不为加载便利扩大 library validation 豁免。

同一 `.app` 主程序在 `NSApplicationMain`、XIB 和 GUI 锁之前分流。命令角色使用无窗口 FlutterEngine，窄注册材料等必要能力，运行 RunLoop，结束后关闭本进程 Engine。GUI 角色继续正常界面启动。GUI 专有角色锁放固定 OS 用户私有目录，O_NOFOLLOW、0600、非阻塞 flock，持有到 GUI 退出，不删除或替换锁文件。第二 GUI 只能经本机激活端点唤起持有者，不能按 Bundle ID 把命令误认作 GUI。

PATH 文档化安装 `~/.local/bin/ubaa-cli` 符号链接，直接 App 二进制支持 `--command`。默认 App 启动 GUI，名为 `ubaa-cli` 的命令入口无参数进入帮助。

目录保持既有 path_provider 算法。钥匙串优先原位延续 service/account、材料键和 ACL。Release 性能目标：热启动本机命令 P95≤0.5 秒、正常冷启动 P95≤1.5 秒、峰值 RSS≤150 MiB。

## Linux 与 SSH 部署

采用纯 Dart AOT、既有 FRB 和 Rust `.so`，在 GTK/GApplication 之前分流，不启动 Flutter Engine，不依赖 DISPLAY、Wayland 或 Xvfb。GUI 使用原 runner，命令不登记 GUI application ID。命令运行包与 GUI 严格同版本，SSH 可只安装命令运行包。动态库只从受信安装目录加载，不搜索当前目录。

目录显式复现 GUI applicationId 和历史兼容逻辑，保留 `UBAA_CONFIG_DIR` 业务覆盖，材料协调锁固定在 OS 当前用户的私有域。材料强制 Secret Service（`org.freedesktop.secrets`），使用窄 libsecret Service API 适配 `SecureMaterialTransport`。

首批发行版为 Debian 12 amd64/arm64，以及 Ubuntu 24.04 LTS amd64。SSH 部署与无图形 Docker 验收遵循同布局验证与非特权隔离规则。

## Windows

采用控制台子系统 `ubaa-cli.exe`，图形程序 `UBAA.exe` 使用 WIN32 子系统。两个程序位于同一目录，共用 data、Engine/Rust DLL 和版本清单。控制台入口使用 wmain，严格逐项 UTF-16→UTF-8，通过 `MsgWaitForMultipleObjectsEx`、PeekMessage/DispatchMessage 保持 Engine 消息处理，继承句柄保持管道语义，控制信号 handler 只设原子标志和事件。

## 验收

公共命令、共享服务、平台入口和旧宿主迁出按同一产品结果验收。旧命令合同、输入顺序、身份生命周期和只读开发工具覆盖已迁入公共库及 `tools/core_live`，具体映射见[测试策略](../development/testing.md)。`D1-CLI` 导入闭包检查确保 `apps/ubaa_flutter/bin/ubaa.dart` 可纯 Dart 编译，不引入任何 Flutter 传递依赖。全部认证、查询、学校写入与本机日程命令共用上述链路，`core-live` 独立保留为开发工具。
