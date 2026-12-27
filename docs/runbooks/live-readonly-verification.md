# 真实只读验证运行手册

本手册供需要用真实学校账号验证认证与只读协议的开发者使用，说明如何在 Direct/WebVPN 两条路线上运行 `just verify-live`、如何读懂输出，以及失败时如何记录。何时必须做真实验证见[来源对照与真实验证](../development/setup-and-commands.md#来源对照与真实验证)。

## 何时使用

- 认证、读取或写入协议变更完成确定性验收后，需要两条路线的真实只读证据。
- 排查某个功能在真实上游上的失败，例如 Cgyy 或图书馆。

真实写操作（选课、上课、预约、取消、评教、上传）不在验证白名单中，本手册不能验证写入。

## 前提

- 已按[检查选择与完成条件](../development/setup-and-commands.md#检查选择与完成条件)完成对应检查。
- 具有 [来源对照与真实验证](../development/setup-and-commands.md#来源对照与真实验证)，覆盖要运行的功能和路线。
- 在被忽略的根目录 `.env` 中设置非空的 `UBAA_TEST_USERNAME`、`UBAA_TEST_PASSWORD`（兼容旧名 `UBAA_USERNAME`、`UBAA_PASSWORD`）。凭据经 stdin 传递，不打印，也不出现在命令参数中。

运行时的分工：

- `verify-live` 校验参数白名单，安全读取凭据，经 stdin 转发给 Core-live 启动器。
- `scripts/live/core-live.sh` 管理隔离会话目录，运行 `cargo build --locked --bin core-live` 并启动二进制。
- Core-live 在一个固定 Direct 或 WebVPN 策略的 `UbaaClient` 内登录一次，串行执行客户端共用的只读 facade。stdout 每行都是安全摘要，不含 DTO、URL、Cookie、Token、验证码或个人资料。
- 显式指定 `config-dir` 时使用专用验证目录。登录准备会重建该目录内的会话和固定路线配置，不能复用日常 App 的材料目录。
- Core-live 是脚本化只读验证的联网程序；真实 App 的验收另行记录。

## 步骤

### 完整矩阵

两条真实路线分别执行，不能用 `auto` 代替：

```bash
just verify-live mode=direct
just verify-live mode=webvpn
```

`feature=all`（默认矩阵）在一个客户端内依次检查认证、用户、课表/考试/成绩、教室、SPOC、Judge、每日课程、阳光打卡、图书馆、博雅、研讨室和评教读取。

### 单项重跑

```bash
just verify-live feature=auth route=direct
just verify-live feature=auth route=webvpn
just verify-live feature=cgyy route=direct
just verify-live feature=cgyy route=webvpn
```

缩小范围的运行不等于完整验收。

### 导出诊断

在 macOS 或 Linux 上，按已授权的功能和路线添加 `diagnostics=<路径>`：

```bash
just verify-live feature=spoc_classroom route=direct diagnostics=.ubaa_local/spoc-classroom/direct.json
```

相对路径以仓库根目录为准，也可以使用仓库内的绝对路径。文件只放在 `.ubaa_local/<任务>/` 下，不能包含 `..` 或经过符号链接。工具按 `0700` 创建缺少的目录，已有目录也须为 `0700`。每次运行使用新文件名：工具以 `0600` 创建文件，不覆盖已有文件。

指定参数后，Core-live 在登录前启用维护者本机原文采集，正常收尾时写入已经核验账号归属的记录。文件标记为 `redacted=false`、`redaction_scope="none_local_maintainer"`，保留请求地址及传输收到的响应地址、头和正文。响应正文按 UTF-8 或 Base64 保存，流式下载仍由文件交付路径处理。stdout 继续只输出安全摘要。省略参数时不采集，也不写诊断文件。

原文文件只在维护者本机使用，可能包含个人资料、Cookie、Token 或签名地址。不要提交、分享或附在 issue 中，用完即删。验证报告只摘录已核对的状态、类型等非敏感事实。客户端的[完整诊断](local-diagnostics.md#完整诊断)使用默认遮蔽模式。

### 财务

`feature=finance` 使用固定为 Direct 或 WebVPN 的 `UbaaClient`：

- 与其他功能共用客户端登录按钮的 `prepare_quiet_login_for → submit_quiet_login → continue_interactive_login`，随后调用 `finance_incomes`。
- 输出 `auth/prepare`、`auth/login`、`auth/status` 和 `finance/incomes` 的安全摘要；认证失败时把依赖读取标记为 `BLOCKED`。
- 财务账号需要查询系统权限。使用其他获授权账号时，通过本机密钥管理工具只向这次验证进程注入对应账号和密码；进程环境优先于 `.env`。

### SPOC 课堂直录播

课堂验证不在 `all` 矩阵中。每次运行前，须取得维护者对本次功能和指定路线的授权；Direct 和 WebVPN 分别授权、分别运行。媒体探测在两条路线上都请求原媒体站点，不经学校 WebVPN，授权需包含这项直连读取。

```bash
just verify-live feature=spoc_classroom route=direct
just verify-live feature=spoc_classroom route=webvpn
```

验证器只调用只读 facade，不打开播放页，不发送签到、播放进度或点击记录。此功能不启用 `RUST_LOG` 诊断输出，摘要也不包含课程名、标识、URL、个人资料或凭据。

| 操作 | 摘要字段和判断规则 |
|---|---|
| `courses` | `count` 是 SPOC 课程总数。没有课程时，后续操作标记 `NOT_APPLICABLE`，原因是 `no_courses`。 |
| `catalog` | `attempted_count` 最多为 12，按课程列表顺序取样。`count` 是成功取得目录的课程数，至少一门成功即 `PASS`，目录可以为空。`error_counts` 按稳定错误码计数，格式为 `代码:数量`，用逗号分隔；无错误时为 `none`。未开通课程对应 `business_unavailable`，教师等不支持的身份对应 `unsupported`。 |
| `catalog` 诊断 | `error_reasons` 按 `阶段.原因:数量` 汇总有诊断的失败。`other_status_values` 按 `sub_status/playback_status:数量` 汇总计入 `other_count` 的节次。两项均按键排序，用逗号分隔，无记录时为 `none`。状态数值直接输出，字符串仅保留 1–8 个 ASCII 字母或数字，其余值和缺失值记为 `invalid`。 |
| `catalog` 节次 | `session_count` 为节次总数。`live_count`、`replay_count`、`no_replay_count`、`upcoming_count`、`tencent_meeting_count`、`other_count` 分别计数。腾讯会议节次只计入腾讯会议类别，不作为直播或回放媒体样本。 |
| `catalog` 同名组 | `duplicate_name_groups` 只统计样本内同名且有多个不同 SPOC 课程标识的组。各组不同课堂标识数都等于该组不同 SPOC 课程标识数时，`distinct_mapping_matches=true`；任何一组少映射或映射重合时为 `false`。没有这样的组时为 `true`。 |
| `replay_session` | 选择开始时间最近的回放。`count` 是轨道数；`has_teacher`、`has_slides`、`has_nonzero_offset` 分别表示教师路、PPT 路、任意轨道是否有非零时间偏移。没有回放时原操作及附加材料标记 `NOT_APPLICABLE`，原因是 `no_replay_session`。 |
| `transcript` / `summary` / `slides` | 使用该回放教师路的资源标识。转写和 PPT 的 `count` 分别为分段数和张数；总结输出 `has_summary`、`keyword_count`、`qa_count`、`chapter_count`。上游给出空结果时仍为 `PASS`，相应计数为零。没有教师路资源标识时标记 `NOT_APPLICABLE`，原因是 `no_teacher_guid`。 |
| `live_session` | 选择开始时间最近的直播。`has_teacher`、`has_student` 表示教师路、学生路是否存在。没有直播时标记 `NOT_APPLICABLE`，原因是 `no_live_session`。 |
| `media_probe` | 信息项，不改变退出结果。输出 `http_proxy_env`；有回放教师 MP4 时输出 `replay_http_status` 和 `replay_is_partial`；有直播 m3u8 时优先探测教师路，否则探测学生路，输出 `live_http_status` 和 `live_starts_extm3u`。传输失败用 `replay_probe_error` 或 `live_probe_error` 记录稳定错误码。`PASS` 表示已尝试探测，HTTP 非 206、清单前缀不符或请求失败均可单独从字段判读。没有可探测的地址时标记 `NOT_APPLICABLE`，原因是 `no_media_source`。 |

媒体探测使用单独的 HTTP 客户端，保留原媒体站点与路径，不跟随重定向。请求不带 Cookie、Authorization 或 Referer，也不发送原地址中可能授权播放的查询串。MP4 使用 `Range: bytes=0-1`，只读取响应头；m3u8 使用普通 GET，最多读取正文前 7 字节判断是否以 `#EXTM3U` 开头。匿名探测不能判断带原签名的媒体是否可播放。`http_proxy_env` 仅表示检测到非空 `HTTP_PROXY` 或 `HTTPS_PROXY`（含小写），不表明是否命中代理；本机系统代理也可能参与连接。

登录失败时，八个课堂操作均标记 `BLOCKED`，原因是 `authentication_failed`。课程请求失败或样本的目录请求全部失败时阻塞依赖项；回放请求失败只阻塞附加材料，已有直播样本仍继续读取。

### Cgyy 窄范围日志

需要排查 Cgyy 时，可以临时打开窄范围日志写入 stderr：

```bash
RUST_LOG='ubaa::cgyy=debug' just verify-live feature=cgyy route=direct
RUST_LOG='ubaa::cgyy=debug' just verify-live feature=cgyy route=webvpn
```

诊断字段按[日志与诊断脱敏](../development/engineering-and-testing.md#日志与诊断脱敏)处理，不直接共享原始 stderr。WebVPN 的每个 Cgyy 操作都必须使用 facade 解析出的 WebVPN runtime，不能回退 Direct。

## 验证

### 读懂摘要

每行摘要的格式：

```text
route=<direct|webvpn> feature=<name> operation=<name> status=<PASS|FAIL|BLOCKED|NOT_APPLICABLE> [error=<stable-code>] [count=<n>] [reason=<code>] [mapping=embedded_login_state] [source=<upstream|static_fallback>] [global_page_count=<n>] [course_count=<n>] [raw_anchor_count=<n>] [filtered_unique_count=<n>]
```

状态规则：

- 依赖数据缺失输出 `NOT_APPLICABLE`，依赖请求失败输出 `BLOCKED`，独立操作继续执行。
- 任何 `FAIL` 或 `BLOCKED` 都使该路线以非零退出。
- 每条路线只创建并复用一个固定策略的 `UbaaClient`；登录前的 `auth/prepare` 必须与 `auth/login` 成对出现。
- 认证失败时，当前功能所需的全部操作都输出 `BLOCKED(reason=authentication_failed)`，使矩阵完整、可审计。
- 图片验证码复用客户端 Core 的本地识别和最多三轮自动处理。耗尽时输出 `auth/login FAIL error=captcha_required`，依赖读取标记为 `BLOCKED`，进程非零退出。工具不等待人工输入，也不输出或保存验证码。
- 未支持的验证类型仍按 Core 错误失败，服务异常不在验证器中额外重试。固定路线不进行 Auto 探测，也不登录另一条路线。
- 希冀等功能的聚合只读接口用于协议验收；Flutter 的渐进调度、缓存保存及首屏耗时需要在应用端另行验证。

### 记录结果

只把摘要字段及日期、候选提交和退出码记入[状态页](../project/status.md)，不保存 stderr 或上游正文，也不把原始输出、会话文件、Cookie、验证材料或完整资料字段附到 issue 或提交中。

## 故障处理

失败按以下格式逐操作记录：

```text
date=<YYYY-MM-DD> commit=<client-commit>
command=just verify-live mode=<direct|webvpn>
route=<direct|webvpn> feature=<name> operation=<name>
status=<PASS|FAIL|BLOCKED|NOT_APPLICABLE> error=<stable-code-or-none>
count=<safe-count-or-none> reason=<dependency-code-or-none> exit_code=<n>
```

- `upstream_changed`、`upstream_unavailable`、交互式认证页面、账号不适用和网络阻塞都逐操作记录，并写明可重复的日期与路线重跑条件。
- 不以认证成功、站点数量或 Mock 通过推断其他操作成功，也不为真实账号调用任何写入口。
- 授权或网络条件不足时，如实登记未运行或失败及重跑条件，双路线要求保持。

### 图书馆营业时间

图书馆分区详情依赖上游营业窗口：每日 08:30–23:00（`Asia/Shanghai`）。

- `libbook/area_detail` 的实时验收在该窗口内执行。
- 窗口外出现 HTTP 200、业务 `code=500` 且缺少 `data` 时，保留安全摘要，只记录为“非营业时间待复测”，不据此判定协议变化或放宽解析器。
- 非营业时间样本还要记录开放时间和时区，并在窗口内用同一条 Direct/WebVPN 命令重跑；重跑前不修改 `Space/map` 的 URL、参数或错误映射。

## auto 的确定性验证

`auto` 只在 Core/Mock 路由测试中验证网络探测、解析和 WebVPN-only 会话。`verify-live` 与 `core-live` 都拒绝 `auto`，不执行真实登录矩阵。
