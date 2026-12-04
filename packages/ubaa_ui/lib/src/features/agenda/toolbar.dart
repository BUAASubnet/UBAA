part of 'view.dart';

extension _AgendaToolbar on AgendaViewState {
  int get _selectedFilterCount =>
      (filter == '全部' ? 0 : 1) +
      (todos ? 1 : 0) +
      (includeCompleted ? 0 : 1) +
      (includeHidden ? 1 : 0);

  /// 与外壳标题栏同高、同左边线和同字号，切换到日程时标题不跳动。
  Widget _buildToolbar({required bool wide}) {
    final width = MediaQuery.sizeOf(context).width;
    return Padding(
      padding: EdgeInsets.fromLTRB(
        UbaaTheme.pagePadding(width),
        MediaQuery.paddingOf(context).top,
        width >= 600 ? 12 : 4,
        0,
      ),
      child: SizedBox(
        height: width >= 600 ? 72 : 64,
        child: Row(
          children: [
            Expanded(
              child: Semantics(
                header: true,
                child: Text(
                  '日程',
                  style: Theme.of(context).appBarTheme.titleTextStyle,
                ),
              ),
            ),
            // 与外壳标题栏同一“更新中”状态，首次读取也在这里显示；
            // 下拉期间已有下拉指示器，不重复显示。
            UiSyncStatus(busy: loading && !pulling),
            IconButton(
              tooltip: '搜索日程',
              isSelected: searchVisible,
              onPressed: () => update(() {
                searchVisible = !searchVisible;
                if (searchVisible) {
                  WidgetsBinding.instance.addPostFrameCallback(
                    (_) => searchFocus.requestFocus(),
                  );
                } else {
                  searchField.clear();
                  search = '';
                }
              }),
              icon: const Icon(Icons.search),
            ),
            // 宽屏左栏已常驻筛选，不再重复入口。
            if (!wide)
              IconButton(
                tooltip: '筛选日程',
                onPressed: showFilters,
                icon: Badge(
                  isLabelVisible: _selectedFilterCount > 0,
                  label: Text('$_selectedFilterCount'),
                  child: const Icon(Icons.tune),
                ),
              ),
            PopupMenuButton<String>(
              tooltip: '更多日程操作',
              icon: const Icon(Icons.more_vert),
              onSelected: (value) {
                switch (value) {
                  case 'export':
                    unawaited(export());
                  case 'refresh':
                    unawaited(load());
                  case 'school':
                    unawaited(refreshSchool());
                  case 'import':
                    importSchedule();
                  case 'data':
                    unawaited(dataSheet());
                }
              },
              itemBuilder: (_) => [
                _menuItem(
                  'data',
                  Icons.storage_outlined,
                  '数据与同步',
                  enabled: available,
                  key: const ValueKey('agenda-data-menu'),
                ),
                _menuItem(
                  'export',
                  Icons.ios_share,
                  '导出日历',
                  enabled: available && !busy,
                ),
                const PopupMenuDivider(),
                _menuItem(
                  'school',
                  Icons.cloud_download_outlined,
                  '刷新学校日程',
                  enabled: available,
                ),
                _menuItem(
                  'import',
                  Icons.calendar_month_outlined,
                  '刷新课表',
                  enabled: available,
                ),
                _menuItem('refresh', Icons.refresh, '重新加载', enabled: !loading),
              ],
            ),
          ],
        ),
      ),
    );
  }

  PopupMenuItem<String> _menuItem(
    String value,
    IconData icon,
    String label, {
    required bool enabled,
    Key? key,
  }) => PopupMenuItem(
    key: key,
    value: value,
    enabled: enabled,
    child: Row(
      children: [Icon(icon, size: 20), const SizedBox(width: 12), Text(label)],
    ),
  );

