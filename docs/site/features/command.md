---
description: 在终端使用 UBAA 桌面版附带的 ubaa-cli 命令查询校园信息、办理校园业务和管理本机日程。
---

# 桌面命令模式

本页帮你在终端里使用 UBAA：找到 `ubaa-cli` 命令、完成常用查询，以及在脚本中安全地调用。

`ubaa-cli` 可以查询校园信息、办理校园业务和管理本机日程。它使用独立的资料目录与系统安全存储（与图形界面互不共享登录态、缓存和本机日程），适合在终端使用或写脚本调用。

## 找到命令

Windows、macOS 和 Linux 的官方安装包都附带 `ubaa-cli`，不需要另外下载，见[下载 UBAA](/download)。命令与图形应用来自同一个安装包，版本始终一致。

| 平台 | 命令位置 | 加入 PATH 的方式 |
| --- | --- | --- |
| Windows | 安装目录中的 `ubaa-cli.exe`，默认在 `%LOCALAPPDATA%\Programs\UBAA` | 把安装目录加入 PATH，或直接运行完整路径 |
| macOS | `UBAA.app/Contents/MacOS/ubaa-cli` | 把该文件链接到 PATH 中的目录，或使用下面的脚本 |
| Linux | 解压目录 `bundle/` 中的 `ubaa-cli` | 把它链接到 PATH 中的目录 |

三端的 `ubaa-cli` 都可以在终端独立运行。使用本机验证窗口时，请保留桌面安装包的完整目录。也可以在应用主程序后加 `--command`，例如 `./UBAA --command --help`。Windows 脚本请直接调用 `ubaa-cli.exe`，便于等待命令结束并读取退出码。

macOS 可以在 PATH 中的目录创建名为 `ubaa-cli` 的脚本，路径改为实际安装位置，再添加执行权限：

```sh
#!/bin/sh
exec "/Applications/UBAA.app/Contents/MacOS/UBAA" --command "$@"
```

## 常用查询

```bash
ubaa-cli --help
ubaa-cli auth login
ubaa-cli auth status
ubaa-cli schedule terms
ubaa-cli grades list --term 2025-2026-1
ubaa-cli finance incomes
ubaa-cli finance reimbursements
ubaa-cli dormitory info
ubaa-cli dormitory electricity
ubaa-cli agenda list --from 2026-11-01 --to 2026-11-08
ubaa-cli agenda export --from 2026-11-01 --to 2026-11-08 --output-path ./agenda.ics
```

- 交互终端会隐藏密码输入。脚本可用 `--username YOUR_USERNAME --password-stdin` 从标准输入读取一行密码。请勿将密码写进参数、脚本或 MCP 配置。
- 切换账号会清除原账号的命令行本机数据，确认后请在本机登录时加 `--clear-previous`。
- `finance incomes` 查学生收入，`finance reimbursements` 查报销款，也可简写为 `finance reimburse`。核账时只合计成功且金额已知的报销款，和收入分开统计。财务记录不代表银行实际到账。
- `dormitory info` 仅查宿舍位置，`dormitory electricity` 查空调与照明电表的剩余电量、预估电费和单价（`dormitory` 可简写为 `dorm`，`electricity` 可简写为 `elec`）。
- 本机日程的查询和导出不请求学校服务。
- 命令结束只关闭当前进程，退出账号使用 `ubaa-cli auth logout`。

## 登录和验证码

同一资料目录的 CLI 与 MCP 共用账号、会话和授权。第一次要单独登录，即使图形界面已经登录。以下选项默认关闭，登录成功后按账号保存。

| 登录选项 | 作用 |
| --- | --- |
| `--remember-password` | 在系统安全存储中保存密码。以后用 `ubaa-cli auth login --use-saved`，在本机确认后使用 |
| `--auto-login` | 同时记住密码，允许 CLI 和 MCP 在当前配置下自动恢复同一账号 |
| `--captcha-in-chat` | 允许把验证码发给 MCP 客户端。图片和回复可能发往外部服务并留在对话记录里 |

