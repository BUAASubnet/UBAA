import 'dart:async';
import 'dart:math' as math;

import 'package:clock/clock.dart' show clock;
import 'package:flutter/material.dart';
import 'package:ubaa_app/domain.dart';

import '../../common/chip_strip.dart';
import '../../shared/app_bar_slot.dart' show UiAppBarPicker, UiAppBarSlot;
import '../../shared/dialogs/sheet.dart';
import '../../shared/place_memory.dart' show UiPlaceKeys, UiPlaceMemory;
import '../../shared/refresh.dart' show RefreshViewport;
import '../../shared/schedule_values.dart' show uiWeekdays;
import '../../theme.dart';
import 'detail_sheet.dart' show ClassroomOpenCallback;

typedef ClassroomQueryCallback =
    Future<void> Function({required int campus, required DateTime date});

/// 沿旧版楼栋分组和14节表格；只呈现已读取的原空闲令牌。
class ClassroomContent extends StatefulWidget {
  const ClassroomContent({
    super.key,
    required this.data,
    required this.campus,
    required this.date,
    this.searchQuery = '',
    this.onChangeQuery,
    this.onOpenRoom,
  });

  final BridgeClassroomQuery data;
  final int campus;
  final DateTime date;
  final String searchQuery;
  final ClassroomQueryCallback? onChangeQuery;
  final ClassroomOpenCallback? onOpenRoom;

  @override
  State<ClassroomContent> createState() => _ClassroomContentState();
}

class _ClassroomContentState extends State<ClassroomContent> {
  final _horizontal = ScrollController();
  String? _selectedBuilding;
  bool _freeNow = false;
  bool _restored = false;
  late List<(String floorName, ClassroomInfo room)> _allEntries;
  late List<String> _availableBuildings;

  void _indexData(BridgeClassroomQuery data) {
    _allEntries = [
      for (final floor in data.floors)
        for (final room in floor.rooms) (floor.name, room),
    ];
    _availableBuildings = _allEntries.map((entry) => entry.$1).toSet().toList()
      ..sort();
  }

  /// 首次有数据时同步恢复上次的楼栋选择，避免先渲染全量再闪烁到已筛选态。
  void _restore(List<String> buildings) {
    if (_restored || buildings.isEmpty) return;
    _restored = true;
    final building = UiPlaceMemory.read(context, UiPlaceKeys.classroomBuilding);
    if (building != null && buildings.contains(building)) {
      _selectedBuilding = building;
    }
  }

  @override
  void initState() {
    super.initState();
    _indexData(widget.data);
  }

  void _selectBuilding(String? building) {
    setState(() => _selectedBuilding = building);
    UiPlaceMemory.write(context, UiPlaceKeys.classroomBuilding, building ?? '');
  }

