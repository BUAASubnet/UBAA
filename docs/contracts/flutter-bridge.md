# Flutter Bridge 合同

## 概念

Flutter 与 OHOS 宿主通过 FRB 的 typed 接口调用 Rust Core facade。Bridge 投影 Core 的结果、管理不透明句柄和写入确认，不自己实现学校协议。接口、类型及字段以 [Rust Bridge API](../../crates/ubaa_flutter_bridge/src/api/) 和[已生成的 Dart 绑定](../../packages/ubaa_bindings/lib/)为准。学校请求的依据见[协议对照](../protocol/README.md)。

## 不变量

- **版本协商。** Core 导出的版本以 [`client.rs`](../../crates/ubaa_flutter_bridge/src/api/client.rs) 为准，Dart 支持的当前版本定义在 [`contract_version.dart`](../../packages/ubaa_app/lib/src/bridge/contract_version.dart)。图形宿主也接受 [`bridge_backend.dart`](../../packages/ubaa_app/lib/src/bridge/bridge_backend.dart) 明确列出的兼容版本。命令宿主在共享绑定前核对当前版本。版本不匹配时释放新建资源并停止初始化。原生库与 Dart 绑定按同一生成链交付，不能用放宽版本判断替代重新生成。Bridge 版本与缓存格式和 CLI 输出版本独立。
- **类型和隐私边界。** 宿主只使用 typed DTO 和不透明句柄，不重建路线、解析上游正文或取得 Cookie、会话、Token、签名。不把类型退化为任意 JSON；扫码、交互验证码、短期锁码和主动导出的完整诊断仅从各自专用入口交付，不进入普通 DTO、日志和遥测。诊断的分享范围见[本地诊断手册](../runbooks/local-diagnostics.md)。
- **杭州回读、异步诊断导出与扫描落盘。** Bridge v103 补充 `BridgeClient.hangzhouCgyyOrdersOnRoute` 供杭州场馆写后按原路线回读；将 `BridgeClient.exportRawDiagnostics` 改为异步以离开主隔离区线程；并新增 `cloudPrintScanToFile` 与 `cloudPrintScanPdfToFile` 直接将扫描件或合并 PDF 写入调用方文件，避免大数组跨 FFI 复制。
- **SPOC 作业显式文件名。** Bridge v102 的 `BridgeClient.prepareSpocSubmitAssignment` 显式接收原始 `name` 与本地 `path`，使无扩展名的平台缓存文件（如 OHOS 选中的文件）也按用户选定文件名校验扩展名、计算提交摘要并上传。
- **日程同步阶段查询。** Bridge v101 暴露 `BridgeClient.agendaSyncPhase` 与 `BridgeAgendaSyncPhase`，用于只读查询当前日程云盘同步的实时阶段，不暴露凭据、路径或远端响应正文。
- **杭州预约验证码。** Bridge v100 只向 Dart 返回两张供用户拖动滑块的图片及本地挑战标识。上游令牌和密钥由 Rust 保管。准备预约时校验并消费当前会话的挑战，再交给现有写入确认流程。挑战和手机号只参与本次账号会话，不进入快照、日志或诊断。
- **本机退出。** 宿主通过同步的 `end_local_session` 清空并暂停原始诊断采集。调用无需等待在途请求或取得共享账号清理票据。远端退出仍由原有注销入口处理。
- **课堂 PPT 清洗与 PDF 导出。** Bridge v97 的 `BridgeClient.prepareClassroomSlideExport` 与 `BridgeClient.exportClassroomSlidesPdf` 仅对已返回的受信任课堂 PPT 图片地址执行本地并发下载、签到/黑屏/连续重复识别与无损 PDF 打包，不暴露凭据、Cookie 或学校会话。
- **账号作用域。** Bridge v96 的 `BridgeClient.accountScope` 和 `setCampusPreference` 都返回 `BridgeAccountScope`，包含可空的学段与识别校区、校区偏好和生效校区。宿主可用 `BridgeCampusPreference` 选择自动、北京或杭州，返回值仅包含学段和校区相关枚举，不暴露原始院系名、学号或凭据。
- **扫码准备句柄。** Bridge v95 使用 `BridgeClient.prepareSigninScan` 在打开扫码界面前完成签名准备，并返回不透明的 `BridgeSigninScanPreparation`。宿主在扫码后通过 `commitSigninScan` 消费该句柄，结束时调用 `cancel` 释放材料。Core 将提交绑定到准备时的账号和路线，不向 Dart 暴露授权码、密钥或签名。准备失败不打开扫码，提交不重试。
- **日程/待办课程关联。** Bridge v94 的 `BridgeAgendaContent` 扩展可空的 `course_key` 与 `course_name` 字段，支持在创建和编辑本机日程与待办时关联本学期课程。
- **iClass 扫码签到。** Bridge v93 的 `BridgeClient.decodeQrImage` 本地解码图片，`BridgeClient.parseSigninScanQr` 返回课程安排标识和毫秒时间戳字符串，供宿主核对课程。准备与提交入口见上文 Bridge v95。Core 处理当前账号、路线、原生 OAuth 和签名。确定的业务响应返回 `BridgeSigninActionResult`，发送后无法确认时返回 `OutcomeUnknown`，由宿主提示在原路线核对。协议见 [iClass 签到对照](../protocol/parity/signin.md)。
- **i 北航原生票据。** Bridge v92 接收当前账号标识和平台安全存储提供的 32 字节密钥，由 Core 保存、恢复和清理加密票据。显式登录可凭当前撤销票据清理旧账号材料，图形与命令宿主均无需读取原生票据。
- **命令日程库打开错误。** Bridge v91 将打开阶段的本机日程错误按类型交给命令运行时，使用与本机日程执行阶段相同的错误映射。
- **阳光打卡学期次数。** Bridge v90 的概览学期次数允许为空。普通及固定路线读取在未观察到次数时返回空值，上游明确返回零次时返回 0。分类和项目仍可使用。
- **诊断归属。** Bridge v89 的共享绑定入口把现有绑定的账号名交给 Core。显式交互登录的暂存记录由宿主在接纳账号后通过 `finish_interactive_login_diagnostics` 确认。账号名和确认入口均不签发会话恢复或读写资格。