例如，运行 `ubaa-cli auth login --remember-password` 可只记住密码。已保存密码时，运行 `ubaa-cli auth login --use-saved --auto-login=false --captcha-in-chat=false`，成功后关闭自动登录和对话展示。设置 `--remember-password=false` 也会关闭自动登录。学校明确拒绝已保存的密码时，本机会清除这条失效凭据。`ubaa-cli auth logout` 会清除保存的密码和这些授权，已交给客户端的信息无法收回。

在 Windows、macOS 和 Linux 桌面上，运行 `ubaa-cli auth login --window` 可在独立的 Flutter 窗口中登录并设置授权。已保存密码时，密码框留空即可确认使用。点验证码图片能换一张。脚本已传入账号和密码时，加 `--window` 只在需要验证码时弹窗。

认证路线沿用图形端的判断。校内只准备直连，明确校外时并行尝试直连与 WebVPN。通常任一路就绪即可使用。无图形会话时，使用同一配置下的交互终端运行 `ubaa-cli auth login`。需要手工验证时，按提示打开本机临时图片并填写，输入 `:refresh` 可换一张。

如果已登录但某项查询仍要求认证，可用 `ubaa-cli auth login --for-operation finance.incomes --use-saved` 只补验该查询需要的路线。未保存密码时省略 `--use-saved`。补验本身不执行业务，成功后再查询。

## 接入本机 MCP 客户端 {#为本机-mcp-客户端授权}

在可信的客户端中选择标准流（stdio），命令填 `ubaa-cli` 或其完整路径，参数依次填 `mcp`、`serve`。客户端会启动 `ubaa-cli mcp serve`，无需配置端口或模型。

**MCP 客户端能执行与命令行相同的全部读写操作。** 例如，`ubaa_schedule_terms` 查询课表学期，`ubaa_mail_send` 直接发信。UBAA 不提供分域授权或写入前的二次确认。客户端可能把结果发给外部服务，接入前请检查客户端的工具调用和数据发送设置。

同一个项目只需配置一次服务。接入后，可让助手用 `ubaa_auth_status` 和空参数 `{}` 查询登录状态，查看 `structuredContent.data.logged_in`。命令模式与图形界面的登录状态彼此独立。

### 通过 MCP 登录

1. 用空参数 `{}` 调用 `ubaa_auth_login`。首次在本机窗口输入统一认证账号和密码，分别选择是否记住密码、允许自动登录和在对话里展示验证码。只记住密码时，下次登录仍须在窗口确认。传 `{"local":true}` 可强制使用本机窗口。
2. 查看 `structuredContent.data.registered`。为 `true` 时已完成。为 `false` 时，按 `routes` 中的 `image_index` 匹配标准 PNG 图片块（从 0 开始，只计图片），请用户填写。未授权对话展示时，验证码只在本机处理。
3. 在同一 MCP 服务进程内调用 `ubaa_auth_interactive_submit`，传入返回的 `session_id` 和 `answers` 数组。每条答案包含原样返回的 `route`、`revision` 和用户填写的 `answer`。按最新结果判断是否完成。
4. 刷新用 `ubaa_auth_interactive_refresh_captcha`，传 `session_id` 和 `route`。刷新后只提交新版本。客户端无法显示图片时，传 `session_id` 给 `ubaa_auth_interactive_continue` 改用本机窗口，或用 `ubaa_auth_interactive_cancel` 取消。服务退出或交互过期后需要重新发起。

已登录的只读查询需要补验时，可用 `{"for_operation":"ubaa_finance_incomes"}` 调用 `ubaa_auth_login`。具体路线由 Core 决定。窗口需要与 CLI 配套的 UBAA 桌面程序和图形会话。窗口不可用时请在同一配置的交互终端登录，验证码不会因此自动发到对话。

