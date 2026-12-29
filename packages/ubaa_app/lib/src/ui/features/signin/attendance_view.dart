import 'dart:async';

import 'package:clock/clock.dart' show clock;
import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:ubaa_app/domain.dart';

import '../../../store/resource_keys.dart';
import '../../../store/resource_slot.dart';
import '../../../store/resource_store.dart';
import '../../common/resource_page_scaffold.dart';
import '../../common/slot_visibility_scope.dart';
import '../../common/state_panel.dart';
import '../../shared/layout/period_switcher.dart';
import '../../shared/refresh.dart' show RefreshViewport;
import '../../theme.dart' show UbaaTheme;
import '../../write_callbacks.dart' show SigninCallbacks, emptySigninCallbacks;
import 'attendance_detail_page.dart';

typedef _AttendanceDetailLiveState = ({
  int cacheEpoch,
  bool writesEnabled,
  bool writeBusy,
});

/// 考勤查询课程列表视图：按需订阅 `SigninAttendanceCoursesKey`，支持切换学期、搜索与下钻考勤明细。
class SigninAttendanceView extends StatefulWidget {
  const SigninAttendanceView({
    super.key,
    required this.store,
    this.cacheEpoch = 0,
    this.signin = emptySigninCallbacks,
    this.writesEnabled = true,
    this.writeBusy = false,
    this.onRegisterRefresh,
    this.onSyncSlotChanged,
  });

  final ResourceStore store;
  final int cacheEpoch;
  final SigninCallbacks signin;
  final bool writesEnabled;
  final bool writeBusy;
  final ValueChanged<Future<void> Function()?>? onRegisterRefresh;
  final ValueChanged<ResourceSlot<dynamic>?>? onSyncSlotChanged;

  @override
  State<SigninAttendanceView> createState() => _SigninAttendanceViewState();
}

class _SigninAttendanceViewState extends State<SigninAttendanceView> {
  String? _selectedTermCode;
  String _searchText = '';
  List<SigninTerm> _knownTerms = const [];
  late ResourceSlot<ReadResult<SigninAttendanceCourses>> _slot;
  late final ValueNotifier<_AttendanceDetailLiveState> _detailLiveState =
      ValueNotifier<_AttendanceDetailLiveState>(_currentDetailLiveState);
  int _activeDetailRoutes = 0;
  bool _detailSyncScheduled = false;
  bool _disposed = false;

  _AttendanceDetailLiveState get _currentDetailLiveState => (
    cacheEpoch: widget.cacheEpoch,
    writesEnabled: widget.writesEnabled,
    writeBusy: widget.writeBusy,
  );

  SigninAttendanceCoursesKey get _key =>
      SigninAttendanceCoursesKey(termCode: _selectedTermCode);

  void _disposeDetailLiveStateIfIdle() {
    if (_disposed && _activeDetailRoutes == 0) {
      _detailLiveState.dispose();
    }
  }

