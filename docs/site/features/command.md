---
description: 在终端使用 UBAA 桌面版附带的 ubaa-cli 命令查询校园信息、操作云盘和管理本机日程。
---

# 桌面命令模式

本页帮你在终端里使用 UBAA：找到 `ubaa-cli` 命令、完成常用查询，以及在脚本中安全地调用。

`ubaa-cli` 可以查询校园信息、操作云盘和管理本机日程。它使用独立的资料目录与系统安全存储（与图形界面互不共享登录态、缓存和本机日程），适合在终端使用或写脚本调用。

## 找到命令

Windows、macOS 和 Linux 的官方安装包都附带 `ubaa-cli`，不需要另外下载，见[下载 UBAA](/download)。命令与图形应用来自同一个安装包，版本始终一致。

| 平台 | 命令位置 | 加入 PATH 的方式 |
| --- | --- | --- |
| Windows | 安装目录中的 `ubaa-cli.exe`，默认在 `%LOCALAPPDATA%\Programs\UBAA` | 把安装目录加入 PATH，或直接运行完整路径 |
| macOS | `UBAA.app/Contents/MacOS/ubaa-cli` | 把该文件链接到 PATH 中的目录，或使用下面的脚本 |
| Linux | 解压目录 `bundle/` 中的 `ubaa-cli` | 把它链接到 PATH 中的目录 |

三端的 `ubaa-cli` 都可以独立运行，无需启动图形界面。也可以在应用主程序后加 `--command`，例如 `./UBAA --command --help`。Windows 脚本请直接调用 `ubaa-cli.exe`，便于等待命令结束并读取退出码。

macOS 可以在 PATH 中的目录创建名为 `ubaa-cli` 的脚本，路径改为实际安装位置，再添加执行权限：

```sh
#!/bin/sh
exec "/Applications/UBAA.app/Contents/MacOS/UBAA" --command "$@"
```

## 常用查询

```bash
ubaa-cli --help
ubaa-cli auth login --username YOUR_USERNAME
ubaa-cli auth status
ubaa-cli schedule terms
ubaa-cli grades list --term 2025-2026-1
ubaa-cli finance incomes
ubaa-cli finance reimbursements
ubaa-cli dormitory info
ubaa-cli dormitory electricity
ubaa-cli agenda list --from 2026-11-01 --to 2026-11-08
ubaa-cli agenda export --from 2026-11-01 --to 2026-11-08 --output ./agenda.ics
```

- 密码通过不回显输入或标准输入提供，不放在命令参数中。
- `finance incomes` 查学生收入，`finance reimbursements` 查报销款，也可简写为 `finance reimburse`。核账时只合计成功且金额已知的报销款，和收入分开统计。财务记录不代表银行实际到账。
- `dormitory info` 仅查宿舍位置，`dormitory electricity` 查空调与照明电表的剩余电量、预估电费和单价（`dormitory` 可简写为 `dorm`，`electricity` 可简写为 `elec`）。
- 本机日程的查询和导出不请求学校服务。
- 命令结束只关闭当前进程，退出账号使用 `ubaa-cli auth logout`。

## 为本机 MCP 客户端授权

使用带有 `mcp` 子命令的桌面版。先在终端通过 `ubaa-cli auth login` 登录，确认当前账号允许恢复会话。UBAA 不需要配置模型，也不会沿用校园助手的模型授权。

请由可信的本机操作员在独立终端运行 `grant`，不要交给 MCP 客户端代办。例如，同时允许查询日程和沙河校区的空教室：

```bash
ubaa-cli mcp grant --agenda-read --spaces --campus 沙河
ubaa-cli mcp status
```

核对终端中的账号、工具和校区，输入“确认授权”。可以只保留 `--agenda-read` 或 `--spaces --campus 沙河`，校区可选学院路、沙河或杭州。重新授权会替换旧范围。管道输入不能批准授权。

**授权不限定某个客户端。** 同一系统账户下能启动 `ubaa-cli` 的程序都能使用已授权工具。只给客户端 `mcp serve` 的标准流（stdio）访问权，协议不能调用 `grant` 或执行命令。能以该账户运行任意 Shell 命令并控制终端的程序与本机操作员属于同一信任域，也能代答确认。

客户端可能把结果发送到外部服务。只向可信客户端开放必要的工具：

- `campus_agenda` 读取本机个人安排的时间和已有学校缓存。可按需返回课程、考试或作业名称及上课、考试地点，个人标题默认隐藏，需另加 `--include-personal-titles` 并由客户端明确请求。查询日期包含首尾两天，最多 31 天。缓存不完整或已过期时，不能据此断言没有安排。
- 调用 `campus_spaces` 并指定 `scope: "free_classrooms"`，即可使用已有登录查询授权校区的空教室。跨节候选不保证课间开放。登录过期时，请先通过 `ubaa-cli auth login` 重新登录并授权。

- `--spaces` 还允许查询该校区的场馆、图书馆座位和我的预约。`--academic`、`--loans`、`--campus-info`、`--files`、`--recordings` 分别开放学业、借阅、校园信息（含学生收入、报销款、宿舍位置与电表）、文件与录播。`--all-readonly --campus 沙河` 一次开放所有只读域，包含成绩、财务和受限文件正文，不含个人标题。
- `--agenda-write` 允许客户端直接增删改本机日程、修改完成状态和校内事项的本地显示。仅写本机日程，若已开启日程云同步则可能随后自动同步至北航云盘。客户端不能办理校内业务或访问个人记忆。

在客户端选择标准流（stdio），命令填 `ubaa-cli` 或其完整路径，参数依次填 `mcp`、`serve`。由客户端启动进程，无需配置端口、密钥或后台服务。

运行 `ubaa-cli mcp revoke` 撤销授权，不会退出学校账号。退出账号、切换账号或重新授权后，旧连接无法继续查询；新授权需要重新连接。清除账号数据会删除该账号的授权记录。撤销无法收回客户端已经收到的数据。

## 修改与脚本调用

- 学校写操作需要加 `--confirm-write`，本机日程修改需要加 `--confirm-local-write`。先用对应子命令的 `--help` 核对输入与目标。
- 操作结果未知时，先查询记录，不要自动重复提交。
- `--json` 返回结构化结果，例如 `ubaa-cli --json agenda unsynced`。脚本应同时检查退出码和返回内容里的业务结果，进程正常退出不等于提交成功。

运行 `ubaa-cli schema` 可在本机查看完整的 JSON 输出格式，无需登录或联网。

## 资料目录

命令默认使用独立的资料目录与系统安全存储，与图形界面互不共享登录状态、缓存和本机日程，退出或切换账号互不影响；如需在两端同步自建日程，可分别开启北航云盘同步。

也可以通过 `--config-dir <绝对路径>` 或环境变量 `UBAA_CONFIG_DIR` 指定独立目录（命令行参数优先）。系统安全存储里的账号材料仍属于当前系统用户，单独换目录不等于隔离系统级凭据环境。

## 平台说明

通过 SSH 使用 Linux 命令时，可以只复制匹配系统和架构的 `bundle/ubaa-cli`，保留执行权限。目标机需要 libsecret 和 GLib 运行库，不需要图形会话。访问账号时，当前系统用户必须有可用且已解锁的 Secret Service（如 GNOME 钥匙环）。远程主机不会继承本机登录状态。

随应用安装的命令会随应用一起更新、卸载。手动创建的 PATH 链接或脚本和单独复制的命令需要自行维护。

想自己从源码构建，见[参与开发](/tech/contributing)。