**旧客户端迁移**　`ubaa_auth_login`、`ubaa_auth_interactive_submit` 和 `ubaa_auth_reauth_ibuaa` 均拒绝 `password`。重新认证 i 北航使用空参数。原 CLI 分步命令改用单次 `auth login`。邮箱客户端专用密码和云盘提取码沿用各自的接口。

支持 Code Mode 的客户端可以在本地串联查询、筛选和汇总，只把需要的结果交给模型。普通客户端仍可逐项调用。每个工具的审批方式由客户端决定。

### 让助手查询图书馆座位

可以直接告诉助手日期、时间、地点和允许的操作范围。例如「帮我查明天上午学院路图书馆一层的座位，只列出可选时段和最多五个座号，先不要预约」。

1. 用 `ubaa_libbook_libraries` 和 `ubaa_libbook_areas` 逐级定位图书馆、楼层和区域。用 `ubaa_libbook_area_schedule` 匹配日期和时段，再用 `ubaa_libbook_seats` 查座位。
2. 只选择 `reserveEligibility` 为 `allowed` 且 `reserveTarget` 匹配座位 ID 的座位。调用 `ubaa_libbook_reserve_preflight` 时，`segment` 用所选时段的 ID，`seat_id` 用座位 ID。**预检不锁座。**
3. 用户确认后，以相同参数调用一次 `ubaa_libbook_reserve`，可把预检的 `meta.resolved_route` 传给 `expected_route`。核对 `data.success` 和 `data.message`。提交结果不明时只用 `ubaa_libbook_bookings` 分页核对日期、时段、区域、座号和状态，暂未查到也不要自动重发。

## 修改与脚本调用

运行 `ubaa-cli schema` 可离线查看 CLI JSON Schema v30 和全部核心读写操作。`operations` 列出 CLI 定义。查询 MCP 工具时先按工具名匹配 `mcpOverrides`，未命中再查 `operations`。用操作 ID 或 MCP 工具名查看单项输入、输出和命令路径。

```bash
ubaa-cli schema agenda.list
ubaa-cli schema ubaa_agenda_list
ubaa-cli --json agenda list --input-json '{"from":"2026-11-01","to":"2026-11-08"}'
```

上例查询 11 月 1 日至 7 日的日程。也可以用 `--input 文件路径` 读取 JSON 对象，或用 `--input -` 从标准输入读取。单独指定的参数优先于 JSON 中的同名字段。

- 写入会直接执行。调用前用子命令的 `--help` 核对账号、目标和参数。
- 使用 `--json` 时同时检查退出码、`ok` 和业务结果。部分失败时，`data` 和 `error` 可以同时出现。
- CLI 和 MCP 都不会自动重试写入。若 CLI 返回的 `error.outcomeUnknown` 为 `true`，先查询记录核对结果，脚本不要自动重发。

## 资料目录

命令默认使用独立的资料目录与系统安全存储，与图形界面互不共享登录状态、缓存和本机日程，退出或切换账号互不影响；如需在两端同步自建日程，可分别开启北航云盘同步。

也可以通过 `--config-dir <绝对路径>` 或环境变量 `UBAA_CONFIG_DIR` 指定独立目录（命令行参数优先）。系统安全存储里的账号材料仍属于当前系统用户，单独换目录不等于隔离系统级凭据环境。

## 平台说明

通过 SSH 使用 Linux 命令时，可以只复制匹配系统和架构的 `bundle/ubaa-cli`，保留执行权限。目标机需要 libsecret 和 GLib 运行库，不需要图形会话。访问账号时，当前系统用户必须有可用且已解锁的 Secret Service（如 GNOME 钥匙环）。远程主机不会继承本机登录状态。

随应用安装的命令会随应用一起更新、卸载。手动创建的 PATH 链接或脚本和单独复制的命令需要自行维护。

想自己从源码构建，见[参与开发](/tech/contributing)。
