# UI 布局与组件使用规范

本文供开发或修改共享 Flutter 界面（`packages/ubaa_app/lib/src/ui/`）的协作者使用，汇总当前代码确立的设计变量、响应式断点、页面骨架和通用组件选型规则。页面交互与业务状态见 [Flutter UI 规格](flutter-ui-spec.md)，色彩角色与取舍见 [配色规格](color-system.md)，首页规则见 [首页规格](home-layout.md)，新功能跨层接入见 [新增功能指南](../development/adding-a-feature.md)。

## 1. 设计变量与响应式断点

所有基础尺寸与主题规则以 [`theme.dart`](../../packages/ubaa_app/lib/src/ui/theme.dart) 为唯一来源，页面直接引用常量或 `Theme.of(context)`，不各自硬编码一套数值。

### 响应式断点

| 维度 | 阈值 | 行为 | 来源 |
|---|---|---|---|
| 主导航形态 | `width < 600` / `>= 600` | 窄屏底部 `NavigationBar`，宽屏左侧导航栏 | `app/shell.dart` |
| 侧栏展开 | `width >= 1000` | `< 1000` 为 `88px` 带短标签图标栏，`>= 1000` 为 `248px` 抽屉列表；`height < 560` 时图标栏收紧间距并保持可滚动（关于/更新入口仍可达） | `app/navigation/rail.dart` |
| 页面水平留白 | `< 600` / `600..999` / `>= 1000` | `UbaaTheme.pagePadding(width)` 分别返回 `16` / `24` / `32`，可直接用 `UbaaTheme.pageInsets(context)` | `theme.dart` |
| 模态形态切换 | `width >= 720 && height >= 480` | `uiPrefersDialog(context)` 为真时，`showUiSheet` / `showUiPage` 转为居中 `Dialog`，否则为底部面板或整页推入 | `shared/dialogs/sheet.dart` |
| 触屏与桌面交互 | `uiIsTouchPlatform(context)` | 触屏（Android / iOS / OHOS）启用下拉刷新与横滑 `UiChipStrip`；桌面启用快捷键刷新与换行 `Wrap` | `shared/sync_status.dart` |

### 容器宽度、圆角与高度阶梯

| 变量 / 约定 | 数值 | 用途 |
|---|---|---|
| `UbaaTheme.pageMaxWidth` | `1040` | 主壳内容区与常规独立页最大宽度（由 `uiShellPane` / `UiSubPageScaffold` 外包 `ScrollGutters` 统一约束） |
| `UbaaTheme.narrowPageMaxWidth` | `840` | `UiFormScaffold` 整页模式与阅读/对话类独立页（如助手页）的正文与底部操作栏限宽 |
| `showUiSheet` 默认对话框宽 | `480` | 宽屏下的详情、轻选择与简单设置面板 |
| `showUiPage` 默认对话框宽 | `560` | 宽屏下的编辑表单与可滚动子页面（高度上限 `min(height * 0.88, 820)`） |
| `UbaaTheme.cardRadius` | `16` | `Card` 与分组卡片外圆角（`CardTheme` 默认 `elevation: 0`、无外边距、1px `outlineVariant` 0.65 描边） |
| `UbaaTheme.controlRadius` | `12` | 按钮、输入框、`Chip`、`ListTile`、`SegmentedButton`、`PopupMenu` 统一圆角 |
| 对话框圆角 | `24` | `DialogTheme` 统一圆角 |
| `UiTag.radius` | `8` | 状态标签、来源标签圆角 |
| `UiSearchField.height` | `48` | 搜索框高度及全胶囊圆角（`24`）；相邻筛选/操作图标按钮按 `48` 对齐 |
| `UbaaTheme.appBarHeight(wide)` | `56` / `60` | 紧凑/宽屏顶栏高度 |
| 主操作按钮最小触控尺寸 | `48 × 48` | `FilledButton` / `OutlinedButton` 主题默认最小尺寸 |
| `ubaaCreateButtonMargin` | `16` | 右下角创建按钮边距 |

## 2. 颜色与排版规则

