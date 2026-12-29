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
import '../../common/tag.dart';
import '../../shared/layout/sub_page_scaffold.dart';
import '../../shared/refresh.dart' show RefreshViewport;
import '../../shared/sync_status.dart' show UiSyncStatus, uiIsTouchPlatform;
import '../../shared/when.dart'
    show uiCampusNow, uiDay, uiParseCampusTime, uiShortRange, uiWeekdayLabel;
import '../../theme.dart' show UbaaTheme;
import '../../write_callbacks.dart' show SigninCallbacks, emptySigninCallbacks;
import '../coursework/signin_qr_button.dart';
import '../coursework/signin_qr_sheet.dart' show showSigninQrSheet;

enum SigninAttendanceFilter { all, absent, attended }

/// 单门课程考勤详情页：订阅 `SigninCourseAttendanceKey(course.courseId)`，
/// 展示汇总统计、状态筛选与倒序考勤明细，并为当前签到窗口内的记录提供扫码/二维码入口。
class SigninAttendanceDetailPage extends StatefulWidget {
  const SigninAttendanceDetailPage({
    super.key,
    required this.store,
    required this.course,
    this.cacheEpoch = 0,
    this.signin = emptySigninCallbacks,
    this.writesEnabled = true,
    this.writeBusy = false,
  });

  final ResourceStore store;
  final SigninCourse course;
  final int cacheEpoch;
  final SigninCallbacks signin;
  final bool writesEnabled;
  final bool writeBusy;

  @override
  State<SigninAttendanceDetailPage> createState() =>
      _SigninAttendanceDetailPageState();
}

