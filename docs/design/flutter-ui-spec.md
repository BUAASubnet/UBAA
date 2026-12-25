# Flutter UI 规格

本文供修改共享界面（`packages/ubaa_app/lib/src/ui/`）的开发者使用，说明导航、页面状态、写入口和无障碍规则。首页预览与磁贴见[首页规格](home-layout.md)，浅深色角色见[配色规格](color-system.md)。

本规格只描述用户可见状态。上游 URL、Cookie、令牌和原始响应不进入页面模型；页面直接消费 `packages/ubaa_app` 内的 mirrored/领域模型，并通过原生 `ValueListenable<T>` / `ValueListenableBuilder` 局部订阅状态。

## 导航与响应式布局

| 入口 | 当前行为 |
|---|---|
| 启动 | 根据本地账号与密钥状态进入登录或首页；`open_account` 同步预填 `BootstrapSnapshot`，冷启动 0 帧骨架；存储受限安全回退登录页。 |
| 登录 | 同一表单适配窄宽窗口，保留密码显隐与验证码；不暴露任何路线切换开关。 |
| 主导航 | 首页、学习、日程、校园、我的；窄屏底部导航，宽屏侧栏，设置位于“我的”或侧栏底部。 |
| 领域页 | 领域列表、详情和预约步骤保持可返回；按宽度调整表格、卡片与详情排列。 |
| 设置与资料 | 设置内管理外观、缓存、应用服务与诊断（仅在“诊断与排障”最底部提供“重置网络连接与路由状态”单按钮）；侧栏或对应入口打开资料与关于页。 |

导航分组和功能归属见[功能界面登记表](../../packages/ubaa_app/lib/src/ui/shared/feature_catalog.dart)。

## 零路线 UI 约束

- 主界面、登录页、顶栏、日程页与设置页不展示日常路线开关、路线标签、路线图标或 `routePolicy` / `resolvedRoute` 过滤逻辑；生产 App 全线运行纯 `Auto` 软路由。
- 仅在 `ProfileView`（设置 → 诊断与排障最底部）保留单按钮“重置网络连接与路由状态”，调用 `session.resetNetworkRouting()` 清空 15 分钟内存 `DomainRoutes`、重置传输连接池并重新探测校园网关。
- 删除 `WriteReadbackNotice` 及所有首页/主壳待核对横幅。

## 学习页与课程主页

学习页顶部保留课表、作业、考试、成绩四个快捷入口。下方依次是本学期课程、学业和按来源浏览。课程单列显示；有后续排课的在前，已结课的其次，各组按每周第一次排课的星期、节次排序。未关联课表的排在最后，按名称排序。

课程主页用课程名作标题，默认打开“作业”，另有“课堂”“课件”“信息”三个页签。待交作业按来源分组，已截止未交和已提交的组默认收起。课堂和课件按教学班分别读取，只有一个可用教学班时直接显示内容。“信息”列出各段排课，保留周次或教师不同的安排，并提供希冀关联开关。

学习页首次读取显示占位。局部或单门课程刷新失败时保留已读内容（Core 子作用域合并），**不在课程中心、首页或日程顶部展示常驻的“未加载完整”内联重试横幅**；局部缺损（如单课超时或 `failed_subscopes`）统一下沉至课程/来源状态二级详情面板或 `UiSyncStatus.onShowDetails` 气泡。课表和作业的原页面只用已加载的关联提供课程入口，不为显示链接启动课程读取。课程中心打开原作业详情后，返回到打开详情的页面。

## 外观与设备偏好

主题可选 system、light、dark，由 [ThemePreferenceStore](../../packages/ubaa_app/lib/src/platform/infrastructure/place_preferences.dart) 通过 PreferenceValues 保存设备偏好，外观模式使用 `flutter.ubaa.preferences.theme`。主题色使用 `flutter.ubaa.preferences.accent`，通过 `readAccent` 和 `writeAccent` 读取、保存。Host 在启动时恢复，读取失败或值无效时跟随系统；迟到的恢复结果不能覆盖本次新选择。主题不随退出或清除账号删除。普通偏好写失败不打断本次选择，因此无法保证失败后的下次启动仍恢复同一主题。账号凭据继续使用独立安全存储。

## 照片与拍照