- **表面与文字**：一律通过 `Theme.of(context).colorScheme` 取色（页面底色 `surface`、卡片 `surfaceContainerLow`、导航底色 `surfaceContainer`、弱强调底色 `surfaceContainerHigh`/`surfaceContainerHighest`、正文 `onSurface`、次要文字 `onSurfaceVariant`、边框 `outlineVariant`）。
- **扩展语义色**：使用 `UbaaTheme` 提供的静态方法，不另写色值：
  - 成功：`UbaaTheme.success(colors)`
  - 警告 / 临近截止：`UbaaTheme.warning(colors)`
  - 固定类别色（来源、文件类型等）：`UbaaTheme.category(color, colors)`（深色下自动提亮至安全亮度）
  - 面板/弹窗内嵌分组底色：`UbaaTheme.insetFill(colors)`
  - 危险操作按钮：`uiDangerButtonStyle(context)`
- **字体与层级**：生产环境不硬编码 `fontFamily`（留空以沿用平台字体）；统一按 `TextTheme` 分级：
  - 顶栏标题：`AppBarTheme` 默认 `20px w600`
  - 概览页大分节：`UiSectionHeader`（`18px w600`，可带右侧操作和说明）
  - 页面内普通分节：`UiSectionTitle`（`titleMedium w500`）
  - 卡片标题 / 入口行标题：`titleMedium w500` 或 `titleSmall w500`
  - 正文与次要说明：`bodyMedium` / `bodySmall` 配 `onSurfaceVariant`
  - 标签与同步时间：`labelMedium`

## 3. 页面骨架与布局容器选型

优先组合以下共享容器，不在单个功能目录里重造页面壳或网格布局：

| 场景 | 选用组件 | 位置 | 说明 |
|---|---|---|---|
| 单槽位资源列表/详情页 | `ResourcePageScaffold<T>` | `common/resource_page_scaffold.dart` | 统一接管首次加载占位、空态、错误卡、保留旧数据刷新、下拉刷新、搜索记忆（`PageSearchMemoryScope`）与筛选入口 |
| 服务端分页与滚动续载 | `PagedList<T>` + `InfiniteScroll` | `common/paged_list.dart`、`shared/infinite_scroll.dart` | 按键去重、账号切换重置、失效重放，底部距尾 `240px` 自动续载，失败显示 `UiInlineRetry` |
| 自定义滚动页下拉刷新 | `PullToRefresh` + `RefreshViewport` | `shared/refresh.dart` | 只响应最外层纵向滚动，不误触横向表格和输入框；空态/错误态用 `RefreshViewport` 保证仍可下拉 |
| 宽屏限宽与两侧留白滚动 | `ScrollGutters`（外壳已包裹） | `shared/scroll_gutters.dart` | 主壳 `uiShellPane` 已按 `UbaaTheme.pageMaxWidth` 统一约束（水平居中、纵向顶对齐），普通功能页无需再手动套 `Center + ConstrainedBox` |
| 独立推入页统一壳 | `UiSubPageScaffold` | `shared/layout/sub_page_scaffold.dart` | 独立 `Scaffold` 页统一复用，内含 `UiBodyLoadingScope`、顶栏下沿 3px 同步条/1px 滚动分割线、`ScrollGutters`、`SafeArea` 与可选 `UbaaTopFeedbackHost` |
| 校园服务页顶栏同步与刷新 | `UiUtilitySyncScope` | `shared/app_bar_slot.dart` | `ShellUtility` 页面通过此作用域向主壳顶栏登记 `UiUtilitySyncState`，自动接管顶栏 `UiSyncStatus`、3px 顶部同步条与桌面 `Cmd+R`/`Ctrl+R` 刷新（主壳内不再在正文画孤岛刷新按钮） |
| 导航入口列表 | `UiEntryList` + `UiEntryCard` | `common/section.dart` | 窄屏自动合并为一张分组卡片（行间分隔线默认 `dividerIndent: 72`，无大图标行可按需覆写），宽屏自动切换为多列独立卡片网格 |
| 同类卡片自适应多列 | `UiAdaptiveGrid` | `common/section.dart` | 结合 `MediaQuery.textScalerOf` 缩放 `minItemWidth`，同行等高、窄屏或大字自动退回单列 |
| 长列表虚拟化分组卡片 | `UbaaTheme.groupedRowDecoration` | `theme.dart` | 配合 `ListView.builder` 逐行绘制首末圆角和 1px 分隔线，无需整组包 `Clip` |
| 详情“字段名 · 值”行 | `DetailField` | `common/detail_fields.dart` | 页面详情固定 `88px` 标签列，值自动换行且多行左缘对齐（支持可选 `maxLines` 省略） |
| 顶栏同步状态与刷新 | `UiSyncStatus` + `UiBodyLoadingScope` | `shared/sync_status.dart`、`shared/loading.dart` | 仅首次加载和主动刷新显示进度，与外壳顶栏下沿 `3px` 线性进度条联动，静默重验不打扰 |
| 右下角创建按钮 | `ubaaCreateButton` / `ubaaPositionedCreateButton` | `shared/create_button.dart` | 自动向 `UiCreateButtonHost` 上报可见性，让底部 `SnackBar` 自动避让且兼容离屏 `IndexedStack` |

