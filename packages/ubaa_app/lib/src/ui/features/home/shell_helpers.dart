import 'package:ubaa_app/domain.dart';
import 'package:flutter/material.dart';
import '../../shared/feedback.dart';
import '../../common/error_card.dart' show uiErrorDetailsAction;
import '../../shared/sync_status.dart' show uiFormatSyncTime, uiOldestUpdate;

String? homeSyncNotice(HomeState? home) {
  if (home == null) return null;
  if (home.offline) return '离线，显示已保存数据';
  final snapshots = [...home.sources.values, home.schedule.snapshot];
  final projection = home.projectionFailure;
  if (projection is UiError && projection.issueId != null ||
      home.week?.error != null ||
      snapshots.any(
        (s) =>
            s.status == FeatureLoadStatus.failure ||
            (s.error != null && s.status != FeatureLoadStatus.loading),
      )) {
    return '部分更新失败';
  }
  if (home.busy ||
      home.refining ||
      snapshots.any(
        (s) => s.refining || s.status == FeatureLoadStatus.loading,
      )) {
    return null;
  }
  if (snapshots.any((s) => s.status == FeatureLoadStatus.stale)) {
    final time =
        uiOldestUpdate([
          for (final s in snapshots)
            if (s.status == FeatureLoadStatus.stale)
              s.evidence?.fetchedAt ?? s.updatedAt,
        ]) ??
        home.updatedAt;
    return time == null ? null : '更新于 ${uiFormatSyncTime(time, now: home.now)}';
  }
  return null;
}

String _sourceStatus(FeatureSnapshot snapshot) {
  if (snapshot.error case final error?) {
    final title = error.title.replaceFirst('${snapshot.feature.title}：', '');
    return '更新失败：$title';
  }
  if (snapshot.status == FeatureLoadStatus.failure) return '更新失败';
  if (snapshot.refining || snapshot.status == FeatureLoadStatus.loading) {
    return '正在更新';
  }
  if (snapshot.status == FeatureLoadStatus.idle) return '尚未更新';
  if (snapshot.evidence?.complete == false) return '部分数据未更新完整';
  if (snapshot.status == FeatureLoadStatus.stale) {
    return snapshot.evidence?.origin == DataOrigin.persisted
        ? '显示已保存数据'
        : '显示上次数据';
  }
  return switch (snapshot.evidence?.origin) {
    DataOrigin.persisted => '显示已保存数据',
    DataOrigin.mixed => '更新完成，包含有效缓存',
    DataOrigin.online => '更新完成',
    null => snapshot.status == FeatureLoadStatus.empty ? '暂无数据' : '尚未更新',
  };
}

void showHomeSyncDetails(
  BuildContext context,
  HomeState home, {
  Future<void> Function(FeatureId)? retrySource,
}) {
  showDialog<void>(
    context: context,
    builder: (context) => AlertDialog(
      title: const Text('首页更新状态'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            for (final snapshot in {
              for (final s in home.sources.values) s.feature: s,
              FeatureId.schedule: home.schedule.snapshot,
            }.values)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 6),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '${snapshot.feature.title}：${_sourceStatus(snapshot)}',
                    ),
                    if (snapshot.error != null ||
                        snapshot.status == FeatureLoadStatus.failure) ...[
                      if (snapshot.error case final error?)
                        Text(
                          error.message,
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                      if (snapshot.evidence != null ||
                          snapshot.updatedAt != null &&
                              snapshot.details.isNotEmpty)
                        const Text('正在显示上次数据'),
                      Wrap(
                        children: [
                          if (!home.offline && retrySource != null)
                            TextButton(
                              onPressed: () {
                                Navigator.pop(context);
                                retrySource(snapshot.feature);
                              },
                              child: const Text('重新获取'),
                            ),
                          if (uiErrorDetailsAction(context, snapshot.error)
                              case final action?)
                            TextButton(
                              onPressed: action,
                              child: const Text('错误详情'),
                            ),
                        ],
                      ),
                    ],
                  ],
                ),
              ),
            if (home.week case final week?)
              Text('当前教学周：${week.error?.title ?? '已取得数据'}'),
            if (home.projectionFailure case final UiError issue
                when issue.issueId != null &&
                    !home.sources.values.any(
                      (s) => s.error?.issueId == issue.issueId,
                    )) ...[
              Text('待办更新失败：${issue.message}'),
              TextButton(
                onPressed: uiErrorDetailsAction(context, issue),
                child: const Text('错误详情'),
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('关闭'),
        ),
      ],
    ),
  );
}

Future<void> importAgendaSchedule(
  BuildContext context,
  String term,
  Future<void> Function(String)? save,
  VoidCallback openSchedule,
  Future<void> Function(Future<void> Function()) join,
) async {
  if (term.trim().isEmpty || save == null) {
    openSchedule();
    return;
  }
  try {
    await join(() => save(term));
  } on Object {
    if (context.mounted) {
      UbaaFeedback.show(context, '课表导入失败，请重试', kind: UbaaFeedbackKind.error);
    }
  }
}

Future<void> joinUiRefresh(
  Map<Object, Future<void>> pending,
  Object key,
  Future<void> Function() action,
) {
  final existing = pending[key];
  if (existing != null) return existing;
  late final Future<void> refresh;
  refresh = Future<void>.sync(action).whenComplete(() {
    if (identical(pending[key], refresh)) pending.remove(key);
  });
  pending[key] = refresh;
  return refresh;
}

YgdkReminderSettings? observedReminderProgress(
  YgdkReminderSettings? current,
  WeekPresentation week,
  YgdkOverview overview,
) {
  if (current == null ||
      !current.enabled ||
      !week.current ||
      week.responseTerm.trim().isEmpty)
    return null;
  final weekKey = '${week.responseTerm}:${week.number}';
  final summary = overview.summary;
  final weekDone =
      (summary.weekCount ?? -1) >= 4 && current.weekDoneKey != weekKey;
  final termDone =
      (summary.observedTermCount ?? 0) >= 16 &&
      current.termDoneKey != week.responseTerm;
  return !weekDone && !termDone
      ? null
      : current.copyWith(
          weekDoneKey: weekDone ? weekKey : null,
          termDoneKey: termDone ? week.responseTerm : null,
        );
}

FeatureReadNavigation gradeNoticeTarget(GradeScoreNotice notice) =>
    FeatureReadNavigation(
      feature: FeatureId.grades,
      query: FeatureQuery(term: notice.termCode),
    );

/// 体育课决定默认提醒，用户手动选择优先。
YgdkReminderSettings effectiveYgdkReminder(
  YgdkReminderSettings settings,
  bool hasPe,
) => settings.copyWith(
  enabled: settings.manualEnabled ?? (settings.enabled && hasPe),
);

ButtonStyle homeRailButtonStyle(ColorScheme colors) =>
    IconButton.styleFrom(minimumSize: const Size(56, 48)).copyWith(
      backgroundColor: WidgetStateProperty.resolveWith(
        (states) => states.contains(WidgetState.selected)
            ? colors.secondaryContainer
            : null,
      ),
      foregroundColor: WidgetStateProperty.resolveWith(
        (states) => states.contains(WidgetState.selected)
            ? colors.onSecondaryContainer
            : null,
      ),
    );

Widget homeRailScroll(BuildContext context, Widget child) =>
    ScrollConfiguration(
      behavior: ScrollConfiguration.of(context).copyWith(
        // 导航只在内容溢出时滚动，边界不随触摸板回弹。
        physics: const ClampingScrollPhysics(),
      ),
      child: child,
    );
