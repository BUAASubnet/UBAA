part of 'reservation_flow.dart';

typedef _CgyySlotCoord = ({
  int spaceId,
  int venueSiteId,
  int? venueSpaceGroupId,
  int timeId,
});

typedef _CgyySlotLookup = ({FeatureDetail? detail, int count});

/// 预先把单日快照索引化，避免表格构建和过滤反复全表扫描。
final class _CgyyDayIndex {
  _CgyyDayIndex(this.view, this.day) {
    final timeSlotCounts = <int, int>{};
    for (final time in day.timeSlots) {
      timeSlotCounts[time.id] = (timeSlotCounts[time.id] ?? 0) + 1;
    }

    final spaceCounts = <({int spaceId, int venueSiteId, int? groupId}), int>{};
    for (final space in day.spaces) {
      final key = (
        spaceId: space.spaceId,
        venueSiteId: space.venueSiteId,
        groupId: space.venueSpaceGroupId,
      );
      spaceCounts[key] = (spaceCounts[key] ?? 0) + 1;
    }

    final pairCounts = <({int spaceId, int timeId}), int>{};
    final slotDetails = <(FeatureDetail, CgyySlotPresentation)>[];
    final extraIds = <int>{};
    for (final detail in view.details) {
      final p = detail.presentation;
      if (p is! CgyySlotPresentation) continue;
      slotDetails.add((detail, p));
      if (!timeSlotCounts.containsKey(p.timeId)) {
        extraIds.add(p.timeId);
      }
      final pair = (spaceId: p.spaceId, timeId: p.timeId);
      pairCounts[pair] = (pairCounts[pair] ?? 0) + 1;
      final coord = (
        spaceId: p.spaceId,
        venueSiteId: p.venueSiteId,
        venueSpaceGroupId: p.venueSpaceGroupId,
        timeId: p.timeId,
      );
      final existing = _slots[coord];
      _slots[coord] = existing == null
          ? (detail: detail, count: 1)
          : (detail: null, count: existing.count + 1);
    }

    extraTimeIds = extraIds;

    final eligible = <String, CgyyReserveAction>{};
    for (final (detail, p) in slotDetails) {
      final action = detail.action<CgyyReserveAction>();
      if (action == null ||
          action.eligibility != ActionEligibility.allowed ||
          action.venueSiteId <= 0 ||
          action.spaceId <= 0 ||
          action.timeId <= 0 ||
          action.timeOrdinal < 0 ||
          (action.venueSpaceGroupId != null &&
              action.venueSpaceGroupId! <= 0) ||
          action.venueSiteId != day.venueSiteId ||
          action.venueSiteId != p.venueSiteId ||
          action.reservationDate.trim() != day.reservationDate ||
          p.reservationDate != day.reservationDate ||
          action.spaceId != p.spaceId ||
          action.timeId != p.timeId ||
          action.venueSpaceGroupId != p.venueSpaceGroupId ||
          timeSlotCounts[p.timeId] != 1 ||
          spaceCounts[(
                spaceId: p.spaceId,
                venueSiteId: p.venueSiteId,
                groupId: p.venueSpaceGroupId,
              )] !=
              1 ||
          pairCounts[(spaceId: p.spaceId, timeId: p.timeId)] != 1) {
        continue;
      }
      eligible[uiCgyyActionKey(action)] = action;
    }
    eligibleActions = eligible;
  }

  final FeatureSnapshot view;
  final CgyyDayPresentation day;
  final Map<_CgyySlotCoord, _CgyySlotLookup> _slots = {};
  late final Set<int> extraTimeIds;
  late final Map<String, CgyyReserveAction> eligibleActions;

  _CgyySlotLookup? slotFor(
    CgyySpacePresentation space,
    CgyyTimePresentation time,
  ) =>
      _slots[(
        spaceId: space.spaceId,
        venueSiteId: space.venueSiteId,
        venueSpaceGroupId: space.venueSpaceGroupId,
        timeId: time.id,
      )];

  String? slotKey(CgyySpacePresentation space, CgyyTimePresentation time) {
    final lookup = slotFor(space, time);
    if (lookup == null || lookup.count != 1) return null;
    final action = lookup.detail?.action<CgyyReserveAction>();
    return action == null ? null : uiCgyyActionKey(action);
  }
}

