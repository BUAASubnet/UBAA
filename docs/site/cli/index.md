---
description: 在终端、脚本与自动化任务中使用 UBAA 桌面版附带的 ubaa-cli：安装与 PATH 配置、独立登录与资料目录、222 项命令速查、JSON 调用规范与退出码。
---

# 命令行工具（`ubaa-cli`）

`ubaa-cli` 随 UBAA 桌面版安装包一同分发，无需启动图形界面即可查询校园信息、办理校园业务、管理本机日程或启动本地 MCP 服务。

## 安装与 PATH {#安装与-path}

目前没有单独的 CLI 安装包，请从[下载 UBAA](/download) 安装对应平台的桌面版（CLI 与桌面应用版本始终一致）。

| 平台 | 内置二进制路径 | 加入 `PATH` 建议 |
| --- | --- | --- |
| Windows | `%LOCALAPPDATA%\Programs\UBAA\ubaa-cli.exe` | 将 `%LOCALAPPDATA%\Programs\UBAA` 加入用户环境变量 `PATH`，或直接调用完整路径 |
| macOS | `/Applications/UBAA.app/Contents/MacOS/ubaa-cli` | 建立软链接到 `PATH` 中的目录（见下），推荐直接链接二进制 |
| Linux | `<解压目录>/bundle/ubaa-cli` | 建立软链接到 `PATH` 中的目录，或将可执行文件单独复制到目标机 |

**macOS 推荐配置：**

```sh
mkdir -p ~/.local/bin
ln -sf "/Applications/UBAA.app/Contents/MacOS/ubaa-cli" ~/.local/bin/ubaa-cli
ubaa-cli --version
```

确保 `~/.local/bin` 已在你的 `PATH` 中（如未加入，可在 `~/.zshrc` 添加 `export PATH="$HOME/.local/bin:$PATH"`）。

- **主程序转发**：三端也支持在应用主程序后加 `--command` 转发到 CLI（例如 `UBAA --command --help`），会绕过图形界面与单实例锁直接执行。Windows 脚本请直接调用 `ubaa-cli.exe`，以便准确等待结束并读取退出码。
- **Linux 无头环境 / SSH**：可只复制匹配架构的 `bundle/ubaa-cli`（保留执行权限）到远程机器，不需要图形会话；目标机需具备 `libsecret` 与 GLib 运行库，且访问凭据时当前用户必须有可用、已解锁的 Secret Service（如 GNOME 钥匙环）。远程主机不会继承本机登录态。
- **自行编译**：如须从源码构建（`cargo build --locked -p ubaa-cli`），见[参与开发](/tech/contributing)。
- 随应用安装的二进制会随应用更新、卸载；手动创建的软链接或独立副本需自行维护。

## 登录与资料目录 {#登录与资料目录}

::: warning 与图形界面完全独立
`ubaa-cli` 使用**独立的资料目录和系统安全存储**，与 UBAA 图形界面的登录态、业务缓存、邮箱绑定和本机日程互不共享。在图形版中登录或退出，不会影响 CLI / MCP，反之亦然。如需在两端同步自建日程，可分别开启北航云盘同步。
:::

| 平台 | 默认资料目录 | 凭据存储后端 |
| --- | --- | --- |
| macOS | `~/Library/Application Support/cn.edu.ubaa.cli` | 系统钥匙串（`cn.edu.ubaa.cli.vault`） |
| Linux | `${XDG_DATA_HOME:-~/.local/share}/cn.edu.ubaa.cli` | libsecret / `org.freedesktop.secrets` |
| Windows | `%APPDATA%\cn.edu.ubaa\ubaa-cli` | 用户级 DPAPI（`vault.dpapi`） |

**指定独立目录**：通过 `--config-dir <绝对路径>`（优先级更高）或环境变量 `UBAA_CONFIG_DIR` 覆盖默认目录。相对路径会直接报错（退出码 `2`）。注意：换目录会隔离资料与钥匙串前缀，但系统安全存储仍归属当前操作系统用户。

### 登录和保存密码

首次登录请在本机交互终端运行 `ubaa-cli auth login`，按提示输入账号和密码。密码输入会隐藏。登录成功后，同一配置的 CLI 和 MCP 可以复用会话。默认不为新账号保存密码。

```bash
# 如需自动恢复，首次登录时明确记住密码
ubaa-cli auth login --remember-password

# 查看登录状态和双路线结果
ubaa-cli auth status

# 使用已授权的凭据重新登录
ubaa-cli auth login --use-saved

# 停止记住密码，本次登录成功后删除凭据
ubaa-cli auth login --use-saved --remember-password=false

# 退出并清除凭据，加 --clear-data 可同时清除本机资料
ubaa-cli auth logout
```