<a id="2-生命周期与并发"></a>

- **生命周期和并发。** 同组读取串行，独立组可并行。扫码准备、扫码提交和首页恢复批次的管理使用主客户端，可与已开始的读取并行。主会话恢复、登录、注销、路线切换、销毁和其他学校写入仍独占客户端，已排队的独占操作优先于后续读取。派生读组绑定账号、路线和会话代次，不提交凭据、不写学校、不竞争持久会话。普通读取可取消并释放占用。换网观察不等待业务锁。释放句柄使 intent 失效，等待中的旧结果不得进入新界面。重建必须重新打开，不能复用旧句柄或覆盖尚未收尾的初始化。
- **恢复和投影。** 只核验目标路线，单次恢复受取消和期限控制；期限约束等待和后续请求资格，不保证同步文件操作立即返回，也不因取消回滚已保存会话。读取保留实际路线和精确查询范围，本地缓存不得授予写资格。首页纯投影复用已取得结果，不能为此重读学校或刷新缓存时间；请求代次变化时撤掉旧上课动作，仅用新鲜在线结果恢复资格。独立日程、业务缓存和网络会话各自拥有生命周期，见[日程合同](agenda.md)和[缓存合同](offline-cache-and-recovery.md)。

<a id="6-写-intent"></a>

- **写意图。** 用户按该操作的确认方式授权后，宿主准备并消费绑定操作、账号、实际路线、客户端与有效期的单次 intent。取消或放弃时释放未消费的 intent，不借释放中断已开始的提交。登录、注销、会话核验、路线切换或释放会废弃旧 intent。提交时由 Core 在线复核资格与规范目标；缓存、显示文本、请求摘要和 UI 自造 ID 都不授予资格。图书馆按所选日的北京时间预约窗口限制座位与地图读取和预约，空座不是开放预约的证据。具体入口以 [Bridge 写入 API](../../crates/ubaa_flutter_bridge/src/api/write/) 和 [Core 写入 facade](../../crates/ubaa_core/src/facade/write/) 为准。
- **单次发送与读回。** 每项最终非幂等请求最多发送一次，发送后不跨路线、不自动重放。确定提交与缓存失效分别报告；回读失败不逆转已确认结果。研讨室预约收据只提供安全定位信息，本次订单列表匹配才可标记已核对；取消须用原路线的本次列表与详情共同核对同一订单。阳光打卡上传失败不发最终提交；批次保持已完成项，明确区分未发送和结果未知。重启后的最小提示仅用于只读核对，不恢复 intent 或凭据。

- **财务收入。** `BridgeFinanceIncome` 通过 `department`、`projectCode` 和 `projectName` 提供可空的部门名称、项目编号和项目名称。在线结果和离线快照使用同一种投影。

### 图书续借

- `currentLibraryLoans` 返回当前借阅。`prepareLibraryLoanRenew` 为仍可续借的唯一记录签发意图，向 Dart 返回 `loanId`、`dueDate` 和 `renewTimes`。Rust 同时保留可续借次数，提交前在确认路线上重读；记录消失、资格未知或用尽、基线变化、读取失败均不发送 POST。
- `currentLibraryLoansOnRoute` 只在原路线核对。结果未知时，宿主在本次会话拦截同一记录的新续借。日期延后或次数增加表示成功；两项都能比较且未变表示未生效。两种结论均解除拦截并关闭本次首页提示。其余情况可再次只读核对。重启后只恢复通用提示，不保存借阅标识。

## 错误语义

<a id="3-错误合同"></a>

- Core 错误码、类别、重试标志和已解析路线经 Bridge 保留，定义以 [Core 错误类型](../../crates/ubaa_core/src/error/mod.rs) 和 [Bridge 类型与映射](../../crates/ubaa_flutter_bridge/src/api/) 为准。宿主按稳定码选文案，不用原始正文，也不把解析失败归为协议变化或自行推导可重试性。未知 Core 码和普通 panic 归为安全的内部错误。
- 图书续借只展示应用为已知拒绝原因定义的固定提示。诊断只保留固定原因标记。
- 会话不足交给所需路线恢复；凭据拒绝或需人工验证交给登录界面。网络、超时与业务不可用可按返回标记刷新只读数据；权限、业务拒绝、解析失败、更新门控分别呈现。业务不可用只用于已确认的业务状态或时段。
- 句柄关闭、缺少确认、确认过期、资源冲突与普通网络失败分开处理。重新准备需要最新在线目标和用户确认。写入结果未知不得自动重试，先在原路线只读核对；发送后的 panic 也按未知结果收尾。尚未逐项明确发送边界的旧提交入口可能保守返回未知，调用方仍应禁止重发。