class _SigninAttendanceDetailPageState
    extends State<SigninAttendanceDetailPage> {
  late ResourceSlot<ReadResult<SigninCourseAttendance>> _slot;
  SigninAttendanceFilter _filter = SigninAttendanceFilter.all;
  Timer? _tick;

  SigninCourseAttendanceKey get _key =>
      SigninCourseAttendanceKey(widget.course.courseId);

  @override
  void initState() {
    super.initState();
    _slot = widget.store.dynamicSlot<ReadResult<SigninCourseAttendance>>(_key);
    _slot.addListener(_onChanged);
    unawaited(_ensureLoaded());
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _tick?.cancel();
    _tick = null;
    if (!TickerMode.valuesOf(context).enabled) return;
    _tick = Timer.periodic(const Duration(seconds: 30), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void didUpdateWidget(covariant SigninAttendanceDetailPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.store, widget.store) ||
        oldWidget.course.courseId != widget.course.courseId ||
        oldWidget.cacheEpoch != widget.cacheEpoch) {
      final next = widget.store.dynamicSlot<ReadResult<SigninCourseAttendance>>(
        _key,
      );
      if (!identical(_slot, next)) {
        _slot.removeListener(_onChanged);
        _slot = next;
        _slot.addListener(_onChanged);
      }
      unawaited(_ensureLoaded());
    }
  }

  @override
  void dispose() {
    _tick?.cancel();
    _slot.removeListener(_onChanged);
    super.dispose();
  }

  void _onChanged() {
    if (mounted) setState(() {});
  }

  Future<void> _ensureLoaded() {
    if (!_slot.value.hasData || _slot.isStale(clock.now())) {
      return widget.store
          .refreshDynamicSlot<ReadResult<SigninCourseAttendance>>(
            _key,
            userInitiated: false,
            forceRefresh: false,
          );
    }
    return Future<void>.value();
  }

  Future<void> _refresh() =>
      widget.store.refreshDynamicSlot<ReadResult<SigninCourseAttendance>>(
        _key,
        userInitiated: true,
        forceRefresh: true,
      );

  List<SigninAttendanceRecord> _applyFilter(
    List<SigninAttendanceRecord> records,
    DateTime now,
  ) => records
      .where((record) {
        return switch (_filter) {
          SigninAttendanceFilter.all => true,
          SigninAttendanceFilter.attended => record.signStatus == 1,
          SigninAttendanceFilter.absent =>
            record.signStatus == 0 &&
                !_isPendingAttendance(
                  record,
                  _recordPhase(widget.course, record, now),
                ),
        };
      })
      .toList(growable: false);

  @override
  Widget build(BuildContext context) {
    final state = _slot.value;
    final hasContent = state.hasData || state.updatedAt != null;
    final updatedAt = state.updatedAt ?? state.data?.evidence?.fetchedAt;
    final isTouch = uiIsTouchPlatform(context);
    final wide = MediaQuery.sizeOf(context).width >= 600;
    final now = uiCampusNow();
    return UiSubPageScaffold(
      appBar: AppBar(
        toolbarHeight: UbaaTheme.appBarHeight(wide),
        titleSpacing: 4,
        leading: IconButton(
          tooltip: '返回',
          onPressed: () => Navigator.of(context).maybePop(),
          icon: const Icon(Icons.arrow_back),
        ),
        title: Text(
          widget.course.courseName,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        actions: [
          UiSyncStatus(
            activity: hasContent ? state.activity : SyncActivity.idle,
            updatedAt: updatedAt,
            onRefresh: isTouch ? null : _refresh,
            refreshTooltip: '刷新考勤',
          ),
        ],
      ),
      body: SlotVisibilityScope(
        slots: [_slot],
        child: ResourcePageScaffold<SigninCourseAttendance>(
          state: state,
          isEmpty: (data) => data.records.isEmpty,
          emptyTitle: '暂无考勤记录',
          emptyIcon: Icons.fact_check_outlined,
          writeBusy: widget.writeBusy,
          onRetry: () => unawaited(_refresh()),
          onRefresh: _refresh,
          overviewBuilder: (context, attendance) {
            final summary = _AttendanceSummary.fromRecords(
              widget.course,
              attendance.records,
              now,
            );
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: UbaaTheme.pageInsets(context, top: 8, bottom: 8),
                  child: _AttendanceSummaryCard(
                    course: widget.course,
                    summary: summary,
                  ),
                ),
                if (attendance.records.isNotEmpty)
                  Padding(
                    padding: UbaaTheme.pageInsets(context, top: 4, bottom: 4),
                    child: SizedBox(
                      width: double.infinity,
                      child: SegmentedButton<SigninAttendanceFilter>(
                        showSelectedIcon: false,
                        segments: const [
                          ButtonSegment<SigninAttendanceFilter>(
                            value: SigninAttendanceFilter.all,
                            label: Text('全部'),
                          ),
                          ButtonSegment<SigninAttendanceFilter>(
                            value: SigninAttendanceFilter.absent,
                            label: Text('缺勤'),
                          ),
                          ButtonSegment<SigninAttendanceFilter>(
                            value: SigninAttendanceFilter.attended,
                            label: Text('出勤'),
                          ),
                        ],
                        selected: {_filter},
                        onSelectionChanged: (selection) {
                          final next = selection.single;
                          if (next != _filter) setState(() => _filter = next);
                        },
                      ),
                    ),
                  ),
              ],
            );
          },
          builder: (context, attendance, writesEnabled) {
            final visible = _applyFilter(attendance.records, now);
            if (visible.isEmpty) {
              return RefreshViewport(
                child: UiStatePanel.noMatches(
                  title: '没有匹配的考勤记录',
                  action: _filter != SigninAttendanceFilter.all ? '显示全部' : null,
                  onReset: _filter != SigninAttendanceFilter.all
                      ? () =>
                            setState(() => _filter = SigninAttendanceFilter.all)
                      : null,
                ),
              );
            }
            final effectiveWrites = writesEnabled && widget.writesEnabled;
            return ListView.separated(
              padding: UbaaTheme.pageInsets(context, top: 8),
              itemCount: visible.length,
              separatorBuilder: (_, _) => const SizedBox(height: 8),
              itemBuilder: (context, index) => _AttendanceRecordCard(
                course: widget.course,
                record: visible[index],
                now: now,
                signin: widget.signin,
                writesEnabled: effectiveWrites,
              ),
            );
          },
        ),
      ),
    );
  }
}

final class _AttendanceSummary {
  const _AttendanceSummary({
    required this.totalCount,
    required this.attendedCount,
    required this.settledAbsentCount,
    required this.pendingCount,
    required this.unknownCount,
  });

  final int totalCount;
  final int attendedCount;
  final int settledAbsentCount;
  final int pendingCount;
  final int unknownCount;

