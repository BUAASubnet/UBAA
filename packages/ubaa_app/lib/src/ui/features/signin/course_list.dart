import 'dart:async';
import 'package:flutter/material.dart';
import 'package:ubaa_app/domain.dart';
import '../../common/tag.dart';
import '../../shared/dialogs/sheet.dart';
import '../../shared/when.dart' show uiCampusNow, uiShortRange;
import '../../theme.dart' show UbaaTheme;
import '../../write_callbacks.dart' show SigninCallbacks, emptySigninCallbacks;
import '../coursework/signin_qr_button.dart';
import '../coursework/signin_qr_sheet.dart' show showSigninQrSheet;

/// 每日课程签到列表：按签到窗口实时排序并承接扫码与二维码展示。
class SigninCourseList extends StatefulWidget {
  const SigninCourseList({
    super.key,
    required this.courses,
    this.signin = emptySigninCallbacks,
    this.writesEnabled = true,
  });

  final List<SigninClass> courses;
  final SigninCallbacks signin;
  final bool writesEnabled;

  @override
  State<SigninCourseList> createState() => _SigninCourseListState();
}

class _SigninCourseListState extends State<SigninCourseList> {
  Timer? _tick;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _tick?.cancel();
    _tick = null;
    if (!TickerMode.of(context)) return;
    // 签到窗口按分钟变化，定时刷新按钮与状态。
    _tick = Timer.periodic(const Duration(seconds: 30), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _tick?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final now = uiCampusNow();
    int rank(SigninClass course) => switch (signinPhase(course, now)) {
      SigninPhase.open => 0,
      SigninPhase.completed ||
      SigninPhase.completedOpen ||
      SigninPhase.unknown => 1,
      SigninPhase.upcoming => 2,
      SigninPhase.ended => 3,
    };

    final ordered =
        [for (final (i, c) in widget.courses.indexed) (i, c, rank(c))]
          ..sort((a, b) {
            final r = a.$3.compareTo(b.$3);
            return r != 0 ? r : a.$1.compareTo(b.$1);
          });
    return ListView.separated(
      padding: UbaaTheme.pageInsets(context, top: 8),
      itemCount: ordered.length,
      separatorBuilder: (_, _) => const SizedBox(height: 8),
      itemBuilder: (context, index) => _SigninCourseCard(
        course: ordered[index].$2,
        now: now,
        signin: widget.signin,
        writesEnabled: widget.writesEnabled,
      ),
    );
  }
}

class _SigninCourseCard extends StatelessWidget {
  const _SigninCourseCard({
    required this.course,
    required this.now,
    required this.signin,
    required this.writesEnabled,
  });

  final SigninClass course;
  final DateTime now;
  final SigninCallbacks signin;
  final bool writesEnabled;

  SigninClass get _effectiveCourse => writesEnabled
      ? course
      : SigninClass(
          courseId: course.courseId,
          courseName: course.courseName,
          classBeginTime: course.classBeginTime,
          classEndTime: course.classEndTime,
          signStatus: course.signStatus,
          signinEligibility: ActionEligibility.unknown,
        );

  Widget? _buildTrailing(
    BuildContext context,
    SigninClass effective,
    String scheduleId,
    SigninPhase phase,
  ) {
    final fetchQr = signin.fetchQr;
    final scan = signin.scan;
    return switch (phase) {
      SigninPhase.ended => const UiTag('未签到'),
      SigninPhase.open ||
      SigninPhase.upcoming ||
      SigninPhase.unknown ||
      SigninPhase.completed ||
      SigninPhase.completedOpen
          when phase.isCompleted || effective.signStatus == 0 =>
        SigninQrButton(
          key: ValueKey((effective.courseId, scheduleId)),
          phase: phase,
          onScan: !writesEnabled || scan == null || scheduleId.isEmpty
              ? null
              : (confirmMismatch) async {
                  if (signinPhase(effective, uiCampusNow()) !=
                      SigninPhase.open) {
                    return null;
                  }
                  return scan(scheduleId, confirmMismatch);
                },
          onOpen: !writesEnabled || fetchQr == null || scheduleId.isEmpty
              ? null
              : () => _openQr(context, effective, scheduleId),
        ),
      SigninPhase.open ||
      SigninPhase.upcoming ||
      SigninPhase.unknown ||
      SigninPhase.completed ||
      SigninPhase.completedOpen => null,
    };
  }

  @override
  Widget build(BuildContext context) {
    final effective = _effectiveCourse;
    final scheduleId = effective.normalizedSigninTarget ?? '';
    final phase = signinPhase(effective, now);
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final trailing = _buildTrailing(context, effective, scheduleId, phase);
    final time =
        uiShortRange(
          course.classBeginTime,
          course.classEndTime,
          withDate: false,
          now: now,
        ) ??
        '时间未提供';
    return Card.outlined(
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(UbaaTheme.cardRadius),
        side: BorderSide(
          color: phase == SigninPhase.open
              ? scheme.primary
              : scheme.outlineVariant,
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: Tooltip(
        message: '课程详情',
        child: InkWell(
          onTap: () => _showDetails(context),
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
                          color: phase == SigninPhase.ended
                              ? scheme.onSurfaceVariant
                              : null,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        time,
                        style: theme.textTheme.bodyMedium?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                if (trailing != null) ...[const SizedBox(width: 12), trailing],
              ],
            ),
          ),
        ),
      ),
    );
  }

  void _openQr(BuildContext context, SigninClass effective, String scheduleId) {
    final fetchQr = signin.fetchQr;
    final phase = signinPhase(effective, uiCampusNow());
    if (fetchQr == null || !phase.canOpenQr) return;
    final check = phase.isCompleted ? null : signin.checkStatus;
    showSigninQrSheet(
      context,
      courseTitle: course.courseName,
      fetch: (offset) => fetchQr(scheduleId, offset),
      save: signin.saveQr,
      closeWhenSigned: check == null ? null : () => check(scheduleId),
    );
  }

  Future<void> _showDetails(BuildContext context) {
    final state = switch (course.signStatus) {
      0 => '未签到',
      1 => '已签到',
      _ => null,
    };
    final statusText = switch (course.signStatus) {
      0 => '未上课',
      1 => '已上课',
      _ => '状态未知',
    };
    return showUiSheet<void>(
      context,
      builder: (context) => UiSheetBody(
        title: course.courseName,
        subtitle: state,
        children: [
          UiInfoRow(
            icon: Icons.schedule_outlined,
            text:
                uiShortRange(course.classBeginTime, course.classEndTime) ??
                '时间未提供',
          ),
          UiInfoRow(icon: Icons.info_outline, text: statusText, label: '上课状态'),
        ],
      ),
    );
  }
}
