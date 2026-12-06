import 'package:flutter/material.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import '../../shared/loading.dart';
import '../../shared/schedule_values.dart';
import '../../shared/text.dart';
import '../../common/state_panel.dart';
import '../../common/tag.dart';
import '../../common/section.dart' show UiSectionHeader;

typedef HomeScheduleRoute = ({String label, ConnectionMode? route});

class HomeScheduleSection extends StatefulWidget {
  const HomeScheduleSection({
    super.key,
    required this.state,
    required this.now,
    required this.onOpenSchedule,
    this.weekResult,
    this.onRetry,
    this.trailing,
  });
  final HomeScheduleState state;
  final DateTime now;
  final FeatureResult? weekResult;
  final VoidCallback onOpenSchedule;
  final VoidCallback? onRetry;
  final Widget? trailing;

  @override
  State<HomeScheduleSection> createState() => _HomeScheduleSectionState();
}

class _HomeScheduleSectionState extends State<HomeScheduleSection> {
  String? _dayKey;
  bool _wasSkeleton = false;
  bool _hadResolved = false;
  bool _fadedIn = false;
  List<FeatureDetail> _lastCourses = const [];

  @override
  Widget build(BuildContext context) {
    final state = widget.state;
    final day = state.day, tomorrow = state.tomorrow;
    final dayKey = '${day.year}-${day.month}-${day.day}:$tomorrow';
    if (_dayKey != dayKey) {
      _dayKey = dayKey;
      _wasSkeleton = false;
      _hadResolved = false;
      _fadedIn = false;
      _lastCourses = const [];
    }
    final snapshot = state.snapshot;
    final courses =
        snapshot.details
            .where((d) => d.presentation is TodayCoursePresentation)
            .toList()
          ..sort((a, b) => uiCourseStart(a).compareTo(uiCourseStart(b)));
    final overview = snapshot.overview;
    final week = overview is HomeScheduleOverview
        ? homeWeekOn([overview.week], day)
        : homeWeekOn(
            widget.weekResult?.details
                    .map((d) => d.presentation)
                    .whereType<WeekPresentation>() ??
                [],
            day,
          );
    final error = snapshot.error;
    final loading =
        snapshot.status == FeatureLoadStatus.loading &&
        (snapshot.evidence == null && snapshot.updatedAt == null);
    if (courses.isNotEmpty) {
      _lastCourses = courses;
    }
    final effectiveCourses = courses.isNotEmpty
        ? courses
        : (_hadResolved &&
              snapshot.status == FeatureLoadStatus.loading &&
              _lastCourses.isNotEmpty)
        ? _lastCourses
        : courses;
    if (effectiveCourses.isEmpty &&
        !loading &&
        snapshot.status != FeatureLoadStatus.loading) {
      _lastCourses = const [];
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        UiSectionHeader(
          title: tomorrow ? '明日课表' : '今日课表',
          titleTooltip: '打开课表',
          onTitleTap: widget.onOpenSchedule,
          subtitle:
              '${day.month}月${day.day}日 · ${uiWeekdays[day.weekday - 1]}${week == null ? '' : ' · 第${week.number}周'}',
          trailing: widget.trailing,
        ),
        AnimatedSize(
          duration: const Duration(milliseconds: 200),
          alignment: Alignment.topCenter,
          child: _buildBody(loading, effectiveCourses),
        ),
        if (error != null)
          UiInlineRetry(
            message: error.message,
            error: error,
            onRetry: widget.onRetry,
          ),
      ],
    );
  }

  Widget _fadeOnce(Widget child) {
    if (!_wasSkeleton || _fadedIn) return child;
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: 1),
      duration: const Duration(milliseconds: 200),
      onEnd: () => _fadedIn = true,
      builder: (context, opacity, child) =>
          Opacity(opacity: opacity, child: child),
      child: child,
    );
  }

  Widget _buildBody(bool loading, List<FeatureDetail> courses) {
    final state = widget.state;
    final day = state.day, tomorrow = state.tomorrow, remote = state.remote;
    final snapshot = state.snapshot;
    if (courses.isNotEmpty) {
      _hadResolved = true;
      return _fadeOnce(
        Column(
          key: const ValueKey('home-schedule-courses'),
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (final detail in courses)
              Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: _CourseCard(
                  detail: detail,
                  day: day,
                  now: widget.now,
                  onTap: widget.onOpenSchedule,
                ),
              ),
          ],
        ),
      );
    }
    final isInitialUnresolved =
        !_hadResolved &&
        (loading ||
            (!remote &&
                snapshot.evidence == null &&
                snapshot.updatedAt == null &&
                snapshot.status == FeatureLoadStatus.idle));
    if (isInitialUnresolved) {
      _wasSkeleton = true;
      return const LoadingPlaceholder(
        key: ValueKey('home-schedule-skeleton'),
        compact: true,
      );
    }
    _hadResolved = true;
    final error = snapshot.error;
    return _fadeOnce(
      Card(
        key: const ValueKey('home-schedule-empty'),
        child: ListTile(
          leading: const Icon(Icons.calendar_today),
          title: Text(
            error != null
                ? '课表读取失败，请重试'
                : remote
                ? snapshot.status == FeatureLoadStatus.idle
                      ? '暂无今日课表'
                      : tomorrow
                      ? '明天没有课程安排'
                      : '今天没有课程安排'
                // 本地完整缓存与联网确认的空课表用同一文案，刷新后不跳变。
                : (snapshot.evidence?.origin == DataOrigin.persisted &&
                          snapshot.evidence!.complete) ||
                      snapshot.status == FeatureLoadStatus.empty
                ? '今天没有课程安排'
                : '暂无课程安排',
          ),
          trailing: const Icon(Icons.chevron_right),
          onTap: widget.onOpenSchedule,
        ),
      ),
    );
  }
}