  static _AttendanceSummary fromRecords(
    SigninCourse course,
    List<SigninAttendanceRecord> records,
    DateTime now,
  ) {
    var attended = 0;
    var settledAbsent = 0;
    var pending = 0;
    var unknown = 0;
    for (final record in records) {
      if (record.signStatus == 1) {
        attended++;
      } else if (record.signStatus == 0) {
        final phase = _recordPhase(course, record, now);
        if (_isPendingAttendance(record, phase)) {
          pending++;
        } else {
          settledAbsent++;
        }
      } else {
        unknown++;
      }
    }
    return _AttendanceSummary(
      totalCount: records.length,
      attendedCount: attended,
      settledAbsentCount: settledAbsent,
      pendingCount: pending,
      unknownCount: unknown,
    );
  }
}

class _AttendanceSummaryCard extends StatelessWidget {
  const _AttendanceSummaryCard({required this.course, required this.summary});

  final SigninCourse course;
  final _AttendanceSummary summary;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final muted = colors.onSurfaceVariant;
    final settled = summary.attendedCount + summary.settledAbsentCount;
    final rateText = settled == 0
        ? '—'
        : '${(summary.attendedCount * 100 / settled).toStringAsFixed(1).replaceFirst(RegExp(r'\.0$'), '')}%';
    final teacher = course.teacherName.trim();
    final range = _formatCourseRange(course.beginDate, course.endDate);
    final subtitle = [if (teacher.isNotEmpty) teacher, ?range].join(' · ');
    final notes = <String>[
      if (summary.pendingCount > 0)
        '含 ${summary.pendingCount} 次待签到/未开始，未计入缺勤与出勤率',
      if (summary.unknownCount > 0) '含 ${summary.unknownCount} 次未知状态，未计入出勤率',
    ];

    Widget metric(String label, String value, {Color? valueColor}) => Expanded(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            value,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.headlineSmall?.copyWith(
              fontWeight: FontWeight.w500,
              color: valueColor,
            ),
          ),
          Text(label, style: theme.textTheme.bodySmall?.copyWith(color: muted)),
        ],
      ),
    );

    return Card(
      margin: EdgeInsets.zero,
      color: colors.primaryContainer,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (subtitle.isNotEmpty) ...[
              Text(
                subtitle,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodySmall?.copyWith(color: muted),
              ),
              const SizedBox(height: 10),
            ],
            Row(
              children: [
                metric('应出勤', '${summary.totalCount}'),
                metric('出勤', '${summary.attendedCount}'),
                metric(
                  '缺勤',
                  '${summary.settledAbsentCount}',
                  valueColor: summary.settledAbsentCount > 0
                      ? colors.error
                      : null,
                ),
                metric('出勤率', rateText),
              ],
            ),
            if (notes.isNotEmpty) ...[
              const SizedBox(height: 8),
              Text(
                notes.join('；'),
                style: theme.textTheme.bodySmall?.copyWith(color: muted),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _AttendanceRecordCard extends StatelessWidget {
  const _AttendanceRecordCard({
    required this.course,
    required this.record,
    required this.now,
    required this.signin,
    required this.writesEnabled,
  });

  final SigninCourse course;
  final SigninAttendanceRecord record;
  final DateTime now;
  final SigninCallbacks signin;
  final bool writesEnabled;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final phase = _recordPhase(course, record, now);
    final isOpen = record.signStatus == 0 && phase == SigninPhase.open;
    final scheduleId = record.courseSchedId.trim();
    final canAct =
        isOpen &&
        writesEnabled &&
        scheduleId.isNotEmpty &&
        (signin.scan != null || signin.fetchQr != null);

    final dateLabel = _formatRecordDate(record, now);
    final timeLabel =
        uiShortRange(
          _withRecordDate(record.classBeginTime, record.teachTime),
          _withRecordDate(record.classEndTime, record.teachTime),
          withDate: false,
          now: now,
        ) ??
        '时间未提供';

    final Widget trailing;
    if (canAct) {
      final scan = signin.scan;
      final fetchQr = signin.fetchQr;
      trailing = SigninQrButton(
        key: ValueKey(('attendance-qr', course.courseId, scheduleId)),
        phase: SigninPhase.open,
        onScan: scan == null
            ? null
            : (confirmMismatch) async {
                if (_recordPhase(course, record, uiCampusNow()) !=
                    SigninPhase.open) {
                  return null;
                }
                return scan(scheduleId, confirmMismatch);
              },
        onOpen: fetchQr == null
            ? null
            : () => _openQr(context, fetchQr, scheduleId),
      );
    } else if (isOpen) {
      trailing = const UiTag('待签到', tone: UiTagTone.warning);
    } else if (record.signStatus == 1) {
      trailing = const UiTag('出勤', tone: UiTagTone.primary);
    } else if (record.signStatus == 0 && phase == SigninPhase.upcoming) {
      trailing = const UiTag('未开始');
    } else if (record.signStatus == 0) {
      trailing = const UiTag('缺勤', tone: UiTagTone.error);
    } else {
      trailing = const UiTag('未知');
    }

    return Card(
      margin: EdgeInsets.zero,
      shape: isOpen
          ? RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(UbaaTheme.cardRadius),
              side: BorderSide(color: scheme.primary),
            )
          : null,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 12, 12),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Flexible(
                        child: Text(
                          dateLabel,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.titleMedium?.copyWith(
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ),
                      if (canAct) ...[
                        const SizedBox(width: 8),
                        const UiTag('待签到', tone: UiTagTone.warning),
                      ],
                    ],
                  ),
                  const SizedBox(height: 2),
                  Text(
                    timeLabel,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 12),
            trailing,
          ],
        ),
      ),
    );
  }

  void _openQr(
    BuildContext context,
    Future<String> Function(String courseId, Duration offset) fetchQr,
    String scheduleId,
  ) {
    if (_recordPhase(course, record, uiCampusNow()) != SigninPhase.open) return;
    final check = signin.checkStatus;
    showSigninQrSheet(
      context,
      courseTitle: course.courseName,
      fetch: (offset) => fetchQr(scheduleId, offset),
      save: signin.saveQr,
      closeWhenSigned: check == null ? null : () => check(scheduleId),
    );
  }
}