typedef _CgyyCellStyles = ({
  BoxDecoration cellDecoration,
  TextStyle? headerBodyStyle,
  ButtonStyle selectedStyle,
  ButtonStyle allowedStyle,
  ButtonStyle disabledStyle,
  TextStyle? selectedTextStyle,
  TextStyle? unavailableTextStyle,
  Color surfaceColor,
});

typedef _CgyyTableLayout = ({
  double scale,
  double roomWidth,
  double rowHeight,
  double headerHeight,
});

typedef _CgyyTableData = ({
  CgyyDayPresentation day,
  _CgyyDayIndex dayIndex,
  List<CgyySpacePresentation> spaces,
  List<CgyyTimePresentation> times,
  Map<String, CgyyReserveAction> actions,
});

extension CgyyReservationTable on CgyyReservationFlowState {
  Map<String, CgyyReserveAction> get _actions =>
      _busy ? const {} : _eligibleActions;

  /// 不看加载状态的可预约集合，供“只看可预约”在切换期间保持表格稳定。
  Map<String, CgyyReserveAction> get _eligibleActions {
    final day = _day;
    if (day == null) return const {};
    return _indexFor(_view, day).eligibleActions;
  }

  _CgyyCellStyles _cellStyles(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final textTheme = theme.textTheme;
    return (
      cellDecoration: BoxDecoration(
        border: Border.all(color: colors.outlineVariant, width: .5),
      ),
      headerBodyStyle: textTheme.bodyMedium,
      selectedStyle: TextButton.styleFrom(
        padding: EdgeInsets.zero,
        shape: const RoundedRectangleBorder(),
        backgroundColor: colors.primary,
        foregroundColor: colors.onPrimary,
        disabledForegroundColor: colors.onSurfaceVariant,
      ),
      allowedStyle: TextButton.styleFrom(
        padding: EdgeInsets.zero,
        shape: const RoundedRectangleBorder(),
        backgroundColor: colors.primaryContainer,
        foregroundColor: colors.onPrimaryContainer,
        disabledForegroundColor: colors.onSurfaceVariant,
      ),
      disabledStyle: TextButton.styleFrom(
        padding: EdgeInsets.zero,
        shape: const RoundedRectangleBorder(),
        backgroundColor: colors.surface,
        foregroundColor: colors.onPrimaryContainer,
        disabledForegroundColor: colors.onSurfaceVariant,
      ),
      selectedTextStyle: textTheme.labelLarge?.copyWith(
        color: colors.onPrimary,
      ),
      unavailableTextStyle: textTheme.bodyMedium?.copyWith(
        color: colors.onSurfaceVariant,
      ),
      surfaceColor: colors.surface,
    );
  }