## 4. 面板、表单与弹窗选型

| 交互形态 | 选用入口与骨架 | 位置 | 说明 |
|---|---|---|---|
| 详情预览、轻选择、简单设置 | `showUiSheet` + `UiSheetBody`（内行可用 `UiInfoRow`、`UiSheetPlaceholderField`） | `shared/dialogs/sheet.dart` | 窄屏为带拖动条的底部面板（最高 `90%`），宽屏转为居中 `Dialog` 且操作按钮靠右 |
| 编辑表单、可滚动二级子页 | `showUiPage` + `UiFormScaffold` + `UiFormSection` | `shared/dialogs/form_page.dart` | 窄屏整页推入（带底部操作栏），宽屏居中对话框；表单模式默认禁止点外部误关 |
| 不可逆写操作确认 | `uiConfirmIrreversible` / `uiConfirmCancelReservation` | `shared/dialogs/confirmation.dart` | 删除、退选、取消预约、清账号等必须经此入口；危险操作传 `danger: true` 启用错误色按钮，并支持传入 `generation` 防止切号后残留 |
| 日期范围选择 | `shared/dialogs/date_range.dart` | `shared/dialogs/date_range.dart` | 复用统一日期区间面板与周一开头本地化 |

## 5. 通用控件与反馈选型

| 用途 | 选用组件 | 位置 | 使用要点 |
|---|---|---|---|
| 搜索框 | `UiSearchField` | `common/search_field.dart` | `48px` 无描边胶囊，自带清除按钮；搭配 `ResourcePageScaffold` 时优先传 `searchHint` / `searchMemoryKey` |
| 筛选选项 | `UiChipStrip` + `UiFilterSection` | `common/chip_strip.dart`、`common/filters/filter_section.dart` | 页面顶部用 `UiChipStrip`（位于页边距内时设 `bleed: true` 让触屏滑动延伸到屏边），筛选弹窗内用 `UiFilterSection` |
| 状态 / 来源标签 | `UiTag` | `common/tag.dart` | 使用 `UiTagTone.neutral / primary / warning / error` 或传 `color` 按来源色淡染；需要自绘可点标签时复用 `UiTag.colorsOf` |
| 空态与无匹配结果 | `UiStatePanel` / `UiStatePanel.noMatches` | `common/state_panel.dart` | 空数据用 `UiStatePanel`（整页 `72px` 图标底，列表/卡片内 `compact: true` 为 `56px`）；搜索或筛选无匹配统一用 `UiStatePanel.noMatches`（默认搜索图标与可选「重置筛选」按钮） |
| 卡片错误与行内重试 | `FriendlyErrorCard` / `UiInlineRetry` | `common/error_card.dart`、`common/state_panel.dart` | 整块或首屏数据读取失败优先用 `FriendlyErrorCard`（无壳轻页可用 `UiStatePanel(error: ...)`），已有数据时刷新或续页失败统一用 `UiInlineRetry`；两者均自动接入 `UiDiagnosticsScope` |
| 短暂操作反馈 | `UbaaFeedback`（`show` / `showError` / `showWarning` / `showActionResult`） | `shared/feedback.dart` | 自动去重替换旧消息、按错误级别设时长（普通 3 秒 / 警示与错误 6 秒）并挂“错误详情”；含底部输入框的页面外包 `UbaaTopFeedbackHost` 避免遮挡输入栏 |
| 加载指示 | `LoadingPlaceholder` / `LoadingGlyph` | `shared/loading.dart` | 首次整区占位用 `LoadingPlaceholder`（整页态在有界高度下自动撑满贴顶并抑制顶栏重复进度条），按钮或局部图标用 `LoadingGlyph`；页面刷新入口统一走 `UiSyncStatus` |

## 6. 禁止另立山头的常见反模式

修改或评审 UI PR 时，以下做法视为偏离统一规范：

