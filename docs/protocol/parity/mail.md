# 校园邮箱

本文件收录北航校园邮箱（Coremail XT5/X）M0 读写实证结论与当前协议规则，覆盖连接与认证、Webmail 客户端专用密码引导、文件夹与列表检索、单封读取、标记、移回收站、存草稿及发信。公开对照规范与停止条件见[协议依据目录](../README.md#逐操作对照列)和[协议门禁](../../../AGENTS.md#协议门禁)。

> 本文不包含任何真实学号、邮箱地址、密码、Cookie、Token、邮件主题、正文、UID 或服务器原始个人响应。文中涉及客户端架构与结果模型的内容仅表述协议层当前规则，不代表对应客户端代码已完成端到端验收。

## 当前规则

### 服务器端点与路线边界

| 服务 | 地址与端口 | 传输安全 | 路线适用性 |
|---|---|---|---|
| IMAP | `imap.buaa.edu.cn:993` | 隐式 TLS（系统证书校验） | 公网直连可达；原始 TCP 协议不适用 HTTP WebVPN |
| SMTP | `smtp.buaa.edu.cn:465` | 隐式 TLS（系统证书校验） | 公网直连可达；原始 TCP 协议不适用 HTTP WebVPN |
| Webmail | `https://mail.buaa.edu.cn/` | HTTPS（系统证书校验） | 仅用于引导用户登录并管理客户端专用密码；不归入校内 SSO 网页抓取（排除出 `is_campus_webpage_url`） |

- **TLS 校验**：统一复用系统证书校验（`rustls-platform-verifier =0.7.1` + `aws-lc-rs`），IMAP 与 SMTP 共用同一 TLS 建连路径，避免双 CryptoProvider 冲突及绕过平台证书校验；严禁关闭 TLS 校验。
- **WebVPN**：IMAP/SMTP 为原始 TCP 协议，不参与 HTTP WebVPN 回退；域名登记为直连域名。受限网络下直连不可达时直接报错，不伪装或透传 WebVPN。
- **与学校 SSO 会话隔离**：邮箱使用独立的客户端专用密码，认证拒绝（如 `AUTHENTICATIONFAILED`）仅置邮箱绑定失效并引导重绑，绝不触发学校统一认证重登。

### 认证与客户端专用密码绑定

- **客户端专用密码**：IMAP/SMTP 客户端必须使用客户端专用密码，不接受、不保存也不宣称兼容邮箱主密码。默认地址优先取门户邮箱中以 `@buaa.edu.cn` 结尾的值，否则拼接 `<学号>@buaa.edu.cn`，允许用户编辑别名。
- **Webmail 2FA 与专用密码管理**：`https://mail.buaa.edu.cn/` 登录启用 2FA（OTP、短信、论客 App、图形码）。用户原生完成登录并确认进入 `origin == https://mail.buaa.edu.cn` 且路径为 `/coremail/XT/index.jsp` 后，导航至 `#setting.security.altpwd`。
  - 查询专用密码列表：`X.wmCall('!altpwd')`。
  - 新增专用密码：`X.wmCall('user:addAppPwd', { name, logintype: 'default' })`（实测进入设置页后无需再次 2FA；**服务端硬上限 6 个**；提交后若回传异常或结果不明，**不得自动再次调用**，须转为只读刷新列表并提示用户核对）。
  - 删除专用密码：`user:deleteAppPwds`（用于删除已有项以释放名额；具体请求参数结构与返回字段未在当前证据中固化，见[未覆盖边界](#未覆盖边界)）。
- **WebView 清理边界**：内嵌 WebView 仅在用户主动绑定时使用；绑定成功、取消或异常退出后立即清理 WebView Cookie 与 WebStorage。

### IMAP 能力与已实证怪癖

#### 服务端能力

- **IMAP 已支持**：`IMAP4rev1`、`UIDPLUS`、`SPECIAL-USE`（`\Drafts`、`\Sent`、`\Trash`、`\Junk`）、`ID`、`LITERAL+`、`APPENDLIMIT=20971520`（20 MiB）、`UID SEARCH CHARSET UTF-8`（千封规模邮箱中文检索正常）。
- **IMAP 不支持**：`CONDSTORE`、`QRESYNC`、`IDLE`、`MOVE`、`SORT`、`THREAD`。
- **`EXAMINE` 状态缺省**：响应中 `uid_next=None`、`highest_modseq=None`。
- **SMTP 已支持**：`SMTPUTF8`、`8BITMIME`、`PIPELINING`。

#### 关键实证怪癖与处理规则

1. **空白 `text/plain` 占位**：部分 HTML 邮件携带 0–1 字节的空白纯文本分片；须判断 `text.trim()` 非空后才采用纯文本，否则回退 HTML 正文。
2. **同连接内 `EXISTS` 与 `SUBJECT` 索引滞后**：刚完成 `APPEND`、`COPY+EXPUNGE` 或新信投递后，旧连接上的 `EXAMINE`/`SELECT` 可能仍返回旧 `EXISTS`，`SUBJECT` 搜索也可能滞后；新建连接立即可见，且 `HEADER Message-ID` 查询实时命中。
3. **`smtp_save_sent` 默认关闭**：实测 SMTP 发信不会自动向 `\Sent` 写入已发送副本。客户端不替用户修改该全局开关，改为发信被 SMTP 接受后新连 IMAP 按 `HEADER Message-ID` 查重，仅在明确 `OK` 且未命中时执行一次 `APPEND` 到 `\Sent`。
4. **`imap_limit_day`**：不逆向读取或改写该服务端限制选项；仅在空搜索/列表底部、文档和工具说明中给出轻提示。
5. **系统箱物理名**：一律通过 `LIST` 的 `SPECIAL-USE` 属性动态解析 `\Drafts`、`\Sent`、`\Trash`、`\Junk` 的物理名，不硬编码中文或英文箱名。
6. **响应状态严格校验**：针对 `UID SEARCH`、`UID STORE`、`UID EXPUNGE`、`UID COPY`、`APPEND` 等关键命令，须显式校验匹配 tag 的 `OK`/`NO`/`BAD`，区分「正常空集」与「服务端拒绝」（避免 `async-imap 0.12` 静默吞错）。
7. **无序 UID 集合**：`SEARCH` 返回集合不保证有序，分页前须显式排序。
8. **`UIDVALIDITY` 强校验**：所有读正文、下附件、标记、移回收站、回复引用均绑定 `(folder, uid_validity, uid)`；选中文件夹后若 `uid_validity` 不一致，立即失效旧缓存并提示刷新。

## 逐操作基线矩阵

以下逐操作记录严格对齐[协议依据目录](../README.md#逐操作对照列)九项对照列。本项目为校园邮箱原生标准协议（IMAP/SMTP）及 Coremail Webmail 实证，不适用学校 SSO/CAS 或 HTTP WebVPN。

### 公共规则

- **业务引导与路线**：IMAP/SMTP 无 CAS/service，直连 `imap.buaa.edu.cn:993`、`smtp.buaa.edu.cn:465`；Webmail 为 `https://mail.buaa.edu.cn/`，不经过校内 SSO。
- **并发与连接**：采用单次操作短连接模型（不使用长连接 `IDLE` 或连接池）。单次用户操作内的复合步骤（如 `EXAMINE → FETCH`、移回收站三步）在同一连接顺序执行，结束即关闭；发后查重在 SMTP 接受后新开 IMAP 连接。
- **写入底线**：任何写请求提交后若响应丢失或结果不明，严禁自动重试。
- **安全与敏感材料**：客户端专用密码仅以内存受保护值与平台安全存储隔离保存，不进入日志、诊断或错误原文；`Message-ID` 留在本机结果对象，不拼入诊断或模型错误文本。

### 连接与认证

| 操作 | 1. 业务 CAS/引导 URL 与 service | 2. 重定向与最终 URL | 3. Cookie、Session、Token 作用域 | 4. HTTP 方法与精确参数 | 5. 请求头与正文编码 | 6. 加密与签名常量 | 7. DTO 与解析字段、类型 | 8. 缓存、并发、重试 | 9. 错误、退出与产品语义 |
|---|---|---|---|---|---|---|---|---|---|
| IMAP / SMTP 连接与认证 | 不适用（无 CAS/service）；直连 `imap.buaa.edu.cn:993` 与 `smtp.buaa.edu.cn:465` | 不适用（原始 TCP 协议，无 HTTP 重定向） | 会话级 IMAP/SMTP 认证态；仅使用该账号绑定的客户端专用密码，与学校 SSO 会话严格隔离 | 不适用 HTTP；IMAP 执行隐式 TLS + `LOGIN <email> <app_pwd>`，SMTP 执行隐式 TLS + 认证（基于 `mail-send` 建连） | 不适用 HTTP；标准 IMAP/SMTP 文本协议行，隐式 TLS 传输 | 无客户端业务加密或自算签名；TLS 使用 `rustls-platform-verifier =0.7.1` + `aws-lc-rs` 系统证书校验 | 认证通过进入已认证会话；不解析或暴露服务端内部凭据对象 | 单次操作短连接，不建长连接池；认证失败不自动重试；账号切换或重绑时递增 `mail_binding_epoch` 并清零内存凭据与缓存 | `AUTHENTICATIONFAILED` 等拒绝仅置邮箱绑定失效并引导重绑，绝不触发学校统一认证退出/重登；TLS 校验失败如实报错 |
| Webmail 专用密码管理（引导页） | 引导打开 `https://mail.buaa.edu.cn/`（无校内 CAS/service，不走 SSO 抓取） | 用户原生完成登录与 2FA 后进入 `origin == https://mail.buaa.edu.cn` 且路径 `/coremail/XT/index.jsp`，再跳转 `#setting.security.altpwd` | Webmail 浏览器 Cookie 与 WebStorage 仅驻留临时内嵌 WebView；成功、取消或异常退出后立即清空 | 页面内调用 `X.wmCall('!altpwd')` 查询、`X.wmCall('user:addAppPwd', { name, logintype: 'default' })` 新增、`user:deleteAppPwds` 删除 | 由 Webmail 页面自身 JS 框架发送，客户端不伪造 HTTP 请求头或直接抓包重放 | 登录 2FA（OTP/短信/论客 App/图形码）由 Webmail 原生完成；客户端不触碰主密码 | 查询返回已有专用密码列表（含数量，硬上限 6）；新增成功后由页面回传新生成的专用密码；删除接口精确参数与响应结构待补证 | 不缓存 Webmail 会话；已满 6 个时阻断新增；`addAppPwd` 提交后若回传异常/结果不明，严禁自动重调，转为只读刷新列表并提示核对 | 主密码与 2FA 不进入客户端状态；删除或刷新失败仅提示在页面内原生核对，不影响学校账号登录态 |

### 读取操作

| 操作 | 1. 业务 CAS/引导 URL 与 service | 2. 重定向与最终 URL | 3. Cookie、Session、Token 作用域 | 4. HTTP 方法与精确参数 | 5. 请求头与正文编码 | 6. 加密与签名常量 | 7. DTO 与解析字段、类型 | 8. 缓存、并发、重试 | 9. 错误、退出与产品语义 |
|---|---|---|---|---|---|---|---|---|---|
| 文件夹列表与列表/搜索 | 不适用；直连 `imap.buaa.edu.cn:993` | 不适用（原始 TCP） | 当前操作 IMAP 短连接认证态，受账号与 `mail_binding_epoch` 校验门控 | 不适用 HTTP；IMAP 执行 `LIST` 解析 `SPECIAL-USE`；`EXAMINE <folder>` 读取 `exists`、`uid_validity`；首屏按 `exists` 倒序取最近 `page_size` 封并记录最小 `UID`；翻页使用 `UID SEARCH UID 1:<before-1>`；检索使用 `UID SEARCH CHARSET UTF-8 ...` | 不适用 HTTP；UTF-7（`utf7-imap`）文件夹名编解码，检索关键字按 `CHARSET UTF-8` 发送 | 同公共 TLS 校验，无额外签名 | 文件夹含物理名、`SPECIAL-USE` 角色（`\Drafts`/`\Sent`/`\Trash`/`\Junk`）；`EXAMINE` 返回 `uid_next=None`、`highest_modseq=None`；`SEARCH` 返回的无序 UID 集合需显式排序；列表项含 `(folder, uid_validity, uid)`、信封摘要及 `next_before_uid: Option<u32>` | 加密 KV 仅缓存文件夹列表与收件箱首屏快照（不落盘单封大正文）；同连接 `EXISTS`/`SUBJECT` 可能滞后，刷新须建新连接；短连接无连接池 | 显式校验 tag 对应的 `OK`/`NO`/`BAD`，严格区分空集与服务端拒绝；`uid_validity` 变动时失效旧缓存并提示刷新；空搜索/列表底部提示 `imap_limit_day` 限制 |
| 单封读取（UI / Agent） | 不适用；直连 `imap.buaa.edu.cn:993` | 不适用（原始 TCP） | 当前操作 IMAP 短连接认证态；UI 与 Agent 均严格校验 `uid_validity` 与 `mail_binding_epoch` | 不适用 HTTP；Agent 全程严格使用 `EXAMINE <folder>` + `BODY.PEEK[]`（不置 `\Seen`）；UI 阅读同样基于 `BODY.PEEK[]` 拉取整封后交 MIME 解析（需要标已读时显式调用标记操作）；回复引用仅补拉 `BODY.PEEK[HEADER.FIELDS (MESSAGE-ID REFERENCES REPLY-TO FROM TO CC SUBJECT)]` | 不适用 HTTP；原始 RFC 5322 / MIME 字节流交 `mail-parser` 解析，自动拉取阈值 UI 5 MiB、Agent 按需 10 MiB，硬上限 20 MiB（对应 `APPENDLIMIT=20971520`） | 同公共 TLS 校验，无额外签名 | `text_body.trim()` 非空才采用纯文本，否则回退原始 `html_body`；提取 `cid:` 内联图与附件元数据；超阈值且未放宽时仅返回信封与截断提示 | 仅在客户端内存有界 LRU（上限 20 封）缓存单封已读正文，不落盘；Agent 2048 字分块续读命中 LRU 不重复拉网；换号或解绑即清 | `UIDVALIDITY` 不匹配时失效旧引用并提示刷新；Agent 读取绝不产生隐式标已读副作用；远程图片默认由渲染层阻断 |

### 写入操作

| 操作 | 1. 业务 CAS/引导 URL 与 service | 2. 重定向与最终 URL | 3. Cookie、Session、Token 作用域 | 4. HTTP 方法与精确参数 | 5. 请求头与正文编码 | 6. 加密与签名常量 | 7. DTO 与解析字段、类型 | 8. 缓存、并发、重试 | 9. 错误、退出与产品语义 |
|---|---|---|---|---|---|---|---|---|---|
| 标记（`\Seen` / `\Flagged`） | 不适用；直连 `imap.buaa.edu.cn:993` | 不适用（原始 TCP） | 当前操作 IMAP 短连接认证态；Agent 无静默标已读权限 | 不适用 HTTP；`SELECT <folder>` 后校验 `uid_validity`，再执行 `UID STORE <uid> +FLAGS.SILENT (\Seen)` / `-FLAGS.SILENT (\Seen)`（星标对应 `\Flagged`） | 不适用 HTTP；标准 IMAP 标志参数 | 同公共 TLS 校验，无额外签名 | 显式校验匹配 tag 的 `OK`/`NO`/`BAD`，无复杂响应体；不依赖 `HIGHESTMODSEQ` | 单次操作短连接；写入不自动重试；标已读成功后失效对应 `MailInboxSnapshot` 及关联门户未读缓存 | `NO`/`BAD` 返回明确失败；`UIDVALIDITY` 变动时拒绝写入并提示刷新；不在客户端臆算门户未读总数 |
| 移至回收站 | 不适用；直连 `imap.buaa.edu.cn:993` | 不适用（原始 TCP） | 当前操作 IMAP 短连接认证态；仅 UI 允许操作（Agent 无删除/移回收站权限） | 不适用 HTTP；因服务端不支持 `MOVE`，按序三步执行：① `UID COPY <uid> <trash>`（`trash` 来自 `SPECIAL-USE \Trash`）；② 确认 `OK` 后 `UID STORE <uid> +FLAGS.SILENT (\Deleted)`；③ 确认 `OK` 后 `UID EXPUNGE <uid>`（依赖 `UIDPLUS`） | 不适用 HTTP；`trash` 物理名按 UTF-7 编解码 | 同公共 TLS 校验，无额外签名 | 任一步显式核对 tag `OK`/`NO`/`BAD`；返回三态结果 `Moved` / `FailedBeforeCopy` / `PartialOrUnknown` | 三步非原子，在同一短连接内顺序执行；任一步失败或中断立即停止，绝不自动重复 `COPY`；结束后失效原箱与回收站缓存并刷新 | 第①步明确失败视为 `FailedBeforeCopy`（未移动）；第①步已 `OK` 后任一步失败/断连归为 `PartialOrUnknown`（可能已存在副本或待清理），提示刷新核对；回收站内邮件隐藏该操作 |
| 存草稿（`APPEND`） | 不适用；直连 `imap.buaa.edu.cn:993` | 不适用（原始 TCP） | 当前操作 IMAP 短连接认证态；UI 直接保存，Agent 须经用户确认 | 不适用 HTTP；`APPEND <drafts> (\Draft \Seen) {<len>}`（`drafts` 来自 `SPECIAL-USE \Drafts`）；允许缺少收件人或主题 | 不适用 HTTP；序列化 RFC 5322 / MIME 字节流，终态大小须低于安全线（≤19 MiB，低于服务端 `APPENDLIMIT=20971520`） | 同公共 TLS 校验，无额外签名 | 返回扁平 `MailDraftSaved { folder }`，不强求服务端返回 `APPENDUID` | 单次操作短连接；`APPEND` 提交后结果不明严禁自动重试；同连接 `EXISTS` 可能滞后，刷新须新连接 | 首版草稿续编采用另存新草稿并保留原稿，不做自动覆盖删旧；明确 `NO`/`BAD` 允许用户修正后重试 |
| 发信（SMTP + 发后查重 `APPEND`） | 不适用；直连 `smtp.buaa.edu.cn:465`（发后查重/补存直连 `imap.buaa.edu.cn:993`） | 不适用（原始 TCP） | SMTP 与 IMAP 各自短连接认证态，均仅使用客户端专用密码；Agent 须经用户只读预览确认卡授权 | 不适用 HTTP；① SMTP 投递序列化后的终态 MIME（支持 `SMTPUTF8`/`8BITMIME`/`PIPELINING`）；② 因 `smtp_save_sent` 默认关闭，SMTP 接受后**新开 IMAP 连接**，执行 `UID SEARCH HEADER Message-ID "<bare_id>"`；③ 仅在明确 `OK` 且未命中时执行一次 `APPEND <sent> (\Seen)`（复用同一份 MIME） | 不适用 HTTP；终态 MIME 字节流，含唯一 `<uuid@buaa.edu.cn>` `Message-ID`；终态编码后大小 ≤19 MiB（附件建议原始体积 ≤14 MiB） | 同公共 TLS 校验，无额外签名 | 扁平结果枚举 `MailSendStatus`：`Sent`（已投递且已保存或已存在副本）、`SentWithoutSavedCopy`（已投递但 `APPEND` 明确失败）、`SentCopyUncertain`（已投递但查重/`APPEND` 结果不明）、`OutcomeUnknown`（`DATA` 已提交但最终响应丢失）；`MailSendOutcome` 仅在本地保留 `status` 与 `message_id` | SMTP 连接/认证/明确拒收前失败返回普通错误（明确未发出）；`DATA` 提交后响应丢失严格返回 `OutcomeUnknown`，严禁自动重发；查重依赖新连接规避同连接索引滞后，但仅降低重复概率、不承诺绝对零重复 | `OutcomeUnknown` 明确提示可能已发出并要求先人工核对，不记为成功遥测；发信成功后失效关联快照/门户未读缓存；无 `bcc` 字段 |

## 专项记录

### 2027-01-02 收件箱增量查询（Live Probe #1）

经当前会话明确授权，开启系统证书校验直连校园网 `imap.buaa.edu.cn:993` 执行只读探测（不含任何个人凭据或邮件正文）：

1. `LOGIN` → `OK`；
2. `EXAMINE "INBOX"` → `OK`，返回有效 `EXISTS` 与 `UIDVALIDITY`（只读打开，不改 `\Seen`）；
3. `FETCH <exists> (UID)` → `OK`，成功返回当前收件箱最高 `UID`；
4. `UID SEARCH UID <start>:<highest> UNSEEN` → `OK`，明确上界区间增量搜索被 Coremail XT5/X 正常接受；
5. `UID FETCH <uid> (UID FLAGS BODY.PEEK[HEADER.FIELDS (FROM SUBJECT DATE MESSAGE-ID)])` → `OK`，只读信头拉取与离线夹具契约一致。

离线夹具同步覆盖空箱、首次绑定及 `UIDVALIDITY` 变化静默建基线、最高 UID 未增跳过搜索、无信头空块降级，以及 `muted_senders` / 本人地址大小写不敏感过滤。

### 2026-12-27：Webmail UA 重定向、`X.wmCall` 解包形态与别名同密码实证

**环境与方法**：针对北航校园邮箱 Webmail 登录页、`#setting.security.altpwd` 页内调用以及公网直连 IMAP/SMTP（均开启系统证书校验）做只读与零发信探测实证。以下仅记录脱敏协议事实，不含任何真实学号、真实别名、专用密码或邮件内容。

1. **Webmail 移动端 UA 重定向实证**：
   - 使用移动端 UA 访问 `https://mail.buaa.edu.cn/` 时，服务端返回 `302 -> /coremail/xphone`；该旧手机版界面不兼容北航 2FA，且无客户端专用密码设置页。
   - 使用桌面浏览器 UA 访问 `https://mail.buaa.edu.cn/` 时，返回 `200 OK` 直达电脑版入口。
2. **Coremail `X.wmCall` 实证形态**：
   - `X.wmCall('!altpwd').then(t => ...)` 返回已解包的裸数组，外层无 `{"code":"S_OK"}` 信封。
   - `X.wmCall('user:addAppPwd', { name, logintype: 'default' }).then(s => s.pwd)` 返回已解包的对象（可直接读取 `s.pwd`），外层同样无 `{"code":"S_OK"}` 信封。
3. **学号与别名同一专用密码实证（零发信 SMTP 探测）**：
   - 同一把客户端专用密码下，`<学号>@buaa.edu.cn` 与 `<别名>@buaa.edu.cn` 均支持 IMAP `LOGIN OK`。
   - 零发信 SMTP 探测（不执行 `DATA`）显示，`AUTH=学号+MAIL FROM=别名`、`AUTH=别名+MAIL FROM=别名`、`AUTH=别名+MAIL FROM=学号` 三种组合均返回 `AUTH=OK / 250 / 250`。
   - 基于上述实证，新增别名时通过一次只读 IMAP `LOGIN` 校验归属（校验失败不吊销主邮箱绑定）；发信时以所选发件地址统一做 SMTP `AUTH`、`MAIL FROM` 与 `From:`。

### 2026-12-27：Coremail XT5/X M0 读写实证与边界定稿

**环境与方法**：校外公网直连测试北航校园邮箱（Coremail XT5/X）IMAP/SMTP 端口与 Webmail 专用密码管理页面，均开启系统证书校验（`rustls-platform-verifier =0.7.1` + `aws-lc-rs`）。以下仅保留脱敏协议事实与数量级性能记录。

1. **建连与发信性能（直连实测）**：
   - IMAP `imap.buaa.edu.cn:993`：TLS + `LOGIN` 约 188 ms。
   - SMTP `smtp.buaa.edu.cn:465`：建连约 151 ms，单封发信约 252 ms，支持 `SMTPUTF8`、`8BITMIME`、`PIPELINING`。
   - IMAP `UID SEARCH CHARSET UTF-8` 中文检索：千封规模邮箱耗时 54–197 ms。
2. **IMAP 能力核实**：
   - 已实证支持：`IMAP4rev1`、`UIDPLUS`、`SPECIAL-USE`（`\Drafts`、`\Sent`、`\Trash`、`\Junk`）、`ID`、`LITERAL+`、`APPENDLIMIT=20971520`（20 MiB）、`UID SEARCH CHARSET UTF-8`。
   - 已实证不支持：`CONDSTORE`/`QRESYNC`、`IDLE`、`MOVE`、`SORT`、`THREAD`。
   - `EXAMINE` 响应缺省：`uid_next=None`、`highest_modseq=None`。
3. **关键怪癖实证**：
   - **空白 `text/plain` 占位**：存在 0–1 字节纯空白 `text/plain` 分片的 HTML 邮件，须 `trim()` 判空后回退 HTML 正文。
   - **同连接索引滞后**：`APPEND`、`COPY+EXPUNGE` 或新信投递后，同连接 `EXAMINE`/`SELECT` 存在旧 `EXISTS` 缓存现象，且 `SUBJECT` 索引存在滞后；新开连接立即可见，且 `HEADER Message-ID` 实时命中。
   - **`smtp_save_sent` 默认关闭**：实测 SMTP 发信不自动写入 `\Sent`。鉴于修改用户全局服务端开关影响跨客户端行为，客户端不代改该开关，改用发后新连接按 `Message-ID` 查重并在明确未命中时单次 `APPEND`。
   - **`imap_limit_day`**：不做逆向读取或修改，仅提供轻提示。
4. **Webmail 专用密码管理实证**：
   - `https://mail.buaa.edu.cn/` 登录启用 2FA（OTP/短信/论客 App/图形码）。
   - `#setting.security.altpwd` 提供 `X.wmCall('!altpwd')` 与 `X.wmCall('user:addAppPwd', { name, logintype: 'default' })`（无需二次验证），**硬上限 6 个**；删除使用 `user:deleteAppPwds`。

### 未覆盖边界

- **增量查询**：Live Probe #1 未完成，服务端对上述明确上界查询的实际响应仍待核验。重跑需要当次会话的只读授权、可直达 `imap.buaa.edu.cn:993` 的网络，并保持系统 TLS 证书校验开启。HTTP WebVPN 不适用于原始 IMAP。

以下事项在 M0 中未做实证或明确排除，后续如需扩展必须先补证：

- **草稿覆盖与自动删旧**：未验证草稿编辑后自动删除旧草稿的可靠性与误删风险，首版明确采用另存新草稿、保留原稿。
- **`user:deleteAppPwds` 协议细节**：当前仅记录方法名，精确请求参数格式、批量行为及响应字段未做脱敏实证固化，不在客户端中猜测构造删除请求。
- **`APPENDUID` 依赖**：不依赖服务端返回 `APPENDUID` 作为存草稿或发后补存成功依据。
- **绝对零重复保存承诺**：`smtp_save_sent` 关闭时，发后新连接按 `Message-ID` 查重仅降低重复概率，不承诺在并发或极端索引异常下绝对零重复。
- **未纳入范围的功能**：长连接 `IDLE` 实时推送、`CONDSTORE`/`QRESYNC` 增量同步、永久删除/清空回收站、自定义文件夹移动、多邮箱同时在线、`bcc` 密送字段、自定义第三方 IMAP/SMTP 主机。
- **平台与路线验收缺口**：HTTP WebVPN 对原始 TCP IMAP/SMTP 不适用；各终端宿主（Android/iOS/macOS/HarmonyOS/Windows/Linux）的内嵌 WebView 引导、渲染、凭据清理及受限校园网/代理环境端到端验收尚未在 M0 完成，需在后续里程碑独立记录。