  void _syncDetailLiveState() {
    if (_activeDetailRoutes == 0) {
      _detailLiveState.value = _currentDetailLiveState;
      return;
    }
    if (_detailSyncScheduled) return;
    _detailSyncScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _detailSyncScheduled = false;
      if (_disposed) return;
      _detailLiveState.value = _currentDetailLiveState;
    });
  }

  @override
  void initState() {
    super.initState();
    _slot = widget.store.dynamicSlot<ReadResult<SigninAttendanceCourses>>(_key);
    _slot.addListener(_onSlotChanged);
    _syncKnownTerms();
    widget.onRegisterRefresh?.call(refresh);
    widget.onSyncSlotChanged?.call(_slot);
    unawaited(_ensureLoaded());
  }

  @override
  void didUpdateWidget(covariant SigninAttendanceView oldWidget) {
    super.didUpdateWidget(oldWidget);
    final storeChanged = !identical(oldWidget.store, widget.store);
    final cacheEpochChanged = oldWidget.cacheEpoch != widget.cacheEpoch;
    if (storeChanged || cacheEpochChanged) {
      _knownTerms = const [];
      _rebindSlot();
      unawaited(_ensureLoaded());
    }
    if (cacheEpochChanged ||
        oldWidget.writesEnabled != widget.writesEnabled ||
        oldWidget.writeBusy != widget.writeBusy) {
      _syncDetailLiveState();
    }
    if (oldWidget.onRegisterRefresh != widget.onRegisterRefresh) {
      widget.onRegisterRefresh?.call(refresh);
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _slot.removeListener(_onSlotChanged);
    widget.onRegisterRefresh?.call(null);
    widget.onSyncSlotChanged?.call(null);
    _disposeDetailLiveStateIfIdle();
    super.dispose();
  }

  void _rebindSlot() {
    final next = widget.store.dynamicSlot<ReadResult<SigninAttendanceCourses>>(
      _key,
    );
    if (!identical(_slot, next)) {
      _slot.removeListener(_onSlotChanged);
      _slot = next;
      _slot.addListener(_onSlotChanged);
      _syncKnownTerms();
      widget.onSyncSlotChanged?.call(_slot);
    }
  }

  void _syncKnownTerms() {
    final terms = _slot.value.data?.data.terms;
    if (terms != null && terms.isNotEmpty) {
      _knownTerms = terms;
    }
  }

  void _onSlotChanged() {
    if (!mounted) return;
    _syncKnownTerms();
    setState(() {});
  }

  Future<void> _ensureLoaded() {
    if (!_slot.value.hasData || _slot.isStale(clock.now())) {
      return widget.store
          .refreshDynamicSlot<ReadResult<SigninAttendanceCourses>>(
            _key,
            userInitiated: false,
            forceRefresh: false,
          );
    }
    return Future<void>.value();
  }

  Future<void> refresh() =>
      widget.store.refreshDynamicSlot<ReadResult<SigninAttendanceCourses>>(
        _key,
        userInitiated: true,
        forceRefresh: true,
      );

  void _selectTerm(String code) {
    final current =
        _selectedTermCode ?? _slot.value.data?.data.selectedTermCode;
    if (code == current) return;
    setState(() => _selectedTermCode = code);
    _rebindSlot();
    unawaited(_ensureLoaded());
  }

  List<SigninCourse> _applySearch(List<SigninCourse> courses) {
    final query = _searchText.trim().toLowerCase();
    if (query.isEmpty) return courses;
    return courses
        .where(
          (course) =>
              course.courseName.toLowerCase().contains(query) ||
              course.teacherName.toLowerCase().contains(query),
        )
        .toList(growable: false);
  }

  void _openDetail(BuildContext context, SigninCourse course) {
    _detailLiveState.value = _currentDetailLiveState;
    _activeDetailRoutes++;
    var released = false;
    void release() {
      if (released) return;
      released = true;
      _activeDetailRoutes--;
      _disposeDetailLiveStateIfIdle();
    }

    unawaited(
      Navigator.of(context)
          .push<void>(
            MaterialPageRoute<void>(
              builder: (_) => _AttendanceDetailRoute(
                liveState: _detailLiveState,
                onDispose: release,
                builder: (live) => SigninAttendanceDetailPage(
                  store: widget.store,
                  course: course,
                  signin: widget.signin,
                  cacheEpoch: live.cacheEpoch,
                  writesEnabled: live.writesEnabled,
                  writeBusy: live.writeBusy,
                ),
              ),
            ),
          )
          .whenComplete(release),
    );
  }

  Widget? _buildTermHeader(
    BuildContext context,
    SigninAttendanceCourses? data,
  ) {
    final terms = (data != null && data.terms.isNotEmpty)
        ? data.terms
        : _knownTerms;
    if (terms.isEmpty) return null;
    final chronological = [...terms]..sort(_compareTermsChronologically);
    final menuTerms = chronological.reversed.toList(growable: false);
    final selectedCode = _selectedTermCode ?? data?.selectedTermCode ?? '';
    final index = chronological.indexWhere((term) => term.code == selectedCode);
    final currentIndex = chronological.indexWhere((term) => term.isCurrent);
    final activeIndex = index >= 0
        ? index
        : (currentIndex >= 0 ? currentIndex : chronological.length - 1);
    final activeTerm = chronological[activeIndex];
    final hasMultiple = chronological.length > 1;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;

    return Padding(
      padding: UbaaTheme.pageInsets(context, top: 8, bottom: 0),
      child: UiPeriodSwitcher(
        prevTooltip: '上一学期',
        nextTooltip: '下一学期',
        onPrev: hasMultiple && activeIndex > 0
            ? () => _selectTerm(chronological[activeIndex - 1].code)
            : null,
        onNext: hasMultiple && activeIndex < chronological.length - 1
            ? () => _selectTerm(chronological[activeIndex + 1].code)
            : null,
        centerChild: PopupMenuButton<String>(
          key: const ValueKey<String>('signin-attendance-term-menu'),
          tooltip: '选择学期',
          enabled: hasMultiple,
          initialValue: activeTerm.code,
          onSelected: _selectTerm,
          itemBuilder: (context) => [
            for (final term in menuTerms)
              PopupMenuItem<String>(
                value: term.code,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (term.code == activeTerm.code)
                      Icon(Icons.check, size: 18, color: colors.primary)
                    else
                      const SizedBox(width: 18),
                    const SizedBox(width: 8),
                    Flexible(
                      child: Text(
                        term.isCurrent ? '${term.name}（当前）' : term.name,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ],
                ),
              ),
          ],
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Flexible(
                  child: Text(
                    activeTerm.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),
                if (hasMultiple) ...[
                  const SizedBox(width: 4),
                  Icon(
                    Icons.arrow_drop_down,
                    size: 20,
                    color: colors.onSurfaceVariant,
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final state = _slot.value;
    return SlotVisibilityScope(
      slots: [_slot],
      child: ResourcePageScaffold<SigninAttendanceCourses>(
        state: state,
        isEmpty: (data) => data.courses.isEmpty,
        emptyTitle: '本学期暂无课程',
        emptyIcon: Icons.fact_check_outlined,
        writeBusy: widget.writeBusy,
        searchHint: '搜索课程或教师',
        searchMemoryKey: 'signin_attendance',
        onSearchChanged: (value) {
          if (_searchText != value) {
            setState(() => _searchText = value);
          }
        },
        onRetry: () => unawaited(refresh()),
        onRefresh: refresh,
        header: _buildTermHeader(context, state.data?.data),
        builder: (context, data, _) {
          final visible = _applySearch(data.courses);
          if (visible.isEmpty) {
            return const RefreshViewport(
              child: UiStatePanel.noMatches(title: '没有匹配的课程'),
            );
          }
          return ListView.separated(
            padding: UbaaTheme.pageInsets(context, top: 8),
            itemCount: visible.length,
            separatorBuilder: (_, _) => const SizedBox(height: 8),
            itemBuilder: (context, index) => _AttendanceCourseCard(
              course: visible[index],
              onTap: () => _openDetail(context, visible[index]),
            ),
          );
        },
      ),
    );
  }
}

class _AttendanceCourseCard extends StatelessWidget {
  const _AttendanceCourseCard({required this.course, required this.onTap});

  final SigninCourse course;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final teacher = course.teacherName.trim();
    final begin = course.beginDate.trim();
    final end = course.endDate.trim();
    final range = begin.isNotEmpty && end.isNotEmpty
        ? '$begin ~ $end'
        : begin.isNotEmpty
        ? begin
        : end.isNotEmpty
        ? end
        : null;
    final meta = [if (teacher.isNotEmpty) teacher, ?range].join(' · ');

    return Card(
      margin: EdgeInsets.zero,
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 12, 12),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      course.courseName,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                    if (meta.isNotEmpty) ...[
                      const SizedBox(height: 2),
                      Text(
                        meta,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodyMedium?.copyWith(
                          color: colors.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Icon(
                Icons.chevron_right,
                size: 20,
                color: colors.onSurfaceVariant,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

int _compareTermsChronologically(SigninTerm a, SigninTerm b) {
  final aBegin = a.beginDate.trim();
  final bBegin = b.beginDate.trim();
  if (aBegin.isNotEmpty && bBegin.isNotEmpty) {
    final byDate = aBegin.compareTo(bBegin);
    if (byDate != 0) return byDate;
  }
  return a.code.trim().compareTo(b.code.trim());
}

class _AttendanceDetailRoute extends StatefulWidget {
  const _AttendanceDetailRoute({
    required this.liveState,
    required this.onDispose,
    required this.builder,
  });

  final ValueListenable<_AttendanceDetailLiveState> liveState;
  final VoidCallback onDispose;
  final Widget Function(_AttendanceDetailLiveState live) builder;

  @override
  State<_AttendanceDetailRoute> createState() => _AttendanceDetailRouteState();
}

class _AttendanceDetailRouteState extends State<_AttendanceDetailRoute> {
  @override
  void initState() {
    super.initState();
    widget.liveState.addListener(_onChanged);
  }

  @override
  void dispose() {
    widget.liveState.removeListener(_onChanged);
    widget.onDispose();
    super.dispose();
  }

  void _onChanged() {
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) => widget.builder(widget.liveState.value);
}
