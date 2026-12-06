import 'package:flutter/material.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import '../../common/tag.dart';
import '../../common/agenda_colors.dart';
import '../../shared/feature_catalog.dart' show uiFeatureIcon;
import '../coursework/signin_qr_button.dart';
import '../../theme.dart';
import 'todo_grid.dart' show HomeTodoGridScope;

/// 首页待办和加载提示使用的来源短名。
String uiHomeFeatureLabel(
  FeatureId feature, {
  bool local = false,
  AgendaKind? localKind,
}) => switch ((feature, local)) {
  (FeatureId.schedule, true) => localKind == AgendaKind.task ? '待办' : '日程',
  (FeatureId.exam, _) => '考试',
  (FeatureId.bykc, _) => '博雅',
  (FeatureId.spoc, _) => 'SPOC',
  (FeatureId.judge, _) => '希冀',
  (FeatureId.cgyy, _) => '研讨室',
  (FeatureId.signin, _) => '每日课程',
  (FeatureId.ygdk, _) => '阳光打卡',
  (_, _) => feature.title,
};

/// 首页待办卡片：来源标签与课程等补充信息同处一行，标题单独占行。
class HomeTodoCard extends StatelessWidget {
  const HomeTodoCard({
    super.key,
    required this.item,
    required this.now,
    required this.onTap,
    this.onOpenSigninQr,
    this.onScanSignin,
    this.onRefreshSignin,
    this.refreshingSignin = false,
    this.moreCount = 0,
  });

  /// 同一课程被折叠的其余远期待办数量。
  final int moreCount;
  final HomeTodo item;
  final DateTime now;
  final VoidCallback onTap;
  final VoidCallback? onOpenSigninQr, onRefreshSignin;
  final Future<bool> Function(Future<bool> Function() confirmMismatch)?
  onScanSignin;
  final bool refreshingSignin;
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isSignin = item.feature == FeatureId.signin;
    final course = item.signin;
    final phase = course == null
        ? SigninPhase.unknown
        : signinPhase(course, now);
    final trailing = _trailing(isSignin, phase, theme.colorScheme);
    final signinTap = phase == SigninPhase.unknown ? onRefreshSignin : null;
    final status = refreshingSignin
        ? '正在刷新'
        : switch (phase) {
            SigninPhase.ended => '未签到',
            SigninPhase.upcoming ||
            SigninPhase.open ||
            SigninPhase.unknown ||
            SigninPhase.completed ||
            SigninPhase.completedOpen => item.statusLabel,
          };
    final subtitle = item.subtitle.trim();
    final remaining = uiHomeTodoRemaining(item, now);
    // 三天内截止与数据层标记的“临近”同样用警示色。
    final urgent =
        item.soon ||
        (item.deadline != null &&
            item.deadline!.difference(now) < const Duration(days: 3));
    final stretch = HomeTodoGridScope.stretchOf(context);
    return Card(
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: isSignin
            ? signinTap
            : item.navigation == null && !item.local
            ? null
            : onTap,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 12, 10),
          child: Row(
            crossAxisAlignment: stretch
                ? CrossAxisAlignment.stretch
                : CrossAxisAlignment.center,
            children: [
              Expanded(
                child: Column(
                  mainAxisSize: stretch ? MainAxisSize.max : MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisAlignment: stretch
                      ? MainAxisAlignment.spaceBetween
                      : MainAxisAlignment.start,
                  children: [
                    Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        // 元信息行：来源、课程或地点、非“待××”状态；标题单独占行。
                        Row(
                          children: [
                            UiTag(
                              uiHomeFeatureLabel(
                                item.feature,
                                local: item.local,
                                localKind: item.localKind,
                              ),
                              icon:
                                  item.local &&
                                      item.localKind == AgendaKind.task
                                  ? Icons.check_circle_outline
                                  : uiFeatureIcon(item.feature),
                              color: uiAgendaSourceColor(
                                item.local ? null : item.feature,
                                theme.colorScheme,
                                title: item.title,
                                customColor: item.color,
                              ),
                            ),
                            if (subtitle.isNotEmpty) ...[
                              const SizedBox(width: 8),
                              Flexible(
                                // 不截断：窄屏大字时课程名或地点换行保留全文。
                                child: Text(
                                  subtitle,
                                  style: theme.textTheme.bodyMedium?.copyWith(
                                    color: theme.colorScheme.onSurfaceVariant,
                                  ),
                                ),
                              ),
                            ],
                            if (moreCount > 0) ...[
                              const SizedBox(width: 6),
                              UiTag('另有 $moreCount 项'),
                            ],
                            // “待××”与时间信息重复，不显示。
                            if (!phase.isCompleted &&
                                status.isNotEmpty &&
                                !status.startsWith('待')) ...[
                              const SizedBox(width: 6),
                              UiTag(status),
                            ],
                          ],
                        ),
                        const SizedBox(height: 4),
                        Text(
                          item.title,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.titleMedium?.copyWith(
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                        const SizedBox(height: 2),
                      ],
                    ),
                    Text.rich(
                      TextSpan(
                        text: item.timeLabel,
                        children: [
                          if (remaining != null)
                            TextSpan(
                              text: ' · $remaining',
                              style: TextStyle(
                                color: urgent
                                    ? null
                                    : theme.colorScheme.onSurfaceVariant,
                                fontWeight: FontWeight.w400,
                              ),
                            ),
                        ],
                      ),
                      style: theme.textTheme.labelLarge?.copyWith(
                        color: urgent
                            ? UbaaTheme.warning(theme.colorScheme)
                            : theme.colorScheme.onPrimaryContainer,
                      ),
                    ),
                  ],
                ),
              ),
              if (trailing != null) trailing,
            ],
          ),
        ),
      ),
    );
  }

  Widget? _trailing(bool isSignin, SigninPhase phase, ColorScheme colors) {
    if (!isSignin) {
      return item.navigation == null
          ? null
          : Icon(Icons.chevron_right, color: colors.onSurfaceVariant);
    }
    if (phase == SigninPhase.ended) return null;
    return Padding(
      padding: const EdgeInsets.only(left: 8),
      child: Center(
        child: SigninQrButton(
          phase: phase,
          onOpen: onOpenSigninQr,
          onScan: onScanSignin,
        ),
      ),
    );
  }
}

/// 首页待办的剩余时间文案：有截止时间按截止时间，考试按开考时间或待定日期的日历天差。
String? uiHomeTodoRemaining(HomeTodo item, DateTime now) {
  if (item.deadline != null) return uiTodoRemaining(item.deadline, now);
  if (item.feature != FeatureId.exam) return null;
  if (item.startsAt != null) return uiTodoRemaining(item.startsAt, now);
  final days = DateTime.utc(
    item.sortTime.year,
    item.sortTime.month,
    item.sortTime.day,
  ).difference(DateTime.utc(now.year, now.month, now.day)).inDays;
  return days >= 1 ? '还有 $days 天' : null;
}

/// 截止或开始时间的相对说法（“还有 3 天”）；没有目标时间或已到达时为空。
String? uiTodoRemaining(DateTime? target, DateTime now) {
  if (target == null) return null;
  final left = target.difference(now);
  if (left <= Duration.zero) return null;
  if (left.inDays >= 1) return '还有 ${left.inDays} 天';
  if (left.inHours >= 1) return '还有 ${left.inHours} 小时';
  return '不到 1 小时';
}
