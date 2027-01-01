import 'dart:async';

import 'package:clock/clock.dart' show clock;
import 'package:flutter/material.dart';
import 'package:ubaa_app/domain.dart';

import '../../../store/resource_keys.dart';
import '../../../store/resource_slot.dart';
import '../../../store/resource_store.dart';
import '../../common/resource_page_scaffold.dart';
import '../../common/slot_visibility_scope.dart';
import '../../shared/app_bar_slot.dart' show UiAppBarPicker, UiAppBarSlot;
import '../../shared/place_memory.dart' show UiPlaceKeys, UiPlaceMemory;
import 'content.dart';
import 'detail_sheet.dart' show showClassroomDetailSheet;

/// 空教室类型化页面：直接订阅 `ClassroomsKey` 动态槽位，独立持有校区/日期/搜索状态。
class ClassroomPage extends StatefulWidget {
  const ClassroomPage({
    super.key,
    required this.store,
    this.initialCampus,
    this.initialDate,
    this.onRegisterRefresh,
    this.onSyncSlotChanged,
  });

  final ResourceStore store;
  final int? initialCampus;
  final DateTime? initialDate;
  final ValueChanged<Future<void> Function()?>? onRegisterRefresh;
  final ValueChanged<ResourceSlot<dynamic>?>? onSyncSlotChanged;

  @override
  State<ClassroomPage> createState() => _ClassroomPageState();
}

class _ClassroomPageState extends State<ClassroomPage> {
  late int _campus;
  late DateTime _date;
  String _searchText = '';
  bool _initialized = false;
  late ResourceSlot<ReadResult<BridgeClassroomQuery>> _slot;

  ClassroomsKey get _key =>
      ClassroomsKey(campus: _campus, date: uiClassroomFormatDate(_date));

  @override
  void initState() {
    super.initState();
    final today = homeCampusTime(clock.now());
    _campus = widget.initialCampus ?? 1;
    _date = widget.initialDate ?? DateTime(today.year, today.month, today.day);
    widget.onRegisterRefresh?.call(_refresh);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_initialized) {
      _initialized = true;
      if (widget.initialCampus == null) {
        final remembered = int.tryParse(
          UiPlaceMemory.read(context, UiPlaceKeys.classroomCampus) ?? '',
        );
        if (remembered != null && const {1, 2, 3}.contains(remembered)) {
          _campus = remembered;
        }
      }
      _slot = widget.store.dynamicSlot<ReadResult<BridgeClassroomQuery>>(_key);
      widget.onSyncSlotChanged?.call(_slot);
      unawaited(_ensureLoaded());
    }
  }

  @override
  void didUpdateWidget(covariant ClassroomPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.store, widget.store)) {
      _slot = widget.store.dynamicSlot<ReadResult<BridgeClassroomQuery>>(_key);
      widget.onSyncSlotChanged?.call(_slot);
      unawaited(_ensureLoaded());
    }
  }

  @override
  void dispose() {
    widget.onRegisterRefresh?.call(null);
    widget.onSyncSlotChanged?.call(null);
    super.dispose();
  }

  Future<void> _ensureLoaded() {
    final state = _slot.value;
    if (!state.hasData || _slot.isStale(clock.now())) {
      return widget.store.refreshDynamicSlot<ReadResult<BridgeClassroomQuery>>(
        _key,
        userInitiated: false,
        forceRefresh: false,
      );
    }
    return Future<void>.value();
  }

  Future<void> _refresh() =>
      widget.store.refreshDynamicSlot<ReadResult<BridgeClassroomQuery>>(
        _key,
        userInitiated: true,
        forceRefresh: true,
      );

  Future<void> _changeQuery({required int campus, required DateTime date}) {
    final normalized = DateTime(date.year, date.month, date.day);
    setState(() {
      _campus = campus;
      _date = normalized;
      _slot = widget.store.dynamicSlot<ReadResult<BridgeClassroomQuery>>(_key);
    });
    widget.onSyncSlotChanged?.call(_slot);
    return _ensureLoaded();
  }

  void _publishFallbackCampusPicker(BuildContext context) {
    UiAppBarSlot.publish(
      context,
      FeatureId.classroom,
      UiAppBarPicker<int>(
        key: const ValueKey('classroom-campus'),
        tooltip: '切换校区',
        value: _campus,
        options: [
          for (final c in const [1, 2, 3]) (c, uiClassroomCampusName(c)),
        ],
        onSelected: (newCampus) {
          UiPlaceMemory.write(
            context,
            UiPlaceKeys.classroomCampus,
            '$newCampus',
          );
          unawaited(_changeQuery(campus: newCampus, date: _date));
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return SlotVisibilityScope(
      slots: [_slot],
      child:
          ValueListenableBuilder<SlotState<ReadResult<BridgeClassroomQuery>>>(
            valueListenable: _slot,
            builder: (context, state, _) {
              final hasRooms =
                  state.data?.data.floors.any(
                    (floor) => floor.rooms.isNotEmpty,
                  ) ??
                  false;
              if (!hasRooms) {
                _publishFallbackCampusPicker(context);
              }
              return ResourcePageScaffold<BridgeClassroomQuery>(
                state: state,
                isEmpty: (data) =>
                    data.floors.every((floor) => floor.rooms.isEmpty),
                emptyTitle: '暂无空教室查询数据',
                emptyIcon: Icons.meeting_room_outlined,
                searchHint: '搜索教室或楼栋',
                searchMemoryKey: 'classroom',
                onSearchChanged: (value) {
                  if (_searchText != value) setState(() => _searchText = value);
                },
                onRetry: () => unawaited(_refresh()),
                onRefresh: _refresh,
                builder: (context, data, _) => ClassroomContent(
                  data: data,
                  campus: _campus,
                  date: _date,
                  searchQuery: _searchText,
                  onChangeQuery: _changeQuery,
                  onOpenRoom:
                      ({
                        required int campus,
                        required String floorName,
                        required ClassroomInfo room,
                        required DateTime date,
                      }) => unawaited(
                        showClassroomDetailSheet(
                          context,
                          store: widget.store,
                          campus: campus,
                          floorName: floorName,
                          room: room,
                          initialDate: date,
                        ),
                      ),
                ),
              );
            },
          ),
    );
  }
}