  Widget _buildViewControls() {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final prev = mode == AgendaViewMode.month ? '上一月' : '上一周';
    final next = mode == AgendaViewMode.month ? '下一月' : '下一周';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: Align(
                alignment: Alignment.centerLeft,
                child: InkWell(
                  borderRadius: BorderRadius.circular(8),
                  onTap: range,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 4,
                      vertical: 6,
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Flexible(
                          child: Text(
                            customRange
                                ? rangeLabel
                                : '${focusDate.year == agendaDay(now).year ? '' : '${focusDate.year}年'}${focusDate.month}月',
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.titleLarge?.copyWith(
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ),
                        Icon(
                          Icons.arrow_drop_down,
                          color: colors.onSurfaceVariant,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
            // 放在翻页箭头左侧：出现或隐藏时只占用月份那侧的空间，箭头与视图切换不移动。
            if (!_onToday)
              IconButton(
                visualDensity: VisualDensity.compact,
                tooltip: '回到今天',
                color: colors.primary,
                onPressed: () => goDate(agendaDay(now)),
                icon: const Icon(Icons.today),
              ),
            IconButton(
              visualDensity: VisualDensity.compact,
              tooltip: prev,
              onPressed: () => move(-1),
              icon: const Icon(Icons.chevron_left),
            ),
            IconButton(
              visualDensity: VisualDensity.compact,
              tooltip: next,
              onPressed: () => move(1),
              icon: const Icon(Icons.chevron_right),
            ),
            SegmentedButton<AgendaViewMode>(
              showSelectedIcon: false,
              style: ButtonStyle(
                visualDensity: VisualDensity.compact,
                padding: const WidgetStatePropertyAll(
                  EdgeInsets.symmetric(horizontal: 6),
                ),
                minimumSize: const WidgetStatePropertyAll(Size(40, 36)),
                tapTargetSize: MaterialTapTargetSize.padded,
                textStyle: WidgetStatePropertyAll(theme.textTheme.labelMedium),
              ),
              segments: const [
                ButtonSegment(
                  value: AgendaViewMode.list,
                  label: Text('列表'),
                  tooltip: '列表视图',
                ),
                ButtonSegment(
                  value: AgendaViewMode.week,
                  label: Text('周'),
                  tooltip: '周视图',
                ),
                ButtonSegment(
                  value: AgendaViewMode.month,
                  label: Text('月'),
                  tooltip: '月视图',
                ),
              ],
              selected: {mode},
              onSelectionChanged: (value) => goMode(value.single),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildAgendaHeader({
    required bool wide,
    required List<AgendaEntry> filtered,
  }) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      if (searchVisible)
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
          child: UiSearchField(
            key: const ValueKey('agenda-search'),
            controller: searchField,
            focusNode: searchFocus,
            hintText: '搜索标题、备注或地点',
            onChanged: (value) => update(() => search = value),
          ),
        ),
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12),
        child: viewControls(),
      ),
      if (!wide && mode == AgendaViewMode.list)
        Padding(
          padding: const EdgeInsets.fromLTRB(8, 2, 8, 4),
          child: AgendaDateStrip(
            date: focusDate,
            today: agendaDay(now),
            entries: filtered,
            onSelected: goDate,
            onSwipe: move,
            colorOf: (e) => agendaSourceColor(e, Theme.of(context).colorScheme),
          ),
        ),
      if (available) statusLine(),
      ...notices(),
      // 读取进度统一显示在标题栏右上角，内容区不再画进度条。
      const SizedBox(height: 8),
    ],
  );
}

final class AgendaDisplayOptions {
  const AgendaDisplayOptions({
    this.todoRequest = 0,
    this.initialDate,
    this.dateRequest = 0,
    this.visible = true,
    this.now,
    this.agendaClock,
  });

  final int todoRequest;
  final DateTime? initialDate;
  final int dateRequest;
  final bool visible;
  final DateTime? now;
  final Clock? agendaClock;
}

final class AgendaSchoolOptions {
  const AgendaSchoolOptions({
    this.signinSnapshot,
    this.signinAccess = const SigninDetailAccess(),
    this.failure,
    this.onRefreshSchool,
    this.prepareSync,
    this.onImportSchedule,
    this.onEnsureSchedule,
  });

  final FeatureSnapshot? signinSnapshot;
  final SigninDetailAccess signinAccess;
  final AgendaFailure? failure;
  final Future<void> Function()? onRefreshSchool;
  final AgendaSyncPrepare? prepareSync;
  final VoidCallback? onImportSchedule;
  final Future<void> Function()? onEnsureSchedule;
}
