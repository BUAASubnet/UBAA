part of 'view.dart';

extension _AgendaToolbar on AgendaViewState {
  int get _selectedFilterCount =>
      (filter == '全部' ? 0 : 1) +
      (todos ? 1 : 0) +
      (includeCompleted ? 0 : 1) +
      (includeHidden ? 1 : 0);

  /// 与外壳标题栏同高、同左边线和同字号，用月份/范围切换替代重复的“日程”字样。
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
        height: UbaaTheme.appBarHeight(width >= 600),
        child: Row(
          children: [
            Expanded(child: _buildPeriodTitle(Theme.of(context))),
            UiSyncStatus(
              busy:
                  !pulling &&
                  ((loading && result != null) || _localSchoolRefreshing),
              onShowDetails: available ? dataSheet : null,
              onRefresh: !uiIsTouchPlatform(context) && available
                  ? _refreshAgenda
                  : null,
              refreshTooltip: '刷新日程',
            ),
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
              onSelected: _selectAction,
              itemBuilder: (menuContext) {
                final cal = widget.systemCalendar;
                final calState = cal?.state.value;
                final calEnabled = calState?.settings.enabled ?? false;
                final calBusy = calState?.busy ?? false;
                return [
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
                    key: const ValueKey('agenda-export-menu'),
                  ),
                  if (cal != null)
                    _radioMenuItem(
                      menuContext,
                      'system-calendar',
                      '同步到系统日历',
                      selected: calEnabled,
                      enabled: available && !calBusy,
                      key: const ValueKey('agenda-system-calendar-menu'),
                    ),
                ];
              },
            ),
          ],
        ),
      ),
    );
  }

  void _selectAction(String value) {
    switch (value) {
      case 'data':
        unawaited(dataSheet());
      case 'export':
        unawaited(export());
      case 'system-calendar':
        final cal = widget.systemCalendar;
        if (cal != null) {
          unawaited(cal.setEnabled(!cal.state.value.settings.enabled));
        }
    }
  }

  Widget _buildPeriodTitle(ThemeData theme) {
    final periodTitle = customRange
        ? rangeLabel
        : '${focusDate.year == agendaDay(now).year ? '' : '${focusDate.year}年'}${focusDate.month}月';
    return Align(
      alignment: Alignment.centerLeft,
      child: Semantics(
        header: true,
        button: true,
        label: '日程，$periodTitle，选择日期范围',
        child: InkWell(
          key: const ValueKey('agenda-range-picker'),
          borderRadius: BorderRadius.circular(8),
          onTap: range,
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Flexible(
                  child: Text(
                    periodTitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.appBarTheme.titleTextStyle,
                  ),
                ),
                Icon(
                  Icons.arrow_drop_down,
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ],
            ),
          ),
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

  PopupMenuItem<String> _radioMenuItem(
    BuildContext menuContext,
    String value,
    String label, {
    required bool selected,
    required bool enabled,
    Key? key,
  }) {
    final colors = Theme.of(menuContext).colorScheme;
    return PopupMenuItem(
      key: key,
      value: value,
      enabled: enabled,
      child: Semantics(
        checked: selected,
        child: Row(
          children: [
            Icon(
              selected
                  ? Icons.radio_button_checked
                  : Icons.radio_button_unchecked,
              size: 20,
              color: selected ? colors.primary : null,
            ),
            const SizedBox(width: 12),
            Text(label),
          ],
        ),
      ),
    );
  }

  Widget _buildViewControls() {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final prev = mode == AgendaViewMode.month ? '上一月' : '上一周';
    final next = mode == AgendaViewMode.month ? '下一月' : '下一周';
    return Row(
      children: [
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
        if (!_onToday)
          IconButton(
            visualDensity: VisualDensity.compact,
            tooltip: '回到今天',
            color: colors.primary,
            onPressed: () => goDate(agendaDay(now)),
            icon: const Icon(Icons.today),
          ),
        const Spacer(),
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
    );
  }

  Widget _buildAgendaHeader({
    required bool wide,
    required List<AgendaEntry> filtered,
  }) {
    final gutter = UbaaTheme.pagePadding(MediaQuery.sizeOf(context).width);
    final edgeOffset = (gutter - 8).clamp(0.0, gutter);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (searchVisible)
          Padding(
            padding: EdgeInsets.fromLTRB(gutter, 0, gutter, 8),
            child: UiSearchField(
              key: const ValueKey('agenda-search'),
              controller: searchField,
              focusNode: searchFocus,
              hintText: '搜索标题、备注或地点',
              onChanged: (value) => update(() => search = value),
            ),
          ),
        Padding(
          padding: EdgeInsets.fromLTRB(edgeOffset, 0, gutter, 0),
          child: viewControls(),
        ),
        if (!wide && mode == AgendaViewMode.list)
          Padding(
            padding: EdgeInsets.fromLTRB(edgeOffset, 2, edgeOffset, 4),
            child: AgendaDateStrip(
              date: focusDate,
              today: agendaDay(now),
              entries: filtered,
              onSelected: goDate,
              onSwipe: move,
              colorOf: (e) =>
                  agendaSourceColor(e, Theme.of(context).colorScheme),
            ),
          ),
        if (available) statusLine(),
        if (CloudSyncScope.maybeOf(context) case final cloudSync?)
          ValueListenableBuilder<CloudSyncSnapshot>(
            valueListenable: cloudSync,
            builder: (context, snapshot, _) {
              if (!snapshot.masterEnabled) return const SizedBox.shrink();
              final health = summarizeCloudSync(snapshot);
              if (!health.needsAttention) return const SizedBox.shrink();
              final msg = health.hasUnverified
                  ? '当前处于强制 WebVPN 模式，暂无法直连云盘同步'
                  : health.strayCount > 0 &&
                        !health.hasOutcomeUnknown &&
                        !health.hasFailed &&
                        !health.hasConflict &&
                        !health.needsVaultUnlock
                  ? '同步目录中发现 ${health.strayCount} 个无关文件，点击查看'
                  : '${health.title}，点击前往云端同步处理';
              return Padding(
                padding: EdgeInsets.fromLTRB(gutter, 4, gutter, 0),
                child: CloudSyncWeakBanner(
                  key: const ValueKey('agenda-cloud-sync-banner'),
                  icon: health.icon,
                  warning: true,
                  message: msg,
                  onTap: () => unawaited(
                    CloudSyncScope.openPage(context, service: cloudSync),
                  ),
                ),
              );
            },
          ),
        ...notices(),
        const SizedBox(height: 8),
      ],
    );
  }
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
    this.signinState,
    this.signin = emptySigninCallbacks,
    this.failure,
    this.schoolRefreshing = false,
    this.onRefreshSchool,
    this.prepareSync,
    this.onImportSchedule,
    this.onEnsureSchedule,
    this.takePreloadedSnapshot,
  });

  final SlotState<ReadResult<List<SigninClass>>>? signinState;
  final SigninCallbacks signin;
  final AgendaFailure? failure;
  final bool schoolRefreshing;
  final Future<void> Function()? onRefreshSchool;
  final AgendaSyncPrepare? prepareSync;
  final VoidCallback? onImportSchedule;
  final Future<void> Function()? onEnsureSchedule;
  final AgendaPreloadSnapshot? Function()? takePreloadedSnapshot;
}