- **授权范围**　记住密码后，使用同一配置的 CLI 和 MCP 客户端都可以自动登录，包括其他使用该配置的对话。原来只记住密码、未授权自动登录的记录需要在终端重新输入并选择记住。切换账号时需在本机显式传入 `--clear-previous`，这会清除原账号的命令行资料。
- **验证方式**　Core 按网络环境选路，并在本机尝试识别图片验证码。校外自动模式下，任一路线就绪即可完成普通登录。需要人工处理时，打开终端提示的临时 PNG 图片并输入验证码。输入 `:refresh` 只换图，若新页面已无验证码，确认后才会提交。
- **脚本调用**　可通过 `--username YOUR_USERNAME --password-stdin` 或 `--username-stdin --password-stdin` 按行传入凭据。请勿把密码写入命令行、脚本或 MCP 配置。旧版分步命令改用一次 `auth login`。无交互终端且需要人工验证时，返回 `auth_required`。
- **按需补验**　若已登录但财务查询仍需认证，可运行 `ubaa-cli auth login --for-operation finance.incomes`，已记住密码时可加 `--use-saved`。补验只处理当前账号所需路线，保留另一条会话和校区偏好，完成后再查询。补验不允许切号或改授权。
- 同目录下的多个 `ubaa-cli` 与 `ubaa-cli mcp serve` 进程会通过文件锁协调凭据读写。CLI 补验后，常驻 MCP 在下一次在线调用前检查会话变化。

## 常用命令速查 {#常用命令速查}

```bash
# 课表与成绩
ubaa-cli schedule terms
ubaa-cli schedule today
ubaa-cli schedule week --term 2026-2027-1 --week 8
ubaa-cli grades list --term 2025-2026-2
ubaa-cli grades summary

# 本机日程（不请求学校服务）
ubaa-cli agenda list --from 2026-11-01 --to 2026-11-08
ubaa-cli agenda free-slots --from 2026-11-01 --to 2026-11-08
ubaa-cli agenda export --from 2026-11-01 --to 2026-11-08 --output-path ./agenda.ics

# 财务与宿舍（支持简写：reimburse / dorm / elec）
ubaa-cli finance incomes
ubaa-cli finance reimburse
ubaa-cli dorm info
ubaa-cli dorm elec

# 北航云盘（仅直连，不走 WebVPN）
ubaa-cli bhpan roots
ubaa-cli bhpan list --help

# 校园邮箱（需先绑定客户端专用密码，切勿填统一认证密码）
ubaa-cli mail auth set --email YOUR_ID@buaa.edu.cn --password-stdin
ubaa-cli mail folders
ubaa-cli mail list --help

# 图书馆座位与研讨室预约
ubaa-cli libbook libraries --day 2026-11-01
ubaa-cli libbook bookings
ubaa-cli cgyy sites
ubaa-cli cgyy orders
```

::: tip 常用简写别名
- `dormitory` → `dorm`
- `dormitory electricity` → `elec`
- `finance reimbursements` → `reimburse`
- `schedule week` → `current`
:::

**财务与宿舍提示**：`finance incomes` 查学生收入，`finance reimbursements` 查报销款；核账时只合计成功且金额已知的报销款，财务记录不代表银行实际到账。`dorm info` 仅查宿舍位置，`dorm elec` 查空调与照明剩余电量、预估电费和单价。

### 全功能命令模块速查表

`ubaa-cli` 共注册 **12 个模块、222 项操作**。

| 模块（操作数） | 子命令路径与用途 |
| --- | --- |
| 认证、账户与缓存（14） | `auth {login, status, logout, reauth-ibuaa}`、`user show`、`account {scope, set-campus}`、`cache {read, invalidate, usage, clear}`、`app-service {status, mark-announcement-read, dismiss-update}` |
| 课表、考试与成绩（13） | `schedule {terms, weeks, week, today, import}`、`exam {terms, list}`、`grades {overview, list, summary, baseline}`、`classroom search` |
| 课程作业、回放与签到（27） | `spoc {courses, assignments, diagnostics, assignment, files, file}`、`recording {catalog, session, summary, transcript, slides, export-notes, export-slides}`、`judge {assignments, diagnostics, assignment, links}`、`signin {today, courses, attendance, qr, decode-qr, scan}` |
| 评教、博雅、图书与阳光（32） | `evaluation {all, pending, preflight, submit}`、`bykc {profile, courses, course, course-image, chosen, statistics, select, deselect, sign-preflight, sign-in, sign-out}`、`library {loans, renew-preflight, renew}`、`libbook {libraries, areas, area-detail, area-schedule, seats, bookings, reserve-preflight, reserve, cancel-preflight, cancel}`、`ygdk {overview, records, preflight, submit}` |
| 研讨室与杭州空间（17） | `cgyy {sites, purposes, day, orders, detail, lock-code, reserve-preflight, reserve, cancel-preflight, cancel}`、`cgyy hangzhou {sites, day, orders, captcha, reserve, cancel-preflight, cancel}` |
| 门户、网络、宿舍与财务（10） | `portal {profile, metrics}`、`network usage`、`dormitory {info, electricity, snapshot}`、`finance {incomes, reimbursements}`、`health-cloud page`、`webpage fetch` |
| 诉求与报修（16） | `ihome {list, detail, config, notices, notice, react}`、`repair {list, detail, photo, campuses, communities, buildings, form, create, review}` |
| 校园邮箱（16） | `mail {auth, alias, folders, list, search, read, reply-template, attachment, mark-seen, mark-flagged, trash, draft, send}` |
| 北航云盘（34） | `bhpan {login, capabilities, roots, quota, list, stat, search, suggest-name, mkdir, rename, move, copy, delete, upload, upload-version, upload-fast, download, download-prepare, revisions, restore-revision}`、`bhpan recycle`、`bhpan share`、`bhpan version` |
| 图书馆云打印（9） | `cloud-print {documents, scans, preview, scan, upload, delete, stations, records}` |
| 本机日程与同步（20） | `agenda {list, show, unsynced, free-slots, create, edit, delete, complete, reopen, clear, export}`、`agenda overlay`、`agenda sync {pull, push, create, disable, force-republish, discard-pending}` |
| 跨设备同步（14） | `sync {status, detect, enable, disable, init-vault, unlock, lock, change-passphrase, reset-vault, pull, push}`、`sync pref {get, set, list}` |

