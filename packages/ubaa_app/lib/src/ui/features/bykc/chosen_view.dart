import 'dart:async';

import 'package:clock/clock.dart' show clock;
import 'package:flutter/material.dart';
import 'package:ubaa_app/domain.dart';

import '../../../store/resource_keys.dart';
import '../../../store/resource_slot.dart';
import '../../../store/resource_store.dart';
import '../../common/resource_page_scaffold.dart';
import '../../common/slot_visibility_scope.dart';
import '../../common/state_panel.dart';
import '../../shared/refresh.dart' show RefreshViewport;
import '../../shared/when.dart' show uiCampusNow, uiParseCampusTime;
import '../../theme.dart';
import '../../write_callbacks.dart' show BykcSignStarter;
import 'catalog_view.dart' show BykcCourseWriteRunner;
import 'chosen_card.dart';
import 'detail_actions.dart';
import 'display.dart';

/// 博雅已选课程列表：直接订阅 `CoreSlotId.bykcChosen`，并按签到边界定时复核。
class BykcChosenView extends StatefulWidget {
  const BykcChosenView({
    super.key,
    required this.store,
    required this.cacheEpoch,
    this.pendingCourseId,
    this.writeBusy = false,
    this.onOpenChosenDetail,
    this.onWrite,
    this.onSign,
    this.onRegisterRefresh,
    this.onSyncSlotChanged,
  });

  final ResourceStore store;
  final int cacheEpoch;
  final int? pendingCourseId;
  final bool writeBusy;
  final ValueChanged<BykcChosenCourse>? onOpenChosenDetail;
  final BykcCourseWriteRunner? onWrite;
  final BykcSignStarter? onSign;
  final ValueChanged<Future<void> Function()?>? onRegisterRefresh;
  final ValueChanged<ResourceSlot<dynamic>?>? onSyncSlotChanged;

  @override
  State<BykcChosenView> createState() => _BykcChosenViewState();
}

class _BykcChosenViewState extends State<BykcChosenView> {
  String _searchText = '';
  Timer? _signTimer;
  DateTime _checkedAt = uiCampusNow();
  bool _boundaryRefreshing = false;

  ResourceSlot<ReadResult<List<BykcChosenCourse>>> get _slot =>
      widget.store.bykcChosen;

  @override
  void initState() {
    super.initState();
    _slot.addListener(_onChanged);
    widget.onRegisterRefresh?.call(refresh);
    widget.onSyncSlotChanged?.call(_slot);
    _signTimer = Timer.periodic(const Duration(seconds: 5), (_) {
      unawaited(_refreshTimeBoundary());
    });
    unawaited(_ensureLoaded());
  }