阳光表单提供照片选择、预览、元信息与清除，拍照入口由当前平台能力决定。照片由系统插件或桌面文件选择器取得，平台层先做 10 MiB 上限和可解码校验，只向 Host 交付内存字节、合法展示名与 MIME。选择与拍照共享等待、取消保原图、失败反馈、退出释放和迟到保护；插件遗失结果只清理，不自动附回新账号。当前实现见[平台照片适配](../../packages/ubaa_app/lib/src/platform/media.dart)。

合成相机原生 UI 测试不代表真实设备拍照通过。

## 课堂视频播放

课堂入口通过宿主注入的 `VideoPlaybackCapability` 播放 HTTPS 视频，不附加请求头或学校会话凭据。`open` 初始化暂停的播放器，可接收起播位置；视图从 `state` 读取播放和缓冲状态。`buffered` 表示缓冲到的时间点，未取得画幅时 `aspectRatio` 为空。页面退出或切换视频时释放旧播放器；异步打开后若页面已退出，也要释放返回的播放器。

官方五平台使用 media_kit，HarmonyOS 使用 `video_player` 的 AVPlayer 实现。界面按能力公布的 HLS 支持与倍速档位展示入口。应用内播放不可用时可用 `openExternal` 将原地址交给系统外部应用，失败时展示稳定中文提示。

## 功能状态与 `UiSyncStatus`

每张卡片和详情页消费正交资源槽位状态（`data` + `activity` + `issue` + `updatedAt` + `stale`），通过局部 `ValueListenableBuilder` 渲染，避免 `HostPhaseHome` 整棵树重建。刷新时保留已有数据（永不退回骨架），并在状态切换中结合 `AnimatedSize`（200ms）与首次淡入防止叠影闪跳。

- **`UiSyncStatus` 刷新指示（[sync_status.dart](../../packages/ubaa_app/lib/src/ui/shared/sync_status.dart)）**：仅在 `activity == SyncActivity.initialLoading || activity == SyncActivity.userRefreshing` 时显示转圈与“更新中”；后台静默重验证（`silentRevalidating`）**不转圈**。强制 `minShowDuration = 600ms` 与 `cooldown = 500ms`，防止快速响应或连续操作时指示器闪烁；已废除全局 `UiBusyRegistry` / `UiReportBusy` 帧后回调。
- **搜索、筛选与分页**：可浏览列表顶部常驻搜索框，有用户可调条件的列表在旁提供“筛选”按钮并以角标显示生效数量；筛选只匹配 bridge 白名单字段并重置到第一页。Bykc 课程、图书馆预约、阳光打卡记录和研讨室订单保留 Core 服务端分页元数据，使用 1-based 上下页控件和总数提示。
- **空态与摘要**：Core 明确返回空结果后不保留旧数据；若上次成功结果只有摘要而没有详情项，详情页仍显示该摘要并保留失败提示与重试入口。课堂、图书馆座位和研讨室日期查询严格校验 `YYYY-MM-DD`。

## 直接写入口与确认边界

写入口只消费 Core 在线读取签发、经 bridge/app 映射的 typed action。只有 `allowed`、完整且一致的稳定目标与宿主能力同时具备时才开放入口；缺失、未知或冲突默认关闭。中文标签、展示状态、合成 ID、默认值及 UI 时间计算都不能产生写资格。

废除 `WriteIntent` / `WriteCoordinator` / `WriteReadback` / `OutcomeUnknown` 阻断横幅。需要确认的写操作（删除、退选、取消预约、清账号等）使用共享前端确认弹窗（[`confirmation.dart`](../../packages/ubaa_app/lib/src/ui/shared/dialogs/confirmation.dart)）配合按钮/动作级 `_submitting` / `_writeBusy` 防重入保护（如 `if (_submitting) return;`），直接调用 `AppSession` 写方法经 Bridge/Core `CommandExecutor` 提交；提交成功由 Core `repo.invalidate` 推进水位并刷新关联槽位，失败通过内联提示或 `UbaaFeedback` 展示稳定中文错误。

