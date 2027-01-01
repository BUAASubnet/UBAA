---
description: 通过本地 stdio MCP 服务（ubaa-cli mcp serve）将全部 222 个 ubaa_* 校园工具接入 Claude Desktop、Cursor、Windsurf、Cherry Studio 与 Claude Code。
---

# MCP 接入指南

`ubaa-cli mcp serve` 通过本机标准输入输出（stdio）启动 MCP 服务，将全部 **222 个 `ubaa_*` 工具**直接暴露给 AI 客户端——无需监听端口、不经云端中转、也不用在 UBAA 里额外配置模型。

## 前置检查（30 秒）

1. 已安装桌面版 UBAA 并找到 `ubaa-cli` 路径（见 [安装与 PATH](/cli/#安装与-path)）。
2. 在终端单独登录 CLI。图形界面的账号与这里相互独立。

```bash
ubaa-cli auth login
ubaa-cli auth status
```

需要自动恢复时，改用 `ubaa-cli auth login --remember-password`。系统安全存储中的密码可供同一配置的 CLI 和 MCP 登录，包括其他使用该配置的会话。仅在信任这些客户端时启用。退出、取消记住和切号见[登录和保存密码](/cli/#登录和保存密码)。

## 登录与补验 {#登录与补验}

1. 用空参数 `{}` 调用 `ubaa_auth_status`，检查 `structuredContent.data.logged_in`。该状态无法保证所有路线都已就绪。
2. 调用 `ubaa_auth_login` 时用空参数 `{}`，复用可用会话或当前账号已获授权的密码。首次登录、缺少授权或本地图片识别仍需人工处理时，按提示在相同配置的交互终端运行 `ubaa-cli auth login`。统一认证密码和验证码都留在本机认证流程中。
3. 如果已登录但个别只读查询仍需要认证，可以向 `ubaa_auth_login` 传入 `{"for_operation":"ubaa_finance_incomes"}`。Core 只核验该查询所需的路线，已就绪时直接复用，缺失或过期时再补验，保留另一条会话。若返回 `auth_required`，在终端运行 `ubaa-cli auth login --for-operation finance.incomes`。补验不执行查询，成功后另行查询。不要自动重试写入。

旧客户端请刷新工具目录。统一认证的登录及 `ubaa_auth_reauth_ibuaa` 均拒绝 `password`，后者只接受空参数。原分步验证码工具已移除。MCP 不接收统一认证授权选项，也不向对话发送登录验证码图片。使用 Code Mode 时，先检查 `isError`、`structuredContent.partialError` 与实际路线，再筛选 `structuredContent.data`。

跨设备同步的保险库口令与统一认证密码分开处理。需要口令时，请在本机终端使用相应的 `ubaa-cli sync` 命令和 `--passphrase-stdin`，不要把口令发到对话中。

## 客户端配置 {#客户端配置}

### Claude Desktop / Cursor / Windsurf / Cherry Studio

在客户端的 MCP 配置文件中添加 `mcpServers` 项（按操作系统选择对应 `command` 路径）：

::: code-group

```json [macOS]
{
  "mcpServers": {
    "ubaa": {
      "command": "/Applications/UBAA.app/Contents/MacOS/ubaa-cli",
      "args": ["mcp", "serve"]
    }
  }
}
```

```json [Windows]
{
  "mcpServers": {
    "ubaa": {
      "command": "<UBAA安装目录>\\ubaa-cli.exe",
      "args": ["mcp", "serve"]
    }
  }
}
```

```json [Linux]
{
  "mcpServers": {
    "ubaa": {
      "command": "/path/to/bundle/ubaa-cli",
      "args": ["mcp", "serve"]
    }
  }
}
```

:::

- **Windows 路径说明**：默认安装目录为 `%LOCALAPPDATA%\Programs\UBAA`；部分 MCP 客户端不会自动展开环境变量，请将 `<UBAA安装目录>` 替换为实际绝对路径（可在 PowerShell 中运行 `Join-Path $env:LOCALAPPDATA 'Programs\UBAA\ubaa-cli.exe'` 查看）。
- 如需使用独立的 CLI 资料目录，在 `"mcp"` **之前**插入 `"--config-dir", "/绝对路径"`。

### Claude Code

直接通过命令行添加（macOS 示例，Windows/Linux 替换为对应路径）：

```bash
claude mcp add ubaa -- /Applications/UBAA.app/Contents/MacOS/ubaa-cli mcp serve
```

或在项目根目录放置 `.mcp.json`：

```json
{
  "mcpServers": {
    "ubaa": {
      "command": "/Applications/UBAA.app/Contents/MacOS/ubaa-cli",
      "args": ["mcp", "serve"]
    }
  }
}
```

### 连接验证

重启或刷新 MCP 客户端后，直接对 AI 说：「调用 `ubaa_auth_status` 检查我的 UBAA 登录状态」（空参数 `{}`）。返回结果的 `structuredContent.data.logged_in` 为 `true` 即表示连接和登录均已就绪。

> 服务在首次调用工具时才初始化会话，因此客户端握手阶段即使未联网也能正常列出工具。

## 安全与权限说明 {#安全与权限说明}

::: danger 全部读写操作均已开放，无分域授权与服务端确认
`ubaa-cli mcp serve` 提供 **222 项操作**——包括 `ubaa_mail_send`（发邮件）、`ubaa_libbook_reserve`（约座位）、`ubaa_bhpan_recycle_delete_forever`（永久删云盘文件）、`ubaa_evaluation_submit`（提交评教）等不可逆操作。**服务端不提供分域授权，也不会在写入前弹出二次确认。**
:::

- **务必开启客户端审批**：MCP 服务为每个工具标注了标准的 `ToolAnnotations`：
  - `readOnlyHint` 为 `true` 的有 **127** 项。其余 **95** 项包括认证、状态变更、写入和下载导出等操作。
  - `destructiveHint` 为 `true` 的有 **46** 项，涉及不可逆或高影响操作。
  - `openWorldHint`：是否访问本机以外的学校/外部服务。
  请根据这些标记在 MCP 客户端中开启**逐次审批**，不要对非只读工具无条件放行。
- **数据去向取决于你的客户端**：所有工具返回值都会交给该 MCP 客户端配置的外部大模型服务商处理。接入前请先确认客户端的隐私与数据留存设置。
- **查看精确 Schema**：任意工具的完整 JSON Schema 可在终端离线查看，例如：

```bash
ubaa-cli schema ubaa_libbook_reserve
```

## 典型工作流 {#典型工作流}

**工具命名规则**：将 CLI 操作 ID 中的 `.` 替换为 `_` 并加前缀 `ubaa_`，例如 `agenda.free_slots` → `ubaa_agenda_free_slots`、`schedule.terms` → `ubaa_schedule_terms`。

### 1. 查课表、作业与空闲时间（纯只读）

适合直接放行：

- 「帮我查这周课表和最近 7 天未完成的 SPOC / 希冀作业，按截止时间排序。」
- 「结合下周课表和本机日程，帮我找出周三和周五下午超过 1 小时的连续空闲时段。」

对应常用工具：`ubaa_schedule_terms`、`ubaa_schedule_week`、`ubaa_spoc_assignments`、`ubaa_judge_assignments`、`ubaa_agenda_free_slots`。

### 2. 图书馆选座预约（先预检、确认后再提交）

可以直接指定范围与限制，例如：「帮我查明天上午学院路图书馆一层的座位，只列出可选时段和最多五个座号，先不要预约。」

1. 依次调用 `ubaa_libbook_libraries` → `ubaa_libbook_areas` → `ubaa_libbook_area_schedule` → `ubaa_libbook_seats` 定位图书馆、楼层、区域、时段和座位。
2. 仅选择 `reserveEligibility` 为 `allowed` 且 `reserveTarget` 与座位 ID 一致的座位；调用 `ubaa_libbook_reserve_preflight`（`segment` 填时段 ID，`seat_id` 填座位 ID）。**预检不锁座。**
3. 本人确认目标座位与时间后，再以相同参数调用**一次** `ubaa_libbook_reserve`，并把预检返回的 `meta.resolved_route` 传给 `expected_route`。
4. 核对 `data.success` 与 `data.message`。若返回结果不明（`outcome_unknown` 为 `true`）、`isError: true` 或包含 `structuredContent.partialError`，**不要让 AI 自动重发**，只调用 `ubaa_libbook_bookings` 分页核对日期、时段、区域、座号和状态。

### 3. 校园邮箱与北航云盘

- **前置绑定**：使用邮件工具前，需先在终端执行 `ubaa-cli mail auth set --email YOUR_ID@buaa.edu.cn --password-stdin` 绑定邮箱**客户端专用密码**（不要使用统一认证密码）。
- **只读与写入**：查邮件（`ubaa_mail_read`）不会标记已读；调用 `ubaa_mail_send`（发信）、`ubaa_mail_trash`（移入已删除）、`ubaa_bhpan_delete`（移入回收站）、`ubaa_bhpan_recycle_delete_forever`（永久删除）前，请先在提示词里限定「先生成草稿或列出待操作对象，等我确认后再执行」，并在客户端审批弹窗中逐项核对参数。
- 注意：`ubaa_bhpan_*`、`ubaa_library_*`（当前借阅）与 `ubaa_cgyy_hangzhou_*` 仅支持直连，不走 WebVPN（`ubaa_libbook_*` 图书馆座位支持自动选路）。

更多命令参数与退出码见 [命令行工具（`ubaa-cli`）](/cli/)，连接失败或认证报错见 [故障排查](/tech/troubleshooting#cli-与-mcp)。