  @override
  void didUpdateWidget(covariant ClassroomContent oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.data, widget.data)) {
      _indexData(widget.data);
    }
    if (oldWidget.campus != widget.campus ||
        !_sameDay(oldWidget.date, widget.date)) {
      _selectedBuilding = null;
    }
  }

  @override
  void dispose() {
    _horizontal.dispose();
    super.dispose();
  }

  Future<void> _pickDate(BuildContext context) async {
    final selected = await showDatePicker(
      context: context,
      initialDate: widget.date,
      firstDate: DateTime(1),
      lastDate: DateTime(9999, 12, 31),
      helpText: '选择查询日期',
      cancelText: '取消',
      confirmText: '确定',
    );
    if (selected == null || !mounted) return;
    setState(() => _selectedBuilding = null);
    final callback = widget.onChangeQuery;
    if (callback != null) {
      unawaited(callback(campus: widget.campus, date: selected));
    }
  }

  // 表格可横滚，来源与楼栋标题始终留在可视宽度内。
  Widget _fixedColumn(double width, Widget child) => Align(
    alignment: Alignment.centerLeft,
    child: AnimatedBuilder(
      animation: _horizontal,
      child: SizedBox(width: width, child: child),
      builder: (context, child) => Transform.translate(
        offset: Offset(_horizontal.hasClients ? _horizontal.offset : 0, 0),
        child: child,
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final campus = widget.campus;
    final dateObj = widget.date;
    final now = clock.now();
    final queryDate =
        '${dateObj.year == now.year ? '' : '${dateObj.year}年'}${dateObj.month}月${dateObj.day}日 ${uiWeekdays[dateObj.weekday - 1].replaceFirst('星期', '周')}';
    final formattedDate = uiClassroomFormatDate(dateObj);

    final allEntries = _allEntries;
    final availableBuildings = _availableBuildings;
    _restore(availableBuildings);

    // 只有查询当天才有“当前节次”；课间指向下一节。
    final campusNow = homeCampusTime(clock.now());
    final current = _sameDay(dateObj, campusNow)
        ? _currentSection(campusNow)
        : null;
    final freeNow = _freeNow && current != null;

    final query = widget.searchQuery.trim().toLowerCase();
    final campusLabel = uiClassroomCampusName(campus).toLowerCase();
    final filteredEntries = allEntries
        .where((entry) {
          final (floorName, room) = entry;
          if (_selectedBuilding != null && floorName != _selectedBuilding) {
            return false;
          }
          if (freeNow && !room.sectionTokens.contains('$current')) {
            return false;
          }
          if (query.isEmpty) return true;
          return room.name.toLowerCase().contains(query) ||
              floorName.toLowerCase().contains(query) ||
              room.availableSections.toLowerCase().contains(query) ||
              room.id.toLowerCase().contains(query) ||
              room.floorId.toLowerCase().contains(query) ||
              campusLabel.contains(query);
        })
        .toList(growable: false);

    final gutter = UbaaTheme.pagePadding(MediaQuery.sizeOf(context).width);
    final colors = Theme.of(context).colorScheme;
    final availableColor = Color.lerp(
      colors.surface,
      UbaaTheme.success(colors),
      colors.brightness == Brightness.dark ? .5 : .3,
    )!;
    _publishCampusPicker(context, campus, dateObj);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _buildFilters(context, queryDate, availableBuildings, current),
        Expanded(
          child: filteredEntries.isEmpty
              ? const RefreshViewport(child: Center(child: Text('没有匹配的教室')))
              : LayoutBuilder(
                  builder: (context, constraints) => _buildTable(
                    context,
                    constraints,
                    gutter,
                    availableColor,
                    current,
                    campus,
                    dateObj,
                    formattedDate,
                    filteredEntries,
                  ),
                ),
        ),
      ],
    );
  }

  void _publishCampusPicker(
    BuildContext context,
    int campus,
    DateTime dateObj,
  ) {
    UiAppBarSlot.publish(
      context,
      FeatureId.classroom,
      UiAppBarPicker<int>(
        key: const ValueKey('classroom-campus'),
        tooltip: '切换校区',
        value: campus,
        options: [
          for (final c in const [1, 2, 3]) (c, uiClassroomCampusName(c)),
        ],
        onSelected: widget.onChangeQuery == null
            ? null
            : (newCampus) {
                if (!mounted) return;
                setState(() => _selectedBuilding = null);
                UiPlaceMemory.write(
                  context,
                  UiPlaceKeys.classroomCampus,
                  '$newCampus',
                );
                final callback = widget.onChangeQuery;
                if (callback != null) {
                  unawaited(callback(campus: newCampus, date: dateObj));
                }
              },
      ),
    );
  }

  Widget _buildFilters(
    BuildContext context,
    String queryDate,
    List<String> availableBuildings,
    int? current,
  ) {
    return Padding(
      padding: UbaaTheme.pageInsets(context, top: 4, bottom: 4),
      child: UiChipStrip(
        spacing: 8,
        bleed: true,
        children: [
          // 与楼栋芯片同高，避免一行内高低不齐。
          ActionChip(
            avatar: const Icon(Icons.date_range, size: 18),
            label: Text(queryDate),
            onPressed: widget.onChangeQuery == null
                ? null
                : () => _pickDate(context),
          ),
          if (current != null)
            FilterChip(
              label: const Text('此刻空闲'),
              selected: _freeNow,
              onSelected: (value) => setState(() => _freeNow = value),
            ),
          for (final building in availableBuildings)
            FilterChip(
              label: Text(building),
              selected: _selectedBuilding == building,
              onSelected: (selected) =>
                  _selectBuilding(selected ? building : null),
            ),
        ],
      ),
    );
  }

  Widget _buildTable(
    BuildContext context,
    BoxConstraints constraints,
    double gutter,
    Color availableColor,
    int? current,
    int campus,
    DateTime dateObj,
    String formattedDate,
    List<(String floorName, ClassroomInfo room)> filteredEntries,
  ) {
    final scale = MediaQuery.textScalerOf(context).scale(11) / 11;
    final visibleWidth = math.max(0.0, constraints.maxWidth - gutter * 2);
    final width = math.max(visibleWidth, 324 * scale);
    final rowHeight = 44 * scale;
    final groups = <String, List<(int, String, ClassroomInfo)>>{};
    for (final (index, entry) in filteredEntries.indexed) {
      final (floorName, room) = entry;
      (groups[floorName] ??= []).add((index, floorName, room));
    }
    final entries = <({String? group, (int, String, ClassroomInfo)? item})>[
      for (final group in groups.entries) ...[
        (group: group.key, item: null),
        for (final item in group.value) (group: null, item: item),
      ],
    ];
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: gutter),
      child: Scrollbar(
        controller: _horizontal,
        thumbVisibility: width > visibleWidth,
        notificationPredicate: (notification) =>
            notification.metrics.axis == Axis.horizontal,
        child: SingleChildScrollView(
          controller: _horizontal,
          scrollDirection: Axis.horizontal,
          child: SizedBox(
            width: width,
            height: constraints.maxHeight,
            child: CustomScrollView(
              key: const ValueKey('classroom-table-scroll'),
              slivers: [
                SliverToBoxAdapter(
                  child: _buildLegend(
                    context,
                    visibleWidth,
                    current,
                    availableColor,
                  ),
                ),
                SliverPersistentHeader(
                  pinned: true,
                  delegate: _ClassroomTableHeader(
                    height: 40 * scale,
                    controller: _horizontal,
                    nameWidth: width * 22 / 162,
                    theme: Theme.of(context),
                    current: current,
                  ),
                ),
                SliverList.builder(
                  itemCount: entries.length,
                  itemBuilder: (context, index) {
                    final entry = entries[index];
                    if (entry.group case final name?) {
                      return _buildGroupTitle(context, visibleWidth, name);
                    }
                    final (rowIndex, floorName, room) = entry.item!;
                    return _buildRoomRow(
                      context,
                      rowIndex,
                      floorName,
                      room,
                      rowHeight,
                      width,
                      current,
                      availableColor,
                      campus,
                      dateObj,
                      formattedDate,
                    );
                  },
                ),
                const SliverToBoxAdapter(child: SizedBox(height: 16)),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildLegend(
    BuildContext context,
    double visibleWidth,
    int? current,
    Color availableColor,
  ) {
    return _fixedColumn(
      visibleWidth,
      Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Wrap(
          spacing: 12,
          runSpacing: 4,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(width: 12, height: 12, color: availableColor),
                const SizedBox(width: 4),
                Text('空闲', style: Theme.of(context).textTheme.labelSmall),
              ],
            ),
            if (current != null)
              Text(
                '当前第 $current 节',
                style: Theme.of(context).textTheme.labelSmall?.copyWith(
                  color: Theme.of(context).colorScheme.primary,
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildGroupTitle(
    BuildContext context,
    double visibleWidth,
    String name,
  ) {
    return _fixedColumn(
      visibleWidth,
      Padding(
        padding: const EdgeInsets.symmetric(vertical: 12),
        // 与作业等列表的分组标题一致：左对齐的次要色小标题，不像可点的芯片。
        child: Text(
          name.isEmpty ? '楼栋未说明' : name,
          style: Theme.of(context).textTheme.titleSmall?.copyWith(
            fontWeight: FontWeight.w500,
            color: Theme.of(context).colorScheme.onSurfaceVariant,
          ),
        ),
      ),
    );
  }

  Widget _buildRoomRow(
    BuildContext context,
    int rowIndex,
    String floorName,
    ClassroomInfo room,
    double rowHeight,
    double width,
    int? current,
    Color availableColor,
    int campus,
    DateTime queryDateObj,
    String formattedDate,
  ) {
    final free = room.sectionTokens
        .map(int.tryParse)
        .whereType<int>()
        .where((n) => n >= 1 && n <= 14)
        .toSet();
    void openRoom() {
      final callback = widget.onOpenRoom;
      if (callback != null) {
        callback(
          campus: campus,
          floorName: floorName,
          room: room,
          date: queryDateObj,
        );
        return;
      }
      unawaited(
        _showClassroomDetails(
          context,
          campus: campus,
          floorName: floorName,
          room: room,
          queryDate: formattedDate,
        ),
      );
    }

    return SizedBox(
      key: ValueKey('classroom-row-$rowIndex'),
      height: rowHeight,
      child: Stack(
        children: [
          _buildSectionCells(context, free, current),
          _buildAvailabilityBars(free, availableColor),
          Positioned.fill(
            left: width * 22 / 162,
            child: Material(
              type: MaterialType.transparency,
              child: InkWell(
                key: ValueKey('classroom-row-tap-$rowIndex'),
                excludeFromSemantics: true,
                onTap: openRoom,
              ),
            ),
          ),
          _ClassroomPinnedName(
            controller: _horizontal,
            width: width * 22 / 162,
            child: _ClassroomCell(
              child: InkWell(
                onTap: openRoom,
                child: Center(
                  child: Text(
                    room.name,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 11,
                      height: 12 / 11,
                      color: Theme.of(context).colorScheme.primary,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSectionCells(BuildContext context, Set<int> free, int? current) {
    return Row(
      children: [
        const Expanded(flex: 22, child: SizedBox()),
        for (var section = 1; section <= 14; section++)
          Expanded(
            flex: 10,
            child: Semantics(
              container: true,
              label: '第$section节${free.contains(section) ? '空闲' : '未列为空闲'}',
              child: _ClassroomCell(
                color: section == current
                    ? Theme.of(
                        context,
                      ).colorScheme.primary.withValues(alpha: .06)
                    : null,
              ),
            ),
          ),
      ],
    );
  }

  Widget _buildAvailabilityBars(Set<int> free, Color availableColor) {
    return Positioned.fill(
      child: ExcludeSemantics(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Expanded(flex: 22, child: SizedBox()),
            for (final run in _classroomRuns(free))
              Expanded(
                flex: 10 * run.length,
                child: run.free
                    ? Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 2,
                          vertical: 11,
                        ),
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            color: availableColor,
                            borderRadius: BorderRadius.circular(8),
                          ),
                        ),
                      )
                    : const SizedBox(),
              ),
          ],
        ),
      ),
    );
  }
}

bool _sameDay(DateTime a, DateTime b) =>
    a.year == b.year && a.month == b.month && a.day == b.day;

String uiClassroomFormatDate(DateTime date) =>
    '${date.year.toString().padLeft(4, '0')}-'
    '${date.month.toString().padLeft(2, '0')}-'
    '${date.day.toString().padLeft(2, '0')}';

/// 1–14 节按是否空闲切成连续段。
List<({bool free, int length})> _classroomRuns(Set<int> free) {
  final runs = <({bool free, int length})>[];
  for (var section = 1; section <= 14; section++) {
    final isFree = free.contains(section);
    if (runs.isNotEmpty && runs.last.free == isFree) {
      runs.last = (free: isFree, length: runs.last.length + 1);
    } else {
      runs.add((free: isFree, length: 1));
    }
  }
  return runs;
}

class _ClassroomCell extends StatelessWidget {
  const _ClassroomCell({this.child, this.color});
  final Widget? child;
  final Color? color;
  @override
  Widget build(BuildContext context) => Container(
    height: double.infinity,
    decoration: BoxDecoration(
      color: color,
      border: Border.all(
        color: Theme.of(
          context,
        ).colorScheme.outlineVariant.withValues(alpha: .45),
        width: .5,
      ),
    ),
    child: child,
  );
}

class _ClassroomPinnedName extends StatelessWidget {
  const _ClassroomPinnedName({
    required this.controller,
    required this.width,
    required this.child,
  });
  final ScrollController controller;
  final double width;
  final Widget child;
  @override
  Widget build(BuildContext context) => Positioned(
    left: 0,
    top: 0,
    bottom: 0,
    width: width,
    child: AnimatedBuilder(
      animation: controller,
      builder: (context, child) => Transform.translate(
        offset: Offset(controller.hasClients ? controller.offset : 0, 0),
        child: child,
      ),
      child: ColoredBox(
        color: Theme.of(context).colorScheme.surface,
        child: child,
      ),
    ),
  );
}

class _ClassroomTableHeader extends SliverPersistentHeaderDelegate {
  _ClassroomTableHeader({
    required this.height,
    required this.theme,
    required this.controller,
    required this.nameWidth,
    this.current,
  });
  final double height, nameWidth;
  final int? current;
  final ThemeData theme;
  final ScrollController controller;
  @override
  double get minExtent => height;
  @override
  double get maxExtent => height;
  Widget _label(String text, {bool highlight = false}) => _ClassroomCell(
    color: highlight ? theme.colorScheme.primary : null,
    child: Center(
      child: Text(
        text,
        style: TextStyle(
          fontSize: 10,
          fontWeight: FontWeight.w500,
          color: highlight
              ? theme.colorScheme.onPrimary
              : theme.colorScheme.onSurfaceVariant,
        ),
      ),
    ),
  );
  @override
  Widget build(
    BuildContext context,
    double shrinkOffset,
    bool overlapsContent,
  ) => Material(
    color: theme.colorScheme.surface,
    child: Stack(
      children: [
        Row(
          children: [
            const Expanded(flex: 22, child: SizedBox()),
            for (var section = 1; section <= 14; section++)
              Expanded(
                flex: 10,
                child: _label('$section', highlight: section == current),
              ),
          ],
        ),
        _ClassroomPinnedName(
          controller: controller,
          width: nameWidth,
          child: _label('教室'),
        ),
      ],
    ),
  );
  @override
  bool shouldRebuild(_ClassroomTableHeader oldDelegate) =>
      height != oldDelegate.height ||
      nameWidth != oldDelegate.nameWidth ||
      theme != oldDelegate.theme ||
      controller != oldDelegate.controller ||
      current != oldDelegate.current;
}

String uiClassroomCampusName(int campus) => switch (campus) {
  1 => '学院路',
  2 => '沙河',
  3 => '杭州',
  _ => '校区 $campus',
};

Future<void> _showClassroomDetails(
  BuildContext context, {
  required int campus,
  required String floorName,
  required ClassroomInfo room,
  required String queryDate,
}) {
  return showUiSheet<void>(
    context,
    builder: (context) => UiSheetBody(
      title: room.name,
      subtitle: [
        uiClassroomCampusName(campus),
        if (floorName.trim().isNotEmpty) floorName,
      ].join(' · ').ifEmptyNull,
      children: [
        UiInfoRow(
          icon: Icons.schedule_outlined,
          text: room.availableSections.isEmpty ? '未提供' : room.availableSections,
          label: '空闲节次',
        ),
        UiInfoRow(icon: Icons.event_outlined, text: queryDate),
        if (floorName.trim().isNotEmpty)
          UiInfoRow(icon: Icons.info_outline, text: floorName, label: '楼层'),
      ],
    ),
  );
}

extension on String {
  String? get ifEmptyNull => isEmpty ? null : this;
}

final _classroomTimes = scheduleSectionTimes(courses: const []);

final _classroomHmPattern = RegExp(r'^(\d{1,2}):(\d{2})');

/// 当前所在节次；课间返回下一节，晚于最后一节返回 null。
int? _currentSection(DateTime now) {
  int? minutes(String? value) {
    final match = _classroomHmPattern.firstMatch(value ?? '');
    if (match == null) return null;
    return int.parse(match[1]!) * 60 + int.parse(match[2]!);
  }

  final current = now.hour * 60 + now.minute;
  for (final time in _classroomTimes) {
    final end = minutes(time.end);
    if (end != null && current <= end) return time.section;
  }
  return null;
}
