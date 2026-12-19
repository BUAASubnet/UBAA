# ADR 0015：领域无关的校园 Agent v2 运行时与统一工具协议

日期：2026-12-14
状态：已由 [ADR 0017](0017-agent-v3-architecture.md) 取代。
取代：[ADR 0014](0014-assistant-task-and-permissions.md)
被取代：无

## 问题与证据

[ADR 0014](0014-assistant-task-and-permissions.md) 在 2026-12-14 修订后取消了 L2 自动办理，所有写操作统一改为逐笔确认。但原有任务引擎仍保留了为自动办理设计的三套机制：`Policy`（含 `Plan`、`Filter`、`Scope`）、`Read / Propose / Local` 三分派路径、以及耦合到通用层的校园业务枚举（如借阅、预约、考试、锚点、唯一槽位等）。

在架构审查与多业务场景推演中暴露出以下根因问题：

1. **通用运行时耦合具体校园业务**：新增业务或修改查询组合时，需修改通用任务策略与分派层。
2. **多业务、多回执联动受阻**：Bridge 与 Dart 存在单订单假设，后续日程无法稳定锚定同轮产生的多笔不同回执。
3. **模型侧工具协议不统一**：42 合 1 胖查询、`terms/fields` 平行数组、4 套时间格式与场景专用复习工具导致平价 BYOK 模型参数出错率高，且将展示文案或含订单号的回执摘要混回模型上下文。
4. **写入账本与跨端宿主边界不清**：Dart 仍持有独立任务策略、重复安全存储读取及重复状态机，且正式任务路径缺少工具结束后的流式正文交付。

## 决定

### 2026-12-19 修订：按模型服务统一授予只读权限

一次排期可能同时查询课表、作业、考试、个人日程和预约。逐项询问会打断同一任务，而且资料可能已出现在续聊的问答中。用户在保存服务时核对接收方和完整的只读范围，删除服务即撤销授权。更换地址须重新确认，旧配置保留连接参数和密钥，首次用于聊天前补充确认一次。

这项选择也覆盖财务、健康和文件内容。工具只应查询与问题直接相关的资料。普通问答按账号保存，切换已授权服务或续聊导入的对话时可直接发送相关历史。不希望发送旧问答时可新建对话，不希望保存问答时可使用临时对话。切换服务重新建立运行时会话，不沿用对象引用或挂起票据。单轮内账号和接收方保持不变。

个人记忆仍由账号开关单独控制，默认关闭。只有开启记忆的普通对话才传入 `memory_enabled = true`，由 Rust 注册 `recall_memory` 和 `manage_memory`。关闭记忆或使用临时对话时，模型无法调用这两个工具。只读授权不能代替任何写入确认。

### 七条核心原则

1. **规划归模型，事实与执行归程序，决定权归用户**：模型负责自然语言理解、工具选择、跨业务分析与动态调整；程序负责数据真实性、确定性计算、资格复核、防重提交与写后核对；用户决定信任哪些模型服务，并确认每笔写入。
2. **Agent 运行时脱离具体校园业务**：通用运行时只处理会话、工具、引用、步骤事件、确认、执行账本、预算、取消与恢复，不按业务名称编写流程分支。
3. **单一执行管线**：所有工具（无论底层实现位于 Rust Core 还是 Flutter 宿主）共用同一套校验、确认、记账、错误恢复与结果投影管线。
4. **清晰划分意图理解、查询筛选、业务核实与用户确认**：模型负责理解用户意图、遵守用户要求并选择合适的操作对象；查询工具严格执行当次筛选条件；业务能力负责核实真实对象、业务资格、已知冲突和操作后果；用户根据实际对象和明确后果作出最终决定；确认后任何影响用户决定的实质变化均须重新确认。运行时不维护跨查询筛选状态，也不重复推断用户意图，写工具不引入通用 `constraints` 字段。
5. **按基础能力与自然业务域设计工具**：不为单个用户场景造专用工具，优先提供职责清晰、可自由组合的查询、确定性计算、详情读取与业务办理能力，把工具接口当作面向多档次 BYOK 模型的独立 API 维护。
6. **一份真实事实，按需三向分离投影**：每一次业务查询或执行只产生一份权威事实，按需要分别投影为模型可见 JSON、用户可见卡片/回执、本机对象引用，切断展示文案与模型数据、真实业务标识的混用。
7. **目标、计划、事实与执行严格分离**：查询条件只作用于当次查询，已经确认的操作仅绑定其实际目标、参数与依赖，后续探索不得隐式覆盖或改变这些事实。