- **硬编码颜色**：直接写 `Colors.grey` / `Colors.white` / `Colors.red` / `Colors.black12` / `Color(0x...)` 充当背景、正文、边框、占位底色或错误色（固定业务类别色须集中定义并经 `UbaaTheme.category` 处理）。
- **卡片与圆角**。普通描边卡片统一写 `Card(...)`，需要指定底色时写 `Card(color: ...)`。在当前锁定的 Flutter SDK 下，`Card.outlined` 和 `Card.filled` 仍会继承 `CardTheme`。普通描边卡片使用这两个具名构造函数都属多余，且 `Card.filled` 表达的实底语义与描边样式不符。卡片、控件和标签分别使用 `UbaaTheme.cardRadius`（16）、`UbaaTheme.controlRadius`（12）和 `UiTag.radius`（8）。
- **加载占位与限宽**。禁止用 `Center` 直接或间接包裹 `LoadingPlaceholder`。独立页统一用 `ScrollGutters` 限宽，让加载条水平居中并贴近正文顶部。
- **自定响应断点、边距或遗漏 `ScrollGutters`**：在业务页内手写自定义边距公式或与 `600` / `uiPrefersDialog`（`720 × 480`）/ `1000` 冲突的窗口断点；独立全屏 `Scaffold` 页须用 `ScrollGutters` 包裹滚动主体，保证宽屏两侧留白响应滚轮与触控板；主壳 pane 内不重复套 `Scaffold` 与裸 `FloatingActionButton`。
- **绕开统一反馈、弹窗与平台判断**：在业务页直接调用 `ScaffoldMessenger.of(context).showSnackBar` 替代 `UbaaFeedback`，直接调用 `showModalBottomSheet` / 手写纯确认 `AlertDialog` 替代 `showUiSheet`、`showUiPage`、`uiConfirmIrreversible`，或手写 `iOS || android` 判断触屏（会漏判 OHOS，须统一用 `uiIsTouchPlatform(context)`）。
- **绕开统一状态、刷新与通用控件**：直接用裸 `RefreshIndicator` 替代 `PullToRefresh`、在页面正文私自画桌面刷新按钮而不接顶栏 `UiSyncStatus`、在顶部用 `SingleChildScrollView(Axis.horizontal)` 替代 `UiChipStrip`、筛选无结果只写裸 `Center(child: Text(...))`、在已有数据刷新时退回骨架，或在页面顶部自绘常驻“未加载完整”重试横幅。

## 7. 参考标杆页面

新建页面可直接对照以下现有实现：

| 页面类型 | 标杆文件 | 示范要点 |
|---|---|---|
| 列表 + 搜索 + 筛选 | [`features/exam/page.dart`](../../packages/ubaa_app/lib/src/ui/features/exam/page.dart) | `SlotVisibilityScope` + `ResourcePageScaffold`（含 `searchMemoryKey`）+ `showUiSheet` / `UiFilterSection` 筛选面板 |
| 分页列表 + 写操作 | [`features/cgyy/orders_view.dart`](../../packages/ubaa_app/lib/src/ui/features/cgyy/orders_view.dart)、[`features/libbook/bookings_view.dart`](../../packages/ubaa_app/lib/src/ui/features/libbook/bookings_view.dart) | `ResourcePageScaffold(hasWriteActions: true)` + `PagedList` + `InfiniteScroll` + `uiConfirmCancelReservation` + `UiTag` |
| 详情页 | [`features/cgyy/order_detail_page.dart`](../../packages/ubaa_app/lib/src/ui/features/cgyy/order_detail_page.dart)、[`features/coursework/spoc_detail_page.dart`](../../packages/ubaa_app/lib/src/ui/features/coursework/spoc_detail_page.dart) | `ResourcePageScaffold` + `UbaaTheme.pageInsets` + `DetailField` + 顶栏 `UiSyncStatus` |
| 表单页 | [`write/cgyy/form.dart`](../../packages/ubaa_app/lib/src/ui/write/cgyy/form.dart)、[`write/ygdk/form.dart`](../../packages/ubaa_app/lib/src/ui/write/ygdk/form.dart) | `showUiPage` + `UiFormScaffold` + `UiFormSection`，窄宽屏自动切整页/对话框 |
| 设置与关于页 | [`app/profile.dart`](../../packages/ubaa_app/lib/src/ui/app/profile.dart)、[`app/about.dart`](../../packages/ubaa_app/lib/src/ui/app/about.dart) | `UbaaTheme.pageInsets` + 主题 `Card` + `UiSectionTitle` + `uiConfirmIrreversible` + `UbaaFeedback` |