class _CourseCard extends StatelessWidget {
  const _CourseCard({
    required this.detail,
    required this.day,
    required this.now,
    required this.onTap,
  });
  static final _timeSplitPattern = RegExp(r'\s*[-—–~]\s*');
  final FeatureDetail detail;
  final DateTime day, now;
  final VoidCallback onTap;
  @override
  Widget build(BuildContext context) {
    final course = detail.presentation! as TodayCoursePresentation;
    final status = homeCourseStatus(course, day, now);
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final active = status == '进行中';
    final ended = status == '已结束';
    // 上游时间段用连字符，拆成起止两行，与待办的长横线写法一致。
    final times = (uiNonBlank(course.time) ?? '')
        .split(_timeSplitPattern)
        .where((t) => t.isNotEmpty)
        .toList();
    final place = uiNonBlank(course.place);
    Color dim(Color color) =>
        ended ? color.withValues(alpha: color.a * .6) : color;
    final primaryText = dim(colors.onSurface);
    final muted = dim(colors.onSurfaceVariant);
    final timeWidth = MediaQuery.textScalerOf(
      context,
    ).scale(76).clamp(76.0, 128.0);
    return Card(
      child: InkWell(
        onTap: onTap,
        child: Stack(
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                // 时间列等宽，多张卡片的起止时间上下对齐；随系统字号放大，
                // 最宽限制在卡片的三分之一以内，超出时整体缩小而不折行。
                SizedBox(
                  width: timeWidth,
                  child: _timeColumn(theme, times, primaryText, muted),
                ),
                const SizedBox(width: 3),
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(14, 14, 8, 14),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Text(
                          detail.title,
                          style: theme.textTheme.titleMedium?.copyWith(
                            color: primaryText,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                        if (place != null) ...[
                          const SizedBox(height: 4),
                          Row(
                            children: [
                              Icon(
                                Icons.place_outlined,
                                size: 16,
                                color: muted,
                              ),
                              const SizedBox(width: 4),
                              Flexible(
                                child: Text(
                                  place,
                                  style: theme.textTheme.bodyMedium?.copyWith(
                                    color: muted,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
                // “未开始”是默认状态，不再逐张标注；进行中、已结束、时间待定等照常显示。
                if (status != '未开始')
                  Padding(
                    padding: const EdgeInsets.only(right: 12),
                    child: Center(
                      child: UiTag(
                        status,
                        color: ended ? muted : null,
                        tone: active ? UiTagTone.primary : UiTagTone.neutral,
                      ),
                    ),
                  ),
              ],
            ),
            Positioned(
              left: timeWidth,
              top: 14,
              bottom: 14,
              width: 3,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: dim(active ? colors.primary : colors.outlineVariant),
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _timeColumn(
    ThemeData theme,
    List<String> times,
    Color primaryText,
    Color muted,
  ) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 14),
    child: Column(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        if (times.isNotEmpty)
          FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(
              times.first,
              maxLines: 1,
              style: theme.textTheme.titleMedium?.copyWith(
                color: primaryText,
                fontWeight: FontWeight.w500,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ),
        if (times.length > 1)
          FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(
              times.last,
              maxLines: 1,
              style: theme.textTheme.bodySmall?.copyWith(
                color: muted,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ),
      ],
    ),
  );
}
