# 首页待办预览与功能磁贴

本文供修改首页的开发者使用，说明首页待办预览、功能磁贴、窗口标题以及加载、零闪动骨架与刷新规则。完整待办在[日程](agenda.md)中查看。

## 当前行为

- 首页显示已有时间排序中的前四项；超过四项时提供“查看全部（数量）”，打开日程并启用待办筛选。
- 待办预览随首页纵向滚动，不设置独立滚动控制器、固定高度和外框。日程查询使用本机事项和学校缓存。
- 首页预览使用待办卡片。来源标签包含小图标，取消左侧独立图标，正文获得更多横向空间。
- 首页快捷入口按学生类别提供固定的 4 项高频默认入口（本科生为课表、博雅、空教室、成绩；研究生跳过博雅并补入考试安排），不因单次访问自动改变顺序；支持用户从全量功能与校园服务中自定义最多 4 个快捷入口并恢复默认。校园生活采用自适应磁贴；标准字号的宽屏最多四列，手机通常两列，大字或更窄窗口减少列数，每行高度由内容决定。
- macOS 窗口标题和显示名称为 UBAA。可执行文件路径、Bundle ID 与用户配置归属沿用桌面宿主约定。Developer ID 发布包关闭 App Sandbox。
- 首页不展示任何 `WriteReadbackNotice` 或常规路线标识，也不展示过度的常驻顶部“未完整加载”/`home-source-warning` 警告条（包括休假/非打卡期无 `term_id` 的阳光打卡状态）；局部子项失败下沉至二级详情面板或状态详情弹窗。

来源读取、缓存、待办投影排序与上课准备／确认沿用既有行为。首页和日程的学校事项均通过既有导航打开原功能详情，返回后保留当前入口。

## 加载、零闪动骨架与 SWR 刷新

`AppSession` 与 `ResourceStore` 持有首页各常驻槽位（`scheduleToday`、`scheduleWeek`、`homeTodos`、`spocAssignments`、`judgeSummaries`、`evaluation`、`ygdk`、`signinToday`），首页组件通过局部 `ValueListenableBuilder` / `ComputedListenable<T>` 消费，不触发根部全树重建。

- **冷启动 0 帧骨架预填**：已登录账号启动时，Bridge `open_account` 同步返回 `BridgeBootstrapSnapshot`（含今日/本周课表、待办预览与资料），`AppSession` 在切入 `AppPhase.home` 之前同步灌入 `ResourceStore`。冷启动进入首页即直接呈现缓存课表与待办，随后仅触发 **1 次**后台 `silentRevalidating` 重验（`UiSyncStatus` 不转圈）。
- **单一骨架 Key 与无假空态**：
  - 首页今日/明日课表与待办各自合并为单一骨架 Key：`ValueKey('home-schedule-skeleton')` 与 `ValueKey('home-todos-skeleton')`（废除 split 的 `loading` / `prestart` 双 Key）。
  - 在初始启动或投影尚处于未就绪态（`initialLoading` 或 `!projected`）时展示 `home-todos-skeleton`，**绝不闪烁“当前没有待办”假空态**。
  - 使用 `AnimatedSize(duration: 200ms)` 配合首次从骨架切入数据的淡入动画，取代 `AnimatedSwitcher` + `Stack` 叠影；已有数据在刷新或暂时失败时**永不退回骨架**。
- **SWR `staleTime` 与手动刷新**：
  - 今日/本周课表、待办预览、SPOC/希冀作业、`ygdk` 与 `signinToday` 槽位 `staleTime` 为 `4 分钟`；整学期导入课表（`importedSchedule`）为 `4 小时`。前台切回或切 Tab 仅对已超期的可见槽位发起 `silentRevalidating`（若校园网网关探测可达，同时清空 15 分钟内存 `DomainRoutes`）。
  - 用户主动下拉刷新或点击刷新按钮强制进入 `userRefreshing`，穿透 `staleTime` 与希冀明细缓存；`UiSyncStatus` 仅在 `initialLoading` / `userRefreshing` 时转圈，并保持 `600ms` 最短驻留与 `500ms` 冷却。
- **待办投影与地点偏好**：待办复用 Core 本地投影（融合本机 `AgendaStore` 与学校缓存），不另存派生列表。地点偏好异步补入，首页不等待普通偏好读取。

## 验证边界

原生覆盖范围见[工程规范与测试](../development/engineering-and-testing.md#测试策略与各层职责)。