### 通用运行时：`ExecutionMode`、`RefStore` 与 `ExecutionLedger`

1. **两类动态执行模式**：由工具解析合法参数后按当次实际动作返回 `ExecutionMode::ReadOnly`（允许同批并发和任务内临时草稿，单项失败不影响其他读取）或 `ExecutionMode::Mutating`（必须串行、必经 `Ledger Check -> Prepare -> Confirm -> PossiblySent -> Submit -> Verify`）。禁止将 `Mutating` 与其他工具混在同一批执行，混批返回可恢复错误。
2. **扁平内存表 `RefStore`**：以 `ref_id -> RefRecord` 定位本机对象、已核实回执（`rcpt_*`）与通用计划草稿（`draft_*` / `item_*`），记录对象类型、`canonical_object_key`、`account_id` 与不透明 `local_payload`。当轮使用短引用，同一会话跨轮复用对象前由工具重新核实。持久化历史与回执线索只用于展示和只读复查，不能恢复可执行引用。
3. **权威写入账本 `ExecutionLedger`**：记录 `Prepared -> Declined | NotSent | PossiblySent -> Rejected | PendingApproval | Verified | Unknown`（其中 `Unknown` / `PendingApproval` 可经只读核对收敛到 `Verified` / `Rejected`）。
   - 在将一次性 `SubmitToken` 交付执行前，立即落账 `PossiblySent`；
   - 同轮去重由业务能力在 `Prepare` 阶段计算真实效果键（`canonical_object_key` + 实际生效目标/参数），不按工具名或原始 JSON 盲拦，允许同轮对不同对象或不同目标连续办理；
   - 任一操作进入 `Unknown` 立刻锁死本轮后续写入，批量清单中途遇 `Unknown` 立刻中止剩余未发项并逐项汇报；跨轮保留未核实只读线索，不将新消息当作重放许可；
   - `Declined` 与 `NotSent` 明确无副作用，不阻断其他独立步骤与同账号重认证恢复；
   - 账本严禁侵入任何校园业务资格或跨业务依赖判断。

### 统一模型侧工具协议与正交工具目录

- **全局参数约定**：统一使用北京时间绝对日期 `date` / `start_date` / `end_date`（`YYYY-MM-DD`）、时刻 `start_time` / `end_time`（`HH:MM`）、时间戳 `start` / `end`（`YYYY-MM-DDTHH:MM:SS`）、正整数分钟 `duration_minutes` 与 `min_duration_minutes`、`action`、`target_ref` / `target_refs` / `anchor_ref` / `draft_ref`、扁平 `filters`、`exclude`、`page` / `limit` / `offset`。禁止位置对齐的平行数组。
- **全局返回信封**：正交分离 `status`（`ok | declined | pending_approval | unknown | error`）与 `coverage`（`complete | partial | empty` 及 `missing_sources` / `stale` / `truncated` / `has_more` / `next_page`），无关字段省略。
- **正交工具目录**（严格对齐已有验证协议，首期不接入低频 iHome）：
  - 只读、计算与详情：`get_schedule`、`find_free_slots`、`get_academic_info`、`get_library_loans`、`get_spaces`、`get_campus_info`、`list_files`、`get_item_detail`（按引用类型分派、外部正文标注为不可信数据、支持 `offset` 续读）、`recall_memory`。
  - 办理与本机写入：`manage_agenda`（含 `ReadOnly` 的通用结构化计划草稿 `draft` 与 `Mutating` 的 `create` / `update` / `delete` / `set_completion`，取代专用复习计划工具）、`book_or_cancel_space`、`renew_library_loans`、`run_academic_action`（含 `boya_select` / `boya_drop` / `boya_signin` / `boya_signout` / `submit_evaluation` / `classroom_qr_signin`）、`submit_exercise_checkin`、`manage_files`、`manage_memory`、`run_app_action`（按宿主能力装配）。
