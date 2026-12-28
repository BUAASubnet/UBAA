# 内置助手：从提问到执行回执

校园 Agent v3 由模型规划，程序提供事实并执行，用户决定资料授权和每笔写入。设计取舍见 [ADR 0017](../adr/0017-agent-v3-architecture.md)，跨端类型见 [Flutter Bridge 合同](../contracts/flutter-bridge.md#校园助手)。

## 一轮请求经过哪些模块

1. Flutter 的 `AgentTurnRunner` 通过 [BridgeAgentSession](../../crates/ubaa_flutter_bridge/src/api/ai/agent/session.rs) 启动对话。会话绑定账号、认证代次、模型接收方、历史库与个人记忆。
2. [通用运行时](../../crates/ubaa_ai/src/agent/runtime/) 用 Rig 驱动模型循环，管理上下文、模型请求和工具预算、票据、取消及重认证。用户勾选草稿后，`CommitDraft` 直接调用日程工具，不请求模型。
3. [校园工具](../../crates/ubaa_ai/src/agent/tools/) 解析参数并管理候选和确认。[共享后端](../../crates/ubaa_tools/src/backend/) 通过 Core facade 和 `AgendaStore` 读写数据。[UiHost](../../packages/ubaa_app/lib/src/services/agent/ui_host.dart) 采集表单、扫码结果和照片，执行页面操作。
4. [模型协议](../../crates/ubaa_ai/src/agent/protocol/) 将同一份事实按需分成三份：`model_view` 是经出站检查后的模型视图（仅阻断内部协议字段、学校登录凭据和当前模型服务 `api_key`，不对正常文本做启发式审查），`ui_cards` 承载只读结果、草稿和回执，`local_refs` 在本机保存对象身份。卡片文案、订单号和宿主资源句柄不拼进模型消息。

运行时在执行工具前后发送 `AgentEvent::ToolStep`。Flutter 按 `turnId` 和 `stepId` 更新同一步骤，并行调用分别记录。[工具面板](../../packages/ubaa_app/lib/src/ui/features/assistant/tool_steps.dart)默认收起，执行中显示当前动作，结束后收成一行。展开可逐条查看中文标题、查询范围、状态和简要结果或错误。写入确认、回执、日程草稿和重认证提示始终在主时间线单独显示。

`AgentTurnInput` 区分三种意图。`UserMessage` 接收文字和图片，`ImportNotice` 把通知正文当作不可信资料，`CommitDraft` 只接受草稿与勾选项引用。图片限 JPEG 或 PNG，每轮最多 4 张，单张最多 4 MiB，合计最多 10 MiB。原图只用于本轮请求，不作为历史消息恢复。

### 模型连接、预算和输出

Provider 支持 OpenAI Chat Completions、OpenAI Responses、Anthropic Messages 和 Gemini。配置主表单仅需填写地址、API 密钥和模型（名称可选），自动探测按 URL 线索直达或按 `OpenAI Responses → OpenAI Chat → Anthropic → Gemini` 优先定型（要求文本与算术工具均通过），并并发验证流式、视觉与思考能力。`Supported`、`Unsupported`、`Unknown` 区分已支持、明确不支持和证据不足。未观测到思考内容不能推断模型不支持思考。

原生联网搜索（Responses `web_search`、Anthropic `web_search`、Gemini `googleSearch`、DeepSeek `/v1/tools/search`）命中支持通道时默认开启，并可通过聊天输入栏按轮关闭而不重建会话；中转或模型拒绝原生搜索参数时静默降级去掉搜索并记住状态。

[上下文压缩](../../crates/ubaa_ai/src/agent/runtime/budget.rs)采用被动降级策略：模型返回 `ContextLimit` 时，先折叠较早的工具正文并保留引用，再成对移除旧问答，仍超限则折叠最新工具正文，最后返回 `ContextLimit`。实际用量取服务回报；单轮工具调用轮次设硬上限熔断。

[出站守卫](../../crates/ubaa_ai/src/privacy.rs)仅检查当前配置的模型服务 `api_key` 不得泄漏进请求正文或模型列表，不对用户输入和外部正文做启发式内容审查。

`TextDelta` 追加正文。同一响应开始调用工具时，`TextReset` 撤回过渡正文，保留步骤和回执。`ReasoningDelta` 单独展示服务返回的思考片段，每轮跨请求合计最多 16,000 个字符，不写入历史。日程、成绩、借阅、场地和录播等只读卡片在实时和历史界面共用展示数据。录播跳转使用本机课节标识与证据时间点，模型不接收播放地址或资源凭据。

## 校园能力和执行条件

[工具注册入口](../../crates/ubaa_ai/src/agent/tools/mod.rs) 按校区、学段和宿主能力装配，并在已绑定校园邮箱时每轮动态注册 `mail_list` 与 `mail_compose`。研究生账号不注册阳光打卡，博雅查询会提示学段不适用。首期不接入 iHome。

| 工具 | 用途 |
|---|---|
| `get_schedule` | 按日期、来源和状态查课表、考试、作业、日程和预约 |
| `find_free_slots` | 按校区读取适用的占用来源，计算空档和时段冲突 |
| `get_academic_info` | 查课程、成绩、学分、博雅、评教和课程资料 |
| `get_library_loans` | 查在借图书、应还日和续借条件 |
| `ask_user` | 关键条件缺失时单独询问，提供一至三个选项，可允许自填或跳过。不能替代写入确认 |
| `get_spaces` | 查空教室、京杭场馆、图书馆座位和已有预约 |
| `campus_info` | 查个人概况、校园卡、网络、未读邮件数、打卡进度、学生收入与报销款、体测、宿舍与电表、校园指南和应用状态 |
| `list_files` | 列出云盘、云打印和教学文件 |
| `mail_list` | 已绑定校园邮箱时按轮注册；按 UID 降序分页查询和服务端检索邮件摘要，返回带 `mail_binding_epoch` 的短引用 |
| `mail_compose` | 已绑定校园邮箱时按轮注册；发信、回复或存草稿，走只读确认卡与「去写信页修改」，不提供删除或标已读 |
| `get_item_detail` | 按 `target_ref` 的类型选择详情读取器，读取过往对话、作业要求、预约详情、校园邮件正文与附件引用，或支持的文件正文；用 `offset` 续读 |
| `recall_memory` | 按中文相关性排序和分页检索个人记忆 |
| `search_conversations` | 检索当前会话以外的过往对话（支持关键词、最近天数和分页），可配合 `get_item_detail` 阅读全文 |
| `read_recording` | 从 SPOC 课程引用列出录播，用单课节引用读取摘要、章节、问答或按关键词查字幕 |
| `manage_agenda` | 预览草稿、创建、修改、删除自建事项或更改待办完成状态 |
| `book_or_cancel_space` | 预约或取消场馆、研讨室或座位 |
| `renew_library_loans` | 续借单本或多本图书 |
| `run_academic_action` | 博雅选退课、签到签退、提交评教和课堂扫码签到 |
| `submit_exercise_checkin` | 提交阳光打卡 |
| `manage_files` | 管理云盘目录、文件和分享、删除打印任务或扫描件。需要选取或提交文件时指引用户打开对应业务页 |
| `manage_memory` | 静默保存、更新或删除个人记忆（无需确认弹窗，通过工具步骤提示） |
| `run_app_action` | 宿主启用后可打开页面、修改允许的设置、导出 ICS 或打开直播与回放 |
| `fetch_url` | 双通道只读抓取 HTTP/HTTPS 网页（`encoding_rs` + `dom_smoothie` + `htmd`）与文本 PDF（`lopdf`）；`*.buaa.edu.cn` 经 `ubaa_core` 只读 facade 复用校园登录态与 Direct/WebVPN 软路由（跳出校域切断 Cookie），其他公网链接走独立无 Cookie 客户端与 SSRF 拦截 |
| `web_search` | 当配置为 DeepSeek 端点且本轮开启联网时，复用同一 API Key 调用 `/v1/tools/search` 检索公开网页 |

工具按北京时间使用绝对日期、时刻和时间戳，时长以分钟表示。查询条件只作用于当次调用。返回的 `status` 表示调用结果，`coverage` 表示资料是否完整、部分缺失或为空，并按需标明缺失来源、过期、截断和分页信息。调用成功但缺少占用来源时，不能据此断言某段时间空闲。

`campus_info` 用 `scope=dormitory` 仅查宿舍位置，用 `scope=electricity` 查宿舍电表（剩余电量、单价与预估电费）。用 `scope=finance` 查学生收入，用 `scope=reimbursements` 查报销款。`query` 按关键词筛选，`page` 和 `limit` 只控制明细分页。`summary` 按整数分汇总全部匹配记录，金额以元为单位，保留两位小数。助手直接引用汇总，分别说明应发、扣税和实发金额。报销只合计成功且金额已知的记录，不与收入相加。金额缺失时说明未计入的笔数。财务记录不代表银行实际到账。

### 校园邮箱接入

- **动态按轮注册**：`BridgeAgentSession::drive_with_options` 每轮检查 `UbaaClient::has_mail_credential()`，动态决定是否注册 `mail_list` 与 `mail_compose`。用户在当前对话跳去绑定或解绑邮箱后，下一轮即生效。
- **只读链路**：`mail_list` 返回信封摘要（外部文本如主题和发件人名裹 `UntrustedContent`）、UID 降序游标 `next_before_uid` 与绑定 `mail_binding_epoch` 的引用，并在说明中提示受服务器 `imap_limit_day` 同步天数范围限制。`item_detail` 的邮件分支（`LocalObject::Mail`）全程严格使用 `EXAMINE` + `BODY.PEEK[]`，不触发隐式已读，并复用 2048 字分块续读（超过 10 MiB 时提示前往邮箱页按需加载）；非内联附件通过内部强类型 `FileSource::MailAttachment` 挂到 `attachment_files`，直接对接 `files_read` 和 `files_deliver`，不扩改 `FilesScope`。
- **写入确认流与权限边界**：`mail_compose`（`mode: "send" | "draft"`）走 `ExecutionMode::Mutating` + `AgentNeed::Confirm` 只读预览确认卡，展示发件人、收件人、抄送、主题、正文、附件及不可撤回提示，提供确认、取消与「去写信页修改」。点击「去写信页修改」时取消本次确认并携带草稿参数打开 `MailComposePage`，避免扩展内联确认编辑协议。助手不提供删除邮件、移至回收站或静默标已读工具。
- **页面跳转**：应用操作 `open_page("mail")` 已在 `app.rs` 的 `PAGES` 与宿主动作中登记，可直接打开校园邮箱页。

### 动作、引用和权限

保存模型服务即授予该服务当前账号的统一只读权限，删除即撤销。新建或更换地址（由 `sameAiEndpoint` 判断）时，用户核对地址和资料范围，确认后才保存。未明确确认授权的服务不能用于聊天。[AssistantChat.connect](../../packages/ubaa_app/lib/src/services/assistant_chat.dart) 在建立会话前核对 `consentConfirmed`。

工具解析实际动作后决定 `ExecutionMode`。同批 `ReadOnly` 可并发，单项失败不影响其他读取。`Mutating` 须单独串行执行，混批会返回可修正的错误。一次写调用可包含多项，运行时逐项记账。

[`RefStore`](../../crates/ubaa_ai/src/agent/runtime/refs.rs) 是按 `ref_id` 查找的扁平内存表。记录绑定 `account_id`、对象类型和本机数据 `local_payload`，不同查询用 `canonical_object_key` 识别同一对象。引用分三层：

1. 当轮短引用指向真实对象、已核实回执或草稿及其条目。
2. 同一会话跨轮引用对象时，工具重新核实原对象，不能按列表位置替换目标。
3. 持久化历史只保留展示和只读复查所需的线索，不能据此恢复短引用或提交票据。

模型按提示只查询与问题直接相关的资料，包括必要的财务、健康或文件内容。外部正文与记忆、历史摘录用 `UntrustedContent` 标注，不能授予操作权限。工具结果仅阻断内部协议字段和敏感凭据键，不隐藏正常链接、路径或提取码。聊天 Markdown 不自动加载外部图片，用户点击 `http/https` 链接时直接交给系统浏览器打开（无法拉起时降级复制链接）。

### 本人委托与实际执行

学校办理、日程修改、导出 ICS、云盘分享或删除等外部/高影响写入均须逐次确认（个人记忆的本机增删改改为静默执行）。工具准备真实对象和参数，提供效果键用于同轮防重，向用户展示目标、冲突与后果。批量操作可一次确认整份清单。`WriteLog` 逐项记录写入结果，不判断业务资格。

- 用户拒绝记为 `Declined`，提交前复核失败或上游明确拒绝记为 `Failed`。
- 提交时先记为 `Uncertain`，核实成功后改为 `Succeeded`。仍在审批、提交中断或无法核实结果时保留 `Uncertain`。
- 批量中途出现 `Uncertain` 时停止剩余项，拒绝同轮重复操作，保留已完成回执和未核实线索。后续按原对象和路线只读核对，不自动重试。多笔已核实预约可分别用回执引用作为 `anchor_ref` 创建提醒。

### 事实与提交前复核

成绩页、课程聚合、成绩监测和助手共用镜像类型 `Grade`。本科成绩先按查询条件筛选，再汇总，最后分页。研究生沿用学校给出的统计范围。博雅课程和修读进度来自 `BykcCourseCatalogPage` / `BykcChosenCourse`，借阅来自 `LibraryLoan`，作业文件的名称和标识来自 `SpocAssignments`。文件选择、单次访问授权和打开文件留在宿主。

共享后端按请求的校区、日期和楼馆读取必要的日表，再按时间、时长和关键字筛选并排序。界面和工具都从记录读取场地标识、节次和订单状态。写入还需要本次在线读取附带的独立操作资格。

日程按左闭右开区间判断冲突，前一项结束时后一项可以开始。确认清单同时列出已有日程和同批事项的冲突。日程提交前在本地重新读取原事项，比对基线版本、内容和冲突，只排除本批已核实且内容未变的记录。远端写入提交时直接沿用已固定的路线与准备阶段生成的载荷，不再重复执行在线预准备，由服务端校验实际资格与冲突。提交后按订单和时段核对，待审核与已经生效分别记录。没有订单号时，只有唯一匹配的订单才能继续核对。

### 从空档到日程

复习排期没有专用工具。模型结合 `get_schedule` 和 `find_free_slots` 返回的事实分配各科时长，用 `manage_agenda(action="draft")` 检查冲突并展示可勾选的草稿。草稿只在内存中，`draft_ref` 指整份草稿，`item_ref` 指其中一项。用户说“第一项推迟半小时”时可用 `overrides` 调整。`create` 可以引用草稿和选中项，确认清单后逐项写入并回读核实。

## 宿主和会话隔离

[AgentTurnRunner](../../packages/ubaa_app/lib/src/services/agent/runner.dart) 在三个边界复核账号代次和接收方配置：启动轮次、资料读取与交付、确认与提交。`CampusBackend` 负责读取资料、准备写入和提交操作。`AgentBinding` 绑定账号、接收方、认证代次和共享账号守卫。普通进度、步骤与正文事件只检查轮次归属。`UiHost` 只采集原生表单和执行界面动作。助手已移除寄生子应用，不再另建业务页面或会话。原生表单提交即确认，Rust 按本轮票据接收参数并复核目标。新问题打断等待时，旧票据失效，已经执行的操作不撤销。同账号重认证由 Rust 会话接手续办判断。

获取模型列表、测试连接与单页 PPT 识别独立于聊天授权，向模型发送 PPT 图片须逐页确认。桌面 MCP 独立于聊天授权，与 CLI 共用[全部读写操作](../design/app-command-mode.md#桌面-mcp-方案-a)。

## 对话和个人记忆

- **历史与跨会话检索**：问答和办理状态按账号明文保存在本机 SQLite（目录权限 `0700`、文件权限 `0600`，`user_version=3`）。新建与打开时启用版本校验与迁移策略，损坏或缺少关键表结构时按安全备份并重建处理，避免升级卡死；非本账号或未知外部数据库仍拒绝写入。同账号可切换已授权服务直接续聊。保存时核对账号与修订号，更新关联服务。切换服务重建会话，不复用 `RefStore` 或挂起票据。模型可通过 `search_conversations` + `get_item_detail` 按需检索当前会话以外的过往对话。
- **个人记忆**：扁平无分类（单正文 `content` + `updated`），按账号明文保存在同一 SQLite 库中，不设独立开关与加密，不设条数/字数硬上限。每轮在请求 `preamble` 动态注入约 2000 字符以内的近期记忆窗口（不写入对话历史），其余由模型通过 `recall_memory` 按中文相关性分页检索；`manage_memory` 静默增删改并通过 `ToolStep` 和 `DataScope::Memory` 同步界面。用户可随时在“个人记忆”页查看、搜索、增改、删除或清空。

## 首页建议

首页比较同一账号两次加载完成的待办，提示近期新增任务或截止时间变化，也可结合下一节课生成草稿。离线恢复不算新增。生成建议不请求模型。