| 领域 | 页面输入与资格边界 | 提交后收敛行为 |
|---|---|---|
| 博雅选课/退选 | 消费对应 typed action；退选目标使用课程 ID，不使用外层选择记录 ID | 直接调用写方法；成功后刷新关联课程与 `bykcChosen` 槽位 |
| 博雅上课/下课 | 按 `BykcSignAction.canSubmit` 启用按钮。缺少有效签到点时置灰，不请求设备定位。Core 提交前复核开放时间和签到点 | 成功后刷新关联考勤信息 |
| 图书馆预约/取消 | 预约消费完整座位/日期/时段 action；取消 action 固定 `id/page/limit` | 成功后刷新对应预约页；取消失败直接展示稳定错误 |
| 研讨室预约/取消 | 预约只选择一至两个同站点、日期、空间和空间组的 allowed action，时段 ID/序号相邻；杭州场馆在提交前获取滑块挑战 | 成功后推进水位并刷新 `cgyyOrders` / `homeTodos`；发后超时返回普通超时错误，不自动重试 |
| 阳光打卡 | typed 提交与照片选择齐备才开放入口；消费 Core 签发的分类/项目 target、本地时间和内存照片 | 成功后刷新 `ygdk` 概览与记录页 |
| 教学评教 | 单门或批量选择非空、有序、无重复的 typed targets；完整问卷、题目和答案只留在 Core | 直接提交并返回逐课程四态结果，刷新 `evaluation` 槽位 |