不确定具体子命令或参数时，运行 `ubaa-cli --help`、`ubaa-cli <模块> <子命令> --help`，或直接用 `ubaa-cli schema` 离线查询完整定义。

## 脚本与 JSON 调用 {#脚本与-json-调用}

`ubaa-cli schema` 离线输出 **CLI JSON Schema v30** 和全部操作目录，也可按操作 ID 或 MCP 工具名查看单项输入、输出和命令路径：

```bash
ubaa-cli schema
ubaa-cli schema agenda.list
ubaa-cli schema ubaa_agenda_list
ubaa-cli schema auth.login
ubaa-cli schema ubaa_auth_login
```

`operations` 列出 CLI 定义。MCP 工具优先使用 `mcpOverrides` 中的同名定义，其他工具复用 CLI 定义。登录和 i 北航重认证的 MCP 输入均不包含统一认证密码。

### 输入方式

除按字段生成的 `--<参数名>`（snake_case 转 kebab-case）外，所有带参数的命令都支持：

```bash
# 内联 JSON
ubaa-cli --json agenda list --input-json '{"from":"2026-11-01","to":"2026-11-08"}'

# 从文件或 stdin 读取 JSON 对象（上限 1 MiB）
ubaa-cli --json agenda list --input ./query.json
cat ./query.json | ubaa-cli --json agenda list --input -
```

显式传入的命令行参数优先覆盖 JSON 中的同名字段；`--input` 与 `--input-json` 互斥，`--password-stdin` / `--username-stdin` 不能与 `--input -` 同时使用。

### `--json` 响应结构

加全局参数 `--json` 后，标准输出会返回单行 JSON 信封（字段为 camelCase）：

```json
{
  "schemaVersion": 30,
  "ok": true,
  "op": "schedule.terms",
  "data": {},
  "meta": {
    "networkState": "online",
    "initialRoute": "direct",
    "resolvedRoute": "direct",
    "usedFallback": false
  },
  "error": {
    "code": "...",
    "kind": "...",
    "message": "...",
    "retryable": false,
    "outcomeUnknown": false
  }
}
```

- **部分失败**：若操作取得了部分结果但后续步骤失败，`ok` 为 `false`，且 **`data` 与 `error` 会同时存在**；脚本应同时检查退出码、`ok`、`data` 与 `error`。
- **执行时限**：单次命令总预算为 **120 秒**（涵盖 stdin 读取、锁等待、网络与输出交付），取消或超时后有 2 秒清理宽限。
- **写入不自动重试**：CLI 直接执行写操作，不会在失败后自动重试。若 `error.outcomeUnknown` 为 `true`，说明请求可能已到达学校服务器，**严禁脚本自动重发**，请先调用对应的只读查询命令核对结果。

## 退出码 {#退出码}

| 退出码 | 含义 |
| ---: | --- |
| `0` | 成功（含 `--help`、`--version` 及正常退出 MCP 服务） |
| `2` | 参数或输入 JSON 无效（含非绝对路径的 `--config-dir`） |
| `3` | 未登录、凭据错误、权限不足或会话已失效 |
| `5` | 网络错误、超时、上游不可用或写入结果不明（`outcomeUnknown`） |
| `6` | 业务拒绝、当前不支持、上游格式变更或解析失败 |
| `7` | 内部错误、安全存储/缓存/输出失败、任务取消或 MCP 启动失败 |
| `8` | 触发应用服务强制更新限制，需升级版本后再调用 |

下一步：把 `ubaa-cli` 接入 AI 客户端请看 [MCP 接入指南](/cli/mcp)；遇到钥匙串、网络或路径问题请查看 [故障排查](/tech/troubleshooting#cli-与-mcp)。
