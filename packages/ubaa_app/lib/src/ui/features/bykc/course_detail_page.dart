import 'dart:async';

import 'package:clock/clock.dart' show clock;
import 'package:flutter/material.dart';
import 'package:ubaa_app/domain.dart';

import '../../../store/resource_keys.dart';
import '../../../store/resource_slot.dart';
import '../../../store/resource_store.dart';
import '../../common/resource_page_scaffold.dart';
import '../../common/slot_visibility_scope.dart';
import '../../shared/loading.dart' show LoadingPlaceholder;
import '../../shared/when.dart' show uiCampusNow, uiParseCampusTime;
import '../../theme.dart';
import '../../write_callbacks.dart' show BykcSignStarter;
import 'agenda_conflicts.dart';
import 'catalog_view.dart' show BykcCourseWriteRunner;
import 'detail_cards.dart';
import 'display.dart';
import 'section.dart';
import 'supplement.dart' show BykcCourseImageLoader, BykcCourseImageSaver;

/// 博雅单门课程详情页：直接订阅 `BykcCourseDetailKey(courseId, full: true)`。
class BykcCourseDetailPage extends StatefulWidget {
  const BykcCourseDetailPage({
    super.key,
    required this.store,
    required this.cacheEpoch,
    required this.courseId,
    this.previewItem,
    this.visible = true,
    this.agenda,
    this.pendingCourseId,
    this.writeBusy = false,
    this.onOpenChosenList,
    this.onWrite,
    this.onLoadImage,
    this.onSaveImage,
    this.onRegisterRefresh,
    this.onSyncSlotChanged,
  });

  final ResourceStore store;
  final int cacheEpoch;
  final int courseId;
  final BykcCourseCatalogItem? previewItem;
  final bool visible;
  final BykcAgendaContext? agenda;
  final int? pendingCourseId;
  final bool writeBusy;
  final VoidCallback? onOpenChosenList;
  final BykcCourseWriteRunner? onWrite;
  final BykcCourseImageLoader? onLoadImage;
  final BykcCourseImageSaver? onSaveImage;
  final ValueChanged<Future<void> Function()?>? onRegisterRefresh;
  final ValueChanged<ResourceSlot<dynamic>?>? onSyncSlotChanged;

  @override
  State<BykcCourseDetailPage> createState() => _BykcCourseDetailPageState();
}

class _BykcCourseDetailPageState extends State<BykcCourseDetailPage> {
  late ResourceSlot<ReadResult<BykcCourseFullDetail>> _slot;

  BykcCourseDetailKey get _key =>
      BykcCourseDetailKey(courseId: widget.courseId, full: true);

  @override
  void initState() {
    super.initState();
    _slot = widget.store.dynamicSlot<ReadResult<BykcCourseFullDetail>>(_key);
    _slot.addListener(_onChanged);
    widget.onRegisterRefresh?.call(refresh);
    widget.onSyncSlotChanged?.call(_slot);
    unawaited(_ensureLoaded());
  }

