import 'dart:async';
import 'package:flutter/material.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import '../signin/access.dart';
import '../../shared/dialogs/sheet.dart';
import '../../shared/text.dart' show uiHiddenAcademicField;
import '../../shared/when.dart' show uiCampusNow, uiShortRange;
import '../../theme.dart' show UbaaTheme;
import '../../common/tag.dart';
import 'signin_qr_sheet.dart' show showSigninQrSheet;
import 'signin_qr_button.dart';

bool uiSupportsParticipationContent(
  FeatureId feature,
  List<FeatureDetail> details,
) => details.every(
  (detail) => switch (feature) {
    FeatureId.signin => detail.presentation is SigninPresentation,
    FeatureId.evaluation => detail.presentation is EvaluationCoursePresentation,
    _ => false,
  },
);

class CourseParticipationContent extends StatelessWidget {
  const CourseParticipationContent({
    required this.feature,
    required this.details,
    required this.evaluationRow,
    this.signinAccess = const SigninDetailAccess(),
  });
  final FeatureId feature;
  final List<FeatureDetail> details;
  final Widget Function(FeatureDetail) evaluationRow;
  final SigninDetailAccess signinAccess;
  @override
  Widget build(BuildContext context) => feature == FeatureId.evaluation
      ? _EvaluationList(details: details, row: evaluationRow)
      : _SigninList(details: details, signinAccess: signinAccess);
}

class _SigninList extends StatefulWidget {
  const _SigninList({required this.details, required this.signinAccess});
  final List<FeatureDetail> details;
  final SigninDetailAccess signinAccess;
  @override
  State<_SigninList> createState() => _SigninListState();
}

class _SigninListState extends State<_SigninList> {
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
    int rank(FeatureDetail d) {
      final p = d.presentation! as SigninPresentation;
      return switch (signinPhase(p, now)) {
        SigninPhase.open => 0,
        SigninPhase.completed ||
        SigninPhase.completedOpen ||
        SigninPhase.unknown => 1,
        SigninPhase.upcoming => 2,
        SigninPhase.ended => 3,
      };
    }

    final ordered =
        [for (final (i, d) in widget.details.indexed) (i, d, rank(d))]
          ..sort((a, b) {
            final r = a.$3.compareTo(b.$3);
            return r != 0 ? r : a.$1.compareTo(b.$1);
          });
    return ListView.separated(
      padding: UbaaTheme.pageInsets(context, top: 8),
      itemCount: ordered.length,
      separatorBuilder: (_, _) => const SizedBox(height: 8),
      itemBuilder: (context, index) => _SigninCourseCard(
        detail: ordered[index].$2,
        now: now,
        signinAccess: widget.signinAccess,
      ),
    );
  }
}

class _SigninCourseCard extends StatelessWidget {
  const _SigninCourseCard({
    required this.detail,
    required this.now,
    required this.signinAccess,
  });
  final FeatureDetail detail;
  final DateTime now;
  final SigninDetailAccess signinAccess;

  Widget? _buildTrailing(
    BuildContext context,
    SigninPresentation p,
    String scheduleId,
    SigninPhase phase,
  ) {
    final fetchQr = signinAccess.fetchQr;
    final scan = signinAccess.scan;
    return switch (phase) {
      SigninPhase.ended => const UiTag('未签到'),
      SigninPhase.open ||
      SigninPhase.upcoming ||
      SigninPhase.unknown ||
      SigninPhase.completed ||
      SigninPhase.completedOpen when phase.isCompleted || p.signStatus == 0 =>
        SigninQrButton(
          key: ValueKey((p.courseId, scheduleId)),
          phase: phase,
          onScan: scan == null
              ? null
              : (confirmMismatch) async {
                  if (signinPhase(p, uiCampusNow()) != SigninPhase.open) {
                    return false;
                  }
                  return scan(scheduleId, confirmMismatch);
                },
          onOpen: fetchQr == null
              ? null
              : () => _openQr(context, p, scheduleId),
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
    final p = detail.presentation! as SigninPresentation;
    final scheduleId = p.actionTarget?.trim() ?? '';
    final phase = signinPhase(p, now);
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final trailing = _buildTrailing(context, p, scheduleId, phase);
    final time =
        uiShortRange(
          p.classBeginTime,
          p.classEndTime,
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
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            detail.title,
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
                    if (trailing != null) ...[
                      const SizedBox(width: 12),
                      trailing,
                    ],
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  void _openQr(
    BuildContext context,
    SigninPresentation presentation,
    String scheduleId,
  ) {
    final fetchQr = signinAccess.fetchQr;
    final phase = signinPhase(presentation, uiCampusNow());
    if (fetchQr == null || !phase.canOpenQr) return;
    final check = phase.isCompleted ? null : signinAccess.checkStatus;
    showSigninQrSheet(
      context,
      courseTitle: detail.title,
      fetch: (offset) => fetchQr(scheduleId, offset),
      save: signinAccess.saveQr,
      closeWhenSigned: check == null ? null : () => check(scheduleId),
    );
  }

  Future<void> _showDetails(BuildContext context) {
    final p = detail.presentation! as SigninPresentation;
    final state = switch (p.signStatus) {
      0 => '未签到',
      1 => '已签到',
      _ => null,
    };
    return showUiSheet<void>(
      context,
      builder: (context) => UiSheetBody(
        title: detail.title,
        subtitle: state,
        children: [
          UiInfoRow(
            icon: Icons.schedule_outlined,
            text: uiShortRange(p.classBeginTime, p.classEndTime) ?? '时间未提供',
          ),
          for (final field in detail.fields)
            if (!uiHiddenAcademicField(field.label) &&
                field.value.trim().isNotEmpty)
              UiInfoRow(
                icon: Icons.info_outline,
                text: field.value,
                label: field.label,
              ),
        ],
      ),
    );
  }
}

/// 待评在前；已评默认收起，减少需要滚动的内容。
class _EvaluationList extends StatelessWidget {
  const _EvaluationList({required this.details, required this.row});
  final List<FeatureDetail> details;
  final Widget Function(FeatureDetail) row;
  bool _done(FeatureDetail d) =>
      (d.presentation! as EvaluationCoursePresentation).isEvaluated;
  @override
  Widget build(BuildContext context) {
    final pending = details.where((d) => !_done(d)).toList();
    final done = details.where(_done).toList();
    final insets = UbaaTheme.pageInsets(context, top: 8);
    return CustomScrollView(
      slivers: [
        if (pending.isNotEmpty)
          SliverPadding(
            padding: EdgeInsets.fromLTRB(
              insets.left,
              insets.top,
              insets.right,
              done.isEmpty ? insets.bottom : 0,
            ),
            sliver: SliverList.builder(
              itemCount: pending.length,
              itemBuilder: (context, index) => row(pending[index]),
            ),
          ),
        if (done.isNotEmpty)
          SliverPadding(
            padding: EdgeInsets.fromLTRB(
              insets.left,
              pending.isEmpty ? insets.top : 0,
              insets.right,
              insets.bottom,
            ),
            sliver: SliverToBoxAdapter(
              child: Theme(
                data: Theme.of(
                  context,
                ).copyWith(dividerColor: Colors.transparent),
                child: ExpansionTile(
                  key: const PageStorageKey('evaluation-done'),
                  tilePadding: EdgeInsets.zero,
                  childrenPadding: EdgeInsets.zero,
                  initiallyExpanded: pending.isEmpty,
                  title: Text('已评 ${done.length} 门'),
                  children: [for (final detail in done) row(detail)],
                ),
              ),
            ),
          ),
      ],
    );
  }
}
