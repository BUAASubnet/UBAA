import 'package:flutter/material.dart';
import 'package:ubaa_app/domain.dart';
import '../../common/error_card.dart'
    show UiDiagnosticsScope, uiErrorDetailsAction;
import '../../shared/feedback.dart';
import '../../shared/sync_status.dart' show uiFormatSyncTime, uiOldestUpdate;

UiError? _slotError(SlotState<ReadResult<dynamic>> slot) =>
    slot.issue ?? slot.data?.partialError;

bool _sameSlotIssue(UiError? slotError, UiError issue) {
  if (slotError == null) return false;
  if (issue.issueId != null && slotError.issueId == issue.issueId) return true;
  return slotError == issue;
}

bool _slotFailed(SlotState<ReadResult<dynamic>> slot) =>
    (slot.issue != null && !slot.hasData) ||
    (_slotError(slot) != null && !slot.isBusy);

bool _slotRefining(SlotState<ReadResult<dynamic>> slot) =>
    slot.activity == SyncActivity.silentRevalidating && slot.hasData;

bool _slotStale(SlotState<ReadResult<dynamic>> slot) =>
    slot.hasData &&
    !slot.isBusy &&
    (slot.stale || slot.data?.partialError != null);

String? homeSyncNotice(HomeState? home) {
  if (home == null) return null;
  if (home.offline) return '离线，显示已保存数据';
  final slots = <SlotState<ReadResult<dynamic>>>[
    ...home.sourceSlots.values,
    home.schedule.slot,
  ];
  final projection = home.projectionFailure;
  final weeksError =
      home.scheduleWeeks?.issue ?? home.scheduleWeeks?.data?.partialError;
  if (projection is UiError && projection.issueId != null ||
      weeksError != null ||
      slots.any(_slotFailed)) {
    return '部分更新失败';
  }
  if (home.busy ||
      home.refining ||
      slots.any((s) => _slotRefining(s) || s.isBusy)) {
    return null;
  }
  if (slots.any(_slotStale)) {
    final time =
        uiOldestUpdate([
          for (final s in slots)
            if (_slotStale(s)) s.data?.evidence?.fetchedAt ?? s.updatedAt,
        ]) ??
        home.updatedAt;
    return time == null ? null : '更新于 ${uiFormatSyncTime(time, now: home.now)}';
  }
  return null;
}

String _sourceStatus(FeatureId feature, SlotState<ReadResult<dynamic>> slot) {
  final error = _slotError(slot);
  if (error != null) {
    final title = error.title.replaceFirst('${feature.title}：', '');
    return '更新失败：$title';
  }
  if (slot.isBusy || _slotRefining(slot)) {
    return '正在更新';
  }
  if (!slot.hasData) return '尚未更新';
  final evidence = slot.data?.evidence;
  if (evidence?.complete == false) return '部分数据未更新完整';
  if (slot.stale) {
    return evidence?.origin == DataOrigin.persisted ? '显示已保存数据' : '显示上次数据';
  }
  return switch (evidence?.origin) {
    DataOrigin.persisted => '显示已保存数据',
    DataOrigin.mixed => '更新完成，包含有效缓存',
    DataOrigin.online => '更新完成',
    null => '更新完成',
  };
}