final _compactDatePattern = RegExp(r'^(\d{4})(\d{2})(\d{2})$');
final _isoDatePrefix = RegExp(r'^\d{4}-\d{1,2}-\d{1,2}');

String _withRecordDate(String timeRaw, String teachTime) {
  final trimmed = timeRaw.trim();
  if (trimmed.isEmpty || _isoDatePrefix.hasMatch(trimmed)) return trimmed;
  final match = _compactDatePattern.firstMatch(teachTime.trim());
  if (match == null) return trimmed;
  return '${match[1]}-${match[2]}-${match[3]} $trimmed';
}

bool _isPendingAttendance(SigninAttendanceRecord record, SigninPhase phase) =>
    record.signStatus == 0 &&
    (phase == SigninPhase.open || phase == SigninPhase.upcoming);

SigninPhase _recordPhase(
  SigninCourse course,
  SigninAttendanceRecord record,
  DateTime now,
) {
  final target = record.courseSchedId.trim();
  final probe = SigninClass(
    courseId: course.courseId,
    courseName: course.courseName,
    classBeginTime: _withRecordDate(record.classBeginTime, record.teachTime),
    classEndTime: _withRecordDate(record.classEndTime, record.teachTime),
    signStatus: record.signStatus,
    signinEligibility: ActionEligibility.unknown,
    // 仅用于复用 signinPhase 判断签到时间窗口，不授予写入资格。
    signinTarget: target.isNotEmpty ? target : '__window__',
  );
  return signinPhase(probe, now);
}

String _formatRecordDate(SigninAttendanceRecord record, DateTime now) {
  final parsedBegin = uiParseCampusTime(
    _withRecordDate(record.classBeginTime, record.teachTime),
  );
  if (parsedBegin != null) {
    return '${uiDay(parsedBegin, now: now)} ${uiWeekdayLabel(parsedBegin)}';
  }
  final match = _compactDatePattern.firstMatch(record.teachTime.trim());
  if (match != null) {
    final date = DateTime(
      int.parse(match[1]!),
      int.parse(match[2]!),
      int.parse(match[3]!),
    );
    return '${uiDay(date, now: now)} ${uiWeekdayLabel(date)}';
  }
  final fallback = record.teachTime.trim();
  return fallback.isNotEmpty ? fallback : '日期未提供';
}

String? _formatCourseRange(String beginDate, String endDate) {
  final begin = beginDate.trim();
  final end = endDate.trim();
  if (begin.isNotEmpty && end.isNotEmpty) return '$begin ~ $end';
  if (begin.isNotEmpty) return begin;
  if (end.isNotEmpty) return end;
  return null;
}