  Widget _cell(
    String label,
    double width,
    double height,
    _CgyyCellStyles styles, {
    Widget? child,
    TextAlign align = TextAlign.center,
  }) => Container(
    width: width,
    height: height,
    decoration: styles.cellDecoration,
    alignment: Alignment.center,
    padding: child == null
        ? const EdgeInsets.symmetric(horizontal: 8)
        : EdgeInsets.zero,
    child:
        child ??
        Tooltip(
          message: label,
          child: Text(
            label,
            textAlign: align,
            style: styles.headerBodyStyle,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
        ),
  );

  Widget _table(
    BuildContext context,
    FeatureSnapshot view,
    CgyyDayPresentation day,
    _CgyyDayIndex dayIndex,
    Map<String, CgyyReserveAction> actions,
  ) {
    if (day.spaces.isEmpty) {
      return UiStatePanel(
        compact: true,
        icon: Icons.meeting_room_outlined,
        title: widget.hangzhouVenue ? '暂无场地' : '暂无研讨室',
      );
    }
    final scale = MediaQuery.textScalerOf(context).scale(14) / 14;
    final rowHeight = 56 * scale;
    final headerHeight = 62 * scale;
    final allTimes = <CgyyTimePresentation>[
      ...day.timeSlots,
      for (final id in dayIndex.extraTimeIds)
        CgyyTimePresentation(
          id: id,
          beginTime: '',
          endTime: '',
          label: '时段 $id',
        ),
    ];
    final eligible = dayIndex.eligibleActions;
    bool open(CgyySpacePresentation space, CgyyTimePresentation time) {
      final key = dayIndex.slotKey(space, time);
      return key != null && eligible.containsKey(key);
    }

    final spaces = _onlyAvailable
        ? [
            for (final s in day.spaces)
              if (allTimes.any((t) => open(s, t))) s,
          ]
        : day.spaces;
    final times = _onlyAvailable
        ? [
            for (final t in allTimes)
              if (spaces.any((s) => open(s, t))) t,
          ]
        : allTimes;

    if (spaces.isEmpty && _busy) {
      return const Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [Spacer()],
      );
    }
    if (spaces.isEmpty) {
      // 与全应用一致的空状态：图标、说明和一个操作。
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (view.status == FeatureLoadStatus.stale && view.error != null)
            FriendlyErrorCard(error: view.error!, onRetry: widget.onRetry),
          Expanded(
            child: UiStatePanel(
              icon: Icons.event_busy_outlined,
              title: '这一天该楼层没有可预约时段',
              action: '显示全部时段',
              onAction: _showAll,
            ),
          ),
        ],
      );
    }

    final styles = _cellStyles(context);
    final layout = (
      scale: scale,
      roomWidth: 88 * scale,
      rowHeight: rowHeight,
      headerHeight: headerHeight,
    );
    final data = (
      day: day,
      dayIndex: dayIndex,
      spaces: spaces,
      times: times,
      actions: actions,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (view.status == FeatureLoadStatus.stale && view.error != null)
          FriendlyErrorCard(error: view.error!, onRetry: widget.onRetry),
        Expanded(
          child: LayoutBuilder(
            builder: (context, constraints) =>
                _tableGrid(constraints, layout, data, styles),
          ),
        ),
      ],
    );
  }

  Widget _tableGrid(
    BoxConstraints constraints,
    _CgyyTableLayout layout,
    _CgyyTableData data,
    _CgyyCellStyles styles,
  ) {
    final timeWidth = math.max(
      76 * layout.scale,
      (constraints.maxWidth - layout.roomWidth) /
          math.max(data.times.length, 1),
    );
    final bodyWidth = data.times.isEmpty
        ? math.max(0.0, constraints.maxWidth - layout.roomWidth)
        : data.times.length * timeWidth;
    final bodyHeight = math.max(
      0.0,
      constraints.maxHeight - layout.headerHeight,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _tableHeader(
          layout.roomWidth,
          timeWidth,
          layout.headerHeight,
          data.times,
          styles,
        ),
        Expanded(
          child: SingleChildScrollView(
            key: const ValueKey('cgyy-time-body-scroll'),
            controller: _bodyTimes,
            scrollDirection: Axis.horizontal,
            child: SizedBox(
              width: layout.roomWidth + bodyWidth,
              height: bodyHeight,
              child: CustomScrollView(
                key: const ValueKey('cgyy-room-rows'),
                slivers: [
                  SliverFixedExtentList.builder(
                    itemExtent: layout.rowHeight,
                    itemCount: data.spaces.length,
                    itemBuilder: (context, index) => _roomRow(
                      data.spaces[index],
                      data,
                      layout,
                      timeWidth,
                      styles,
                    ),
                  ),
                  if (data.times.isEmpty)
                    SliverToBoxAdapter(
                      child: Padding(
                        padding: EdgeInsets.fromLTRB(
                          layout.roomWidth + 16,
                          16,
                          16,
                          16,
                        ),
                        child: const Text('暂无时段'),
                      ),
                    ),
                  const SliverToBoxAdapter(child: SizedBox(height: 16)),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _tableHeader(
    double roomWidth,
    double timeWidth,
    double headerHeight,
    List<CgyyTimePresentation> times,
    _CgyyCellStyles styles,
  ) => Material(
    color: styles.surfaceColor,
    child: Row(
      children: [
        _cell(
          widget.hangzhouVenue ? '场地' : '研讨室',
          roomWidth,
          headerHeight,
          styles,
        ),
        Expanded(
          child: SingleChildScrollView(
            key: const ValueKey('cgyy-time-header-scroll'),
            controller: _headerTimes,
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                for (final time in times)
                  _cell(
                    time.beginTime.isEmpty
                        ? '${time.label}\n信息不完整'
                        : '${_clock(time.beginTime)}\n–${_clock(time.endTime)}',
                    timeWidth,
                    headerHeight,
                    styles,
                    // 整块居中、两行右对齐，起止时间末位对齐。
                    align: TextAlign.right,
                  ),
              ],
            ),
          ),
        ),
      ],
    ),
  );

  Widget _roomRow(
    CgyySpacePresentation space,
    _CgyyTableData data,
    _CgyyTableLayout layout,
    double timeWidth,
    _CgyyCellStyles styles,
  ) => Stack(
    children: [
      Row(
        children: [
          SizedBox(width: layout.roomWidth),
          for (final time in data.times)
            _cell(
              '',
              timeWidth,
              layout.rowHeight,
              styles,
              child: _slotCell(
                data.day,
                data.dayIndex,
                space,
                time,
                data.actions,
                styles,
              ),
            ),
        ],
      ),
      AnimatedBuilder(
        animation: _bodyTimes,
        builder: (context, child) => Transform.translate(
          offset: Offset(_bodyTimes.hasClients ? _bodyTimes.offset : 0, 0),
          child: child,
        ),
        child: Listener(
          behavior: HitTestBehavior.opaque,
          child: ColoredBox(
            color: styles.surfaceColor,
            child: _cell(
              space.spaceName,
              layout.roomWidth,
              layout.rowHeight,
              styles,
            ),
          ),
        ),
      ),
    ],
  );

  /// 表头分两行并去掉前导零，压缩列宽：08:00 → 8:00。
  static String _clock(String value) =>
      value.startsWith('0') && value.length > 4 ? value.substring(1) : value;

  Widget _slotCell(
    CgyyDayPresentation day,
    _CgyyDayIndex dayIndex,
    CgyySpacePresentation space,
    CgyyTimePresentation time,
    Map<String, CgyyReserveAction> actions,
    _CgyyCellStyles styles,
  ) {
    final lookup = dayIndex.slotFor(space, time);
    final detail = lookup?.count == 1 ? lookup!.detail : null;
    final candidate = detail?.action<CgyyReserveAction>();
    final key = candidate == null ? null : uiCgyyActionKey(candidate);
    final allowed = key != null && actions.containsKey(key);
    final selected = allowed && _selected.contains(key);
    final colors = Theme.of(context).colorScheme;
    // 杭州场馆按官网 `getReservationSpaceText`：管理员占用说明（如“教学使用”）优先；
    // 按人数预约（`reservationTotalNum > 1`）的场地显示“已约/总数”；其余已约满显示“已售”。
    final slot = detail?.presentation;
    final total = _day?.reservationTotalNum ?? 0;
    final capacity =
        widget.hangzhouVenue && total > 1 && slot is CgyySlotPresentation
        ? '${slot.alreadyNum ?? 0}/$total'
        : null;
    final note =
        !widget.hangzhouVenue || allowed || slot is! CgyySlotPresentation
        ? null
        : slot.adminRemark ??
              capacity ??
              (slot.reservationStatus == 4 ? '已售' : null);
    final status = selected
        ? '已选'
        : allowed
        ? (capacity == null ? '可预约' : '可预约 已约$capacity')
        : note ?? (lookup == null ? '无时段信息' : '不可预约');
    final toggle = allowed ? () => _toggleSlot(key, actions) : null;
    return Semantics(
      label:
          '${space.spaceName} ${day.reservationDate} ${time.beginTime}–${time.endTime} $status',
      button: true,
      enabled: allowed,
      selected: selected,
      onTap: toggle,
      excludeSemantics: true,
      child: SizedBox.expand(
        child: TextButton(
          style: selected
              ? styles.selectedStyle
              : allowed
              ? styles.allowedStyle
              : styles.disabledStyle,
          onPressed: toggle,
          child: selected
              ? Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(Icons.check, size: 18),
                    const SizedBox(width: 4),
                    Text('已选', style: styles.selectedTextStyle),
                  ],
                )
              : allowed
              ? capacity == null
                    ? const Icon(Icons.add, size: 20)
                    : Text(
                        capacity,
                        style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                          color: colors.onPrimaryContainer,
                        ),
                      )
              : status == '不可预约'
              ? const Icon(Icons.remove, size: 20)
              : Text(
                  status == '无时段信息' ? '—' : status,
                  style: styles.unavailableTextStyle,
                ),
        ),
      ),
    );
  }
}