每日课程、首页和日程共用[签到二维码](../protocol/parity/signin.md#2026-11-26-停用-stu_auto_sign签到统一为二维码)的开放规则：有当日有效的在线签到目标，且校园时间在课前 10 分钟至下课之间（含两端）。窗口内，未签到课程用主按钮“上课”发起 UBAA 内扫码并直接提交签到（跨课程二维码经 `uiConfirmIrreversible` 二次确认），支持展示码时可并列显示次要按钮“上课二维码”图标；已签到课程并列显示“已签到”状态和次要按钮“上课二维码”图标，供同学扫码。

首页待办只在这个时间窗内显示课堂签到项。离线时，仅保留缓存中的未签到课程，显示“状态待更新”，不启用“上课”。每日课程和日程仍显示全天课程：开放前“上课”禁用并提示“上课前 10 分钟开放”，下课后未签到课程保留“未签到”状态，已签到课程隐藏二维码图标。

次要入口打开的二维码面板每 2 秒刷新二维码，并在平台支持时提供保存，不主动轮询签到状态，由用户关闭。

## 操作反馈

应用内的短暂提示统一通过 `UbaaFeedback` 显示。使用 Flutter 官方 `SnackBar` 的浮动布局，桌面最大宽度 420，窄屏两侧各留 16。成功／一般提示显示 3 秒，错误提示显示 6 秒并可关闭；开启辅助导航时保持到用户关闭。新消息替换旧消息，避免排队遮挡。样式跟随明暗主题，以图标和文字区分结果，不用整条红色背景。确认弹窗继续使用共享 Dialog 主题，页面读取错误保留原位置和重试入口。

博雅选退在当前按钮内展示进度，提交和刷新期间保留列表和滚动位置。L0b 自动登录失败或需人工干预时，在顶层展示 `needsInteraction` 提示横幅供手动补登，同时保持已缓存页面全部可读。

## 错误诊断

错误卡显示可用的诊断编号和错误码，提示通过“设置 › 数据与隐私 › 诊断信息”导出完整报告。宿主通过普通偏好存储保留最多 100 条安全诊断记录，重载时只恢复最近 7 天的记录。原始学校请求记录只在本次运行的内存中保留。报告由用户主动导出，不会自动上传。错误码、重试标志和失败域完整保留，展示模板由 platform 统一拥有，详见[本地排障手册](../runbooks/local-diagnostics.md)。

## 无障碍与交互约束

- 所有图标按钮提供中文 `tooltip`，返回按钮和诊断入口可用键盘聚焦。
- 状态同时使用文字、图标和颜色表达；错误不只依赖颜色。
- 卡片详情使用语义化标题和标签/值两列，支持动态字体和窄屏滚动。
- 登录页密码输入不进入日志；记住密码选项仅在 `CredentialVault.isAvailable` 时可用。
- “退出登录”只清理 Core Session；“退出并清除本机账号”必须先经二次确认，再同时清理 Core Session、SQLite `user_state` 与用户主动保存的凭据，明确说明不会删除学校服务器数据。

## 实现定位与验证边界

公共导出继续经 `packages/ubaa_app/lib/ui.dart`；`lib/src/widgets.dart` 显式导出独立 library。维护实现时按下表定位，调用方不直接导入 part 文件。

| 修改内容 | 实际实现 |
|---|---|
| 启动、登录、主页和个人/诊断页 | [app/splash.dart](../../packages/ubaa_app/lib/src/ui/app/splash.dart)、[login.dart](../../packages/ubaa_app/lib/src/ui/app/login.dart)、[home.dart](../../packages/ubaa_app/lib/src/ui/app/home.dart)、[profile.dart](../../packages/ubaa_app/lib/src/ui/app/profile.dart) |
| 页签/详情导航与直接写接线 | [app/shell.dart](../../packages/ubaa_app/lib/src/ui/app/shell.dart)、[app/shell_write.dart](../../packages/ubaa_app/lib/src/ui/app/shell_write.dart) |
| 刷新状态指示器与骨架/提示组件 | [shared/sync_status.dart](../../packages/ubaa_app/lib/src/ui/shared/sync_status.dart)、[shared/loading.dart](../../packages/ubaa_app/lib/src/ui/shared/loading.dart) |
| 查询控制器创建/释放、输入校验与提交 | [common/filters/feature_filters.dart](../../packages/ubaa_app/lib/src/ui/common/filters/feature_filters.dart) |
| loading/empty/failure/stale 和查询/详情组合 | [common/feature_detail.dart](../../packages/ubaa_app/lib/src/ui/common/feature_detail.dart) |
| 本地筛选、详情行组合与选择集合生命周期 | [common/details/detail_list.dart](../../packages/ubaa_app/lib/src/ui/common/details/detail_list.dart)；字段展示在 [detail_fields.dart](../../packages/ubaa_app/lib/src/ui/common/detail_fields.dart) |
| 服务端/本地翻页控件与错误卡 | [common/paged_results.dart](../../packages/ubaa_app/lib/src/ui/common/paged_results.dart)、[error_card.dart](../../packages/ubaa_app/lib/src/ui/common/error_card.dart) |
| 课表、考试、成绩、空教室查询控件 | [features/academic/](../../packages/ubaa_app/lib/src/ui/features/academic/) |
| SPOC/Judge 作业与每日课程查询、签到二维码 | [features/coursework/](../../packages/ubaa_app/lib/src/ui/features/coursework/) |
| SPOC 课堂选择、节次列表与播放页 | [features/spoc_classroom/](../../packages/ubaa_app/lib/src/ui/features/spoc_classroom/) |
| 博雅、图书馆的领域查询与 typed 写按钮 | [features/bykc/](../../packages/ubaa_app/lib/src/ui/features/bykc/)、[libbook/](../../packages/ubaa_app/lib/src/ui/features/libbook/) |
| 研讨室、阳光打卡、评教的领域查询、typed action 与选择控件 | [features/cgyy/](../../packages/ubaa_app/lib/src/ui/features/cgyy/)、[ygdk/](../../packages/ubaa_app/lib/src/ui/features/ygdk/)、[evaluation/](../../packages/ubaa_app/lib/src/ui/features/evaluation/) |
| 研讨室预约与阳光打卡输入表单 | [features/cgyy/detail_list.dart](../../packages/ubaa_app/lib/src/ui/features/cgyy/detail_list.dart)、[features/ygdk/detail_list.dart](../../packages/ubaa_app/lib/src/ui/features/ygdk/detail_list.dart) |
| 前端不可逆确认弹窗与写回调定义 | [shared/dialogs/confirmation.dart](../../packages/ubaa_app/lib/src/ui/shared/dialogs/confirmation.dart)、[write_callbacks.dart](../../packages/ubaa_app/lib/src/ui/write_callbacks.dart) |

普通回归按领域位于 [UI tests](../../packages/ubaa_app/test/ui/)、[App session tests](../../packages/ubaa_app/test/session/)、[Host tests](../../packages/ubaa_app/test/host/) 和 [App tests](../../apps/ubaa_flutter/test/)；覆盖范围见[工程规范与测试](../development/engineering-and-testing.md#测试策略与各层职责)。

应用层会话与槽位管理见 [`app_session.dart`](../../packages/ubaa_app/lib/src/session/app_session.dart) 和 [`resource_store.dart`](../../packages/ubaa_app/lib/src/store/resource_store.dart)，生命周期与协议语义见[Bridge 合同](../contracts/flutter-bridge.md#2-生命周期与并发)。