  @override
  void didUpdateWidget(covariant BykcCourseDetailPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.store, widget.store) ||
        oldWidget.courseId != widget.courseId ||
        oldWidget.cacheEpoch != widget.cacheEpoch) {
      final next = widget.store.dynamicSlot<ReadResult<BykcCourseFullDetail>>(
        _key,
      );
      if (!identical(_slot, next)) {
        _slot.removeListener(_onChanged);
        _slot = next;
        _slot.addListener(_onChanged);
        widget.onSyncSlotChanged?.call(_slot);
      }
      unawaited(refresh());
    }
    if (oldWidget.onRegisterRefresh != widget.onRegisterRefresh) {
      widget.onRegisterRefresh?.call(refresh);
    }
  }

  @override
  void dispose() {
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
      return widget.store.refreshDynamicSlot<ReadResult<BykcCourseFullDetail>>(
        _key,
        userInitiated: false,
        forceRefresh: false,
      );
    }
    return Future<void>.value();
  }

  Future<void> refresh() =>
      widget.store.refreshDynamicSlot<ReadResult<BykcCourseFullDetail>>(
        _key,
        userInitiated: true,
        forceRefresh: true,
      );

  Future<bool> _refreshAfterWrite() async {
    await widget.store.refreshDynamicSlot<ReadResult<BykcCourseFullDetail>>(
      _key,
      userInitiated: false,
      forceRefresh: true,
    );
    final state = _slot.value;
    return state.issue == null && state.data != null;
  }

  @override
  Widget build(BuildContext context) {
    final state = _slot.value;
    final preview = state.data == null && state.isBusy
        ? widget.previewItem
        : null;
    return SlotVisibilityScope(
      slots: [_slot],
      child: ResourcePageScaffold<BykcCourseFullDetail>(
        hasWriteActions: true,
        state: state,
        isEmpty: (detail) => detail.course.course.id <= 0,
        emptyTitle: '暂无课程详情',
        emptyIcon: Icons.school_outlined,
        writeBusy: widget.writeBusy,
        loadingPlaceholder: preview == null
            ? null
            : Padding(
                padding: UbaaTheme.pageInsets(context, top: 8),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    BykcSection(preview.course.courseName, [
                      BykcStatusChip(uiBykcDisplayStatus(preview.course)),
                      ...bykcCourseCountLines(preview.course),
                    ]),
                    const SizedBox(height: 12),
                    const LoadingPlaceholder(compact: true),
                  ],
                ),
              ),
        onRetry: () => unawaited(refresh()),
        onRefresh: refresh,
        builder: (context, detail, scaffoldWritesEnabled) => BykcAgendaGuard(
          agenda: widget.agenda,
          courses: [detail.course.course],
          hideConflicts: false,
          visible: widget.visible,
          onWrite: widget.onWrite == null
              ? null
              : (op, id) => widget.onWrite!(
                  op,
                  id,
                  refreshAfterWrite: _refreshAfterWrite,
                ),
          builder: (_, checkingSelection, guardedWrite) => ListView(
            padding: UbaaTheme.pageInsets(context, top: 8),
            children: [
              BykcCourseDetailContent(
                detail: detail,
                writesEnabled:
                    scaffoldWritesEnabled &&
                    widget.pendingCourseId == null &&
                    !widget.writeBusy &&
                    !checkingSelection,
                pendingCourseId: widget.pendingCourseId,
                onOpenChosen: widget.onOpenChosenList,
                onWrite: guardedWrite,
                onLoadImage: widget.onLoadImage,
                onSaveImage: widget.onSaveImage,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 博雅已选课程详情页：直接订阅 `BykcChosenDetailKey(courseId)`，按签到边界定时复核。
class BykcChosenDetailPage extends StatefulWidget {
  const BykcChosenDetailPage({
    super.key,
    required this.store,
    required this.cacheEpoch,
    required this.courseId,
    this.recordId,
    this.pendingCourseId,
    this.writeBusy = false,
    this.onWrite,
    this.onSign,
    this.onLoadImage,
    this.onSaveImage,
    this.onRegisterRefresh,
    this.onSyncSlotChanged,
  });

  final ResourceStore store;
  final int cacheEpoch;
  final int courseId;
  final int? recordId;
  final int? pendingCourseId;
  final bool writeBusy;
  final BykcCourseWriteRunner? onWrite;
  final BykcSignStarter? onSign;
  final BykcCourseImageLoader? onLoadImage;
  final BykcCourseImageSaver? onSaveImage;
  final ValueChanged<Future<void> Function()?>? onRegisterRefresh;
  final ValueChanged<ResourceSlot<dynamic>?>? onSyncSlotChanged;

  @override
  State<BykcChosenDetailPage> createState() => _BykcChosenDetailPageState();
}

class _BykcChosenDetailPageState extends State<BykcChosenDetailPage> {
  static const _incompleteDetailError = UiError(
    code: UbaaErrorCode.upstreamChanged,
    title: '详情读取失败',
    message: '详情未加载，请刷新。',
    retryable: true,
  );

  late ResourceSlot<ReadResult<(BykcChosenCourse?, BykcCourseFullDetail?)>>
  _slot;
  Timer? _signTimer;
  DateTime _checkedAt = uiCampusNow();
  bool _boundaryRefreshing = false;

  BykcChosenDetailKey get _key => BykcChosenDetailKey(widget.courseId);

  @override
  void initState() {
    super.initState();
    _slot = widget.store
        .dynamicSlot<ReadResult<(BykcChosenCourse?, BykcCourseFullDetail?)>>(
          _key,
        );
    _slot.addListener(_onChanged);
    widget.onRegisterRefresh?.call(refresh);
    widget.onSyncSlotChanged?.call(_slot);
    _signTimer = Timer.periodic(const Duration(seconds: 5), (_) {
      unawaited(_refreshTimeBoundary());
    });
    unawaited(_ensureLoaded());
  }

  @override
  void didUpdateWidget(covariant BykcChosenDetailPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.store, widget.store) ||
        oldWidget.courseId != widget.courseId ||
        oldWidget.cacheEpoch != widget.cacheEpoch) {
      final next = widget.store
          .dynamicSlot<ReadResult<(BykcChosenCourse?, BykcCourseFullDetail?)>>(
            _key,
          );
      if (!identical(_slot, next)) {
        _slot.removeListener(_onChanged);
        _slot = next;
        _slot.addListener(_onChanged);
        widget.onSyncSlotChanged?.call(_slot);
      }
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
      return widget.store.refreshDynamicSlot<
        ReadResult<(BykcChosenCourse?, BykcCourseFullDetail?)>
      >(_key, userInitiated: false, forceRefresh: false);
    }
    return Future<void>.value();
  }

  Future<void> refresh() =>
      widget.store.refreshDynamicSlot<
        ReadResult<(BykcChosenCourse?, BykcCourseFullDetail?)>
      >(_key, userInitiated: true, forceRefresh: true);

  Future<bool> _refreshAfterWrite() async {
    await widget.store.refreshDynamicSlot<
      ReadResult<(BykcChosenCourse?, BykcCourseFullDetail?)>
    >(_key, userInitiated: false, forceRefresh: true);
    final state = _slot.value;
    return state.issue == null && state.data != null;
  }

  Future<void> _handleSign(BykcSignAction action) async {
    final sign = widget.onSign;
    if (sign == null) return;
    await sign(action);
    if (mounted) {
      await _refreshAfterWrite();
    }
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
    final chosen = _slot.value.data?.data.$1;
    final config = chosen?.signConfig;
    if (chosen == null || config == null || chosen.courseId <= 0) return;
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

    if (crossed(config.signStartDate, false) ||
        crossed(config.signEndDate, true) ||
        crossed(config.signOutStartDate, false) ||
        crossed(config.signOutEndDate, true)) {
      _boundaryRefreshing = true;
      try {
        await widget.store.refreshDynamicSlot<
          ReadResult<(BykcChosenCourse?, BykcCourseFullDetail?)>
        >(_key, userInitiated: false, forceRefresh: true);
      } finally {
        _boundaryRefreshing = false;
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final raw = _slot.value;
    final result = raw.data;
    SlotState<ReadResult<(BykcChosenCourse?, BykcCourseFullDetail?)>>
    effectiveState = raw;
    if (result != null && !raw.isBusy) {
      final (chosen, full) = result.data;
      final recordMismatch =
          widget.recordId != null &&
          chosen != null &&
          chosen.id != widget.recordId;
      if (recordMismatch) {
        effectiveState = SlotState(
          data: ReadResult<(BykcChosenCourse?, BykcCourseFullDetail?)>(
            data: (null, null),
            resolvedRoute: result.resolvedRoute,
            evidence: result.evidence,
            partialError: result.partialError,
          ),
          activity: raw.activity,
          updatedAt: raw.updatedAt,
          stale: raw.stale,
          issue: raw.issue,
        );
      } else if (chosen != null &&
          (full == null || full.course.course.id != widget.courseId)) {
        effectiveState = SlotState(
          issue: raw.issue ?? result.partialError ?? _incompleteDetailError,
          updatedAt: raw.updatedAt,
          stale: raw.stale,
        );
      }
    }
    return SlotVisibilityScope(
      slots: [_slot],
      child: ResourcePageScaffold<(BykcChosenCourse?, BykcCourseFullDetail?)>(
        hasWriteActions: true,
        state: effectiveState,
        isEmpty: (pair) => pair.$1 == null,
        emptyTitle: '暂时无法显示这条选课记录',
        emptyIcon: Icons.fact_check_outlined,
        writeBusy: widget.writeBusy,
        onRetry: () => unawaited(refresh()),
        onRefresh: refresh,
        builder: (context, pair, scaffoldWritesEnabled) {
          final chosen = pair.$1!;
          final full = pair.$2;
          final writesEnabled =
              scaffoldWritesEnabled &&
              widget.pendingCourseId == null &&
              !widget.writeBusy;
          return ListView(
            padding: UbaaTheme.pageInsets(context, top: 8),
            children: [
              BykcChosenDetailContent(
                course: chosen,
                fullDetail: full,
                writesEnabled: writesEnabled,
                pendingCourseId: widget.pendingCourseId,
                onWrite: widget.onWrite == null
                    ? null
                    : (op, id) => widget.onWrite!(
                        op,
                        id,
                        refreshAfterWrite: _refreshAfterWrite,
                      ),
                onSign: widget.onSign == null ? null : _handleSign,
                onLoadImage: widget.onLoadImage,
                onSaveImage: widget.onSaveImage,
              ),
            ],
          );
        },
      ),
    );
  }
}