- **流式交付与回执权威**：`TextDelta` 逐段交付正文。模型随后调用工具时，`TextReset` 只撤回过渡文字，保留步骤和回执。下一次请求带上本轮精简账本事实，办理结果以账本回执为准。

### 类型化 FRB 协议与宿主职责分工

- 强类型 FRB 事件流包含 `ToolStep | Progress | Card | Need | TextDelta | TextReset | Finished`。四类挂起请求为 `Confirm | HostInput | HostCall(Read | Prepare | Submit) | Reauth`。
- 工具提供中文动作和范围，运行时在执行前后发送同一步骤的状态与简要结果。面板默认收起，展开可逐项查看，避免重复展示只读结果卡。写入确认、执行回执、交互草稿和重认证始终留在主时间线。
- Dart 宿主不再维护独立的 Agent 任务状态机与重认证恢复策略，可按不透明 `host_resource_token` 管理单次操作所需的临时原生资源（文件句柄、照片、扫码交互、表单对象），并在任务结束或取消时统一释放。
- 在轮次启动、资料读取与交付、确认与提交三个边界核对账号代次与接收方配置。进度、步骤和正文按 `turn_id` 过滤，避免重复读取安全存储。
- 独立入口（如回放页课堂问答）保持独立隔离，不强行混入通用任务流。

## 备选与取舍

1. **不在写工具引入通用 `constraints` 字段**：模型若在理解阶段遗漏限制，写工具再填一次同类字段属于同源复述；正确职责分工是查询工具严格筛选、业务层核实资格与已知日程冲突、确认卡呈现真实对象与后果由用户最终拍板。
2. **`RefStore` 采用扁平内存表而非多对多查询关系图**：多次查询命中同一对象时各自签发短引用并共享 `canonical_object_key`，已足以避免旧版查询条件互覆盖与重叠结果误拒，避免引入新的过度设计。
3. **先不提供专用复习计划工具**：通过 `get_schedule` + `find_free_slots` + `recall_memory` + `manage_agenda(draft -> create)` 验证通用排期能力，待强模型与平价模型在隔离模拟校园实测后再决定是否需要领域无关的纯计算排期工具。

## 验证与迁移

1. 在独立分支 `refactor/agent-v2` 上按垂直贯通顺序建设通用运行时与能力层：贯通 1（作业列表 → `get_item_detail` → `manage_agenda`）、贯通 2（空闲排期 → `manage_agenda(draft)` → 多轮微调 → 批量创建）、贯通 3（多笔空间预约多回执联动 + 批量续借遇 `Unknown` 反例），随后补齐其余业务域。
2. 全部业务域就绪后一次性切换正式入口并物理删除旧 `task/`、`study/` 及双轨过渡代码，同步升级 `BRIDGE_CONTRACT_VERSION`、刷新 FRB 绑定与合同快照、更新 [助手架构文档](../architecture/assistant.md)、[Bridge 合同](../contracts/flutter-bridge.md) 与隐私政策文档。
3. 验收覆盖：运行时安全不变量单测、真实 FRB 路径确定性端到端测试、离线与真实模型在隔离模拟校园上的开放任务对照（对比冻结基线 `codex/ai-integration`），以及经维护者当次明确授权的只读真实验证。严格遵守 [AGENTS.md](../../AGENTS.md) 底线，所有测试绝不触发真实学校业务写入。