void showHomeSyncDetails(
  BuildContext context,
  HomeState home, {
  Future<void> Function(FeatureId)? retrySource,
}) {
  final entries = <FeatureId, SlotState<ReadResult<dynamic>>>{
    ...home.sourceSlots,
    FeatureId.schedule: home.schedule.slot,
  };
  final weeksError =
      home.scheduleWeeks?.issue ?? home.scheduleWeeks?.data?.partialError;
  final projectionIssue = switch (home.projectionFailure) {
    final UiError issue
        when !home.sourceSlots.values.any(
          (s) => _sameSlotIssue(_slotError(s), issue),
        ) =>
      issue,
    _ => null,
  };
  final login = UiDiagnosticsScope.of(context)?.onLogin;
  showDialog<void>(
    context: context,
    builder: (dialogContext) {
      final projectionDetails = uiErrorDetailsAction(
        dialogContext,
        projectionIssue,
      );
      final showProjectionLogin =
          projectionIssue != null &&
          projectionIssue.action == UiErrorAction.login &&
          login != null;
      return AlertDialog(
        title: const Text('首页更新状态'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              for (final MapEntry(key: feature, value: slot) in entries.entries)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 6),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('${feature.title}：${_sourceStatus(feature, slot)}'),
                      if (_slotError(slot) case final error?) ...[
                        Text(
                          error.message,
                          style: Theme.of(dialogContext).textTheme.bodySmall,
                        ),
                        if (slot.data?.evidence != null ||
                            (slot.updatedAt != null && slot.hasData))
                          const Text('正在显示上次数据'),
                        Wrap(
                          children: [
                            if (error.action == UiErrorAction.login &&
                                login != null)
                              TextButton(
                                onPressed: () {
                                  Navigator.pop(dialogContext);
                                  if (context.mounted) login(context);
                                },
                                child: const Text('重新登录'),
                              )
                            else if (!home.offline && retrySource != null)
                              TextButton(
                                onPressed: () {
                                  Navigator.pop(dialogContext);
                                  retrySource(feature);
                                },
                                child: const Text('重新获取'),
                              ),
                            if (uiErrorDetailsAction(dialogContext, error)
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
              if (home.scheduleWeeks?.data != null || weeksError != null)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 6),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('当前教学周：${weeksError?.title ?? '已取得数据'}'),
                      if (weeksError != null) ...[
                        Text(
                          weeksError.message,
                          style: Theme.of(dialogContext).textTheme.bodySmall,
                        ),
                        if ((weeksError.action == UiErrorAction.login &&
                                login != null) ||
                            uiErrorDetailsAction(dialogContext, weeksError) !=
                                null)
                          Wrap(
                            children: [
                              if (weeksError.action == UiErrorAction.login &&
                                  login != null)
                                TextButton(
                                  onPressed: () {
                                    Navigator.pop(dialogContext);
                                    if (context.mounted) login(context);
                                  },
                                  child: const Text('重新登录'),
                                ),
                              if (uiErrorDetailsAction(
                                    dialogContext,
                                    weeksError,
                                  )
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
              if (projectionIssue != null &&
                  (showProjectionLogin || projectionDetails != null)) ...[
                Text('待办更新失败：${projectionIssue.message}'),
                Wrap(
                  children: [
                    if (showProjectionLogin)
                      TextButton(
                        onPressed: () {
                          Navigator.pop(dialogContext);
                          if (context.mounted) login(context);
                        },
                        child: const Text('重新登录'),
                      ),
                    if (projectionDetails != null)
                      TextButton(
                        onPressed: projectionDetails,
                        child: const Text('错误详情'),
                      ),
                  ],
                ),
              ],
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('关闭'),
          ),
        ],
      );
    },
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
  } on Object catch (error) {
    if (context.mounted) {
      UbaaFeedback.showError(
        context,
        error is UiError ? error.message : '课表导入失败，请重试',
        error,
      );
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
  Week week,
  YgdkOverview overview,
) {
  if (current == null ||
      !current.enabled ||
      !week.curWeek ||
      week.term.trim().isEmpty) {
    return null;
  }
  final weekKey = '${week.term}:${week.serialNumber}';
  final summary = overview.summary;
  final weekDone =
      (summary.weekCount ?? -1) >= 4 && current.weekDoneKey != weekKey;
  final termDone =
      (summary.observedTermCount ?? 0) >= 16 &&
      current.termDoneKey != week.term;
  return !weekDone && !termDone
      ? null
      : current.copyWith(
          weekDoneKey: weekDone ? weekKey : null,
          termDoneKey: termDone ? week.term : null,
        );
}

FeatureNavigationTarget gradeNoticeTarget(GradeScoreNotice notice) =>
    OpenFeatureRootTarget(feature: FeatureId.grades, term: notice.termCode);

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