  @override
  void didUpdateWidget(covariant BykcChosenView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.store, widget.store)) {
      oldWidget.store.bykcChosen.removeListener(_onChanged);
      widget.store.bykcChosen.addListener(_onChanged);
      widget.onSyncSlotChanged?.call(_slot);
      unawaited(_ensureLoaded());
    } else if (oldWidget.cacheEpoch != widget.cacheEpoch) {
      unawaited(refresh());
    }
    if (oldWidget.onRegisterRefresh != widget.onRegisterRefresh) {
      widget.onRegisterRefresh?.call(refresh);
    }
  }

  @override
  void dispose() {
    _signTimer?.cancel();
    _slot.removeListener(_onChanged);
    widget.onRegisterRefresh?.call(null);
    widget.onSyncSlotChanged?.call(null);
    super.dispose();
  }

  void _onChanged() {
    if (mounted) setState(() {});
  }

  Future<void> _ensureLoaded() {
    if (!_slot.value.hasData || _slot.isStale(clock.now())) {
      return widget.store.refreshCoreSlot(
        CoreSlotId.bykcChosen,
        userInitiated: false,
        forceRefresh: false,
      );
    }
    return Future<void>.value();
  }

  Future<void> refresh() => widget.store.refreshCoreSlot(
    CoreSlotId.bykcChosen,
    userInitiated: true,
    forceRefresh: true,
  );

  Future<bool> _refreshAfterWrite() async {
    await widget.store.refreshCoreSlot(
      CoreSlotId.bykcChosen,
      userInitiated: false,
      forceRefresh: true,
    );
    final state = _slot.value;
    return state.issue == null && state.data != null;
  }

  Future<void> _refreshTimeBoundary() async {
    if (!mounted ||
        _boundaryRefreshing ||
        widget.writeBusy ||
        widget.pendingCourseId != null ||
        !_slot.value.canExecuteWrites ||
        !TickerMode.of(context)) {
      return;
    }
    final courses = _slot.value.data?.data;
    if (courses == null || courses.isEmpty) return;
    // 上游签到时间是北京时间文本，与校园墙上时间比较，不随设备时区偏移。
    final now = uiCampusNow();
    final previous = _checkedAt;
    _checkedAt = now;
    bool crossed(String? raw, bool end) {
      final date = uiParseCampusTime(raw);
      if (date == null) return false;
      bool reached(DateTime time) =>
          end ? time.isAfter(date) : !time.isBefore(date);
      return reached(previous) != reached(now);
    }

    for (final course in courses) {
      final config = course.signConfig;
      if (config == null || course.courseId <= 0) continue;
      if (crossed(config.signStartDate, false) ||
          crossed(config.signEndDate, true) ||
          crossed(config.signOutStartDate, false) ||
          crossed(config.signOutEndDate, true)) {
        _boundaryRefreshing = true;
        try {
          await widget.store.refreshCoreSlot(
            CoreSlotId.bykcChosen,
            userInitiated: false,
            forceRefresh: true,
          );
        } finally {
          _boundaryRefreshing = false;
        }
        return;
      }
    }
  }

  List<BykcChosenCourse> _filtered(List<BykcChosenCourse> courses) {
    final query = _searchText.trim().toLowerCase();
    if (query.isEmpty) return courses;
    return courses
        .where(
          (course) => uiBykcChosenSearchValues(
            course,
          ).any((value) => value.toLowerCase().contains(query)),
        )
        .toList(growable: false);
  }

  @override
  Widget build(BuildContext context) {
    final state = _slot.value;
    return SlotVisibilityScope(
      slots: [_slot],
      child: ResourcePageScaffold<List<BykcChosenCourse>>(
        hasWriteActions: true,
        state: state,
        isEmpty: (courses) => courses.isEmpty,
        emptyTitle: '暂无已选博雅课程',
        emptyIcon: Icons.fact_check_outlined,
        writeBusy: widget.writeBusy,
        searchHint: '搜索已选课程',
        searchMemoryKey: 'bykc_chosen',
        onSearchChanged: (value) {
          if (_searchText != value) setState(() => _searchText = value);
        },
        onRetry: () => unawaited(refresh()),
        onRefresh: refresh,
        builder: (context, courses, scaffoldWritesEnabled) {
          final visible = _filtered(courses);
          if (visible.isEmpty) {
            return const RefreshViewport(
              child: UiStatePanel.noMatches(title: '没有匹配的已选课程'),
            );
          }
          final writesEnabled =
              scaffoldWritesEnabled &&
              widget.pendingCourseId == null &&
              !widget.writeBusy;
          final pending = widget.pendingCourseId != null;
          return ListView.separated(
            padding: UbaaTheme.pageInsets(context, top: 8),
            itemCount: visible.length,
            separatorBuilder: (_, _) => const SizedBox(height: 12),
            itemBuilder: (context, index) {
              final course = visible[index];
              return BykcChosenCard(
                course: course,
                action: bykcChosenCardAction(
                  course,
                  writesEnabled: writesEnabled,
                  pendingCourseId: widget.pendingCourseId,
                  onWrite: widget.onWrite == null
                      ? null
                      : (op, id) => widget.onWrite!(
                          op,
                          id,
                          refreshAfterWrite: _refreshAfterWrite,
                        ),
                  onSign: widget.onSign,
                ),
                onTap:
                    pending ||
                        course.courseId <= 0 ||
                        widget.onOpenChosenDetail == null
                    ? null
                    : () => widget.onOpenChosenDetail!(course),
              );
            },
          );
        },
      ),
    );
  }
}
