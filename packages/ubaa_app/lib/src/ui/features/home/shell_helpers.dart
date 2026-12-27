import 'package:flutter/material.dart';
import 'package:ubaa_app/domain.dart';
import '../../common/error_card.dart'
    show UiDiagnosticsScope, uiErrorDetailsAction;
import '../../common/tag.dart' show UiTag, UiTagTone;
import '../../shared/dialogs/sheet.dart' show UiSheetBody, showUiSheet;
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

UiTagTone _sourceTone(SlotState<ReadResult<dynamic>> slot) {
  if (_slotError(slot) != null) return UiTagTone.error;
  if (slot.isBusy || _slotRefining(slot)) return UiTagTone.primary;
  if (!slot.hasData) return UiTagTone.neutral;
  if (slot.data?.evidence?.complete == false || slot.stale) {
    return UiTagTone.warning;
  }
  return UiTagTone.neutral;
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
  showUiSheet<void>(
    context,
    builder: (sheetContext) {
      final theme = Theme.of(sheetContext);
      final colors = theme.colorScheme;
      final muted = theme.textTheme.bodySmall?.copyWith(
        color: colors.onSurfaceVariant,
      );
      final projectionDetails = uiErrorDetailsAction(
        sheetContext,
        projectionIssue,
      );
      final showProjectionLogin =
          projectionIssue != null &&
          projectionIssue.action == UiErrorAction.login &&
          login != null;
      final items = <Widget>[
        for (final MapEntry(key: feature, value: slot) in entries.entries)
          _SyncDetailItem(
            title: feature.title,
            tag: UiTag(_sourceStatus(feature, slot), tone: _sourceTone(slot)),
            body: [
              if (_slotError(slot) case final error?) ...[
                Text(error.message, style: muted),
                if (slot.data?.evidence != null ||
                    (slot.updatedAt != null && slot.hasData))
                  Text('正在显示上次数据', style: muted),
                Wrap(
                  spacing: 4,
                  children: [
                    if (error.action == UiErrorAction.login && login != null)
                      TextButton(
                        onPressed: () {
                          Navigator.pop(sheetContext);
                          if (context.mounted) login(context);
                        },
                        child: const Text('重新登录'),
                      )
                    else if (!home.offline && retrySource != null)
                      TextButton(
                        onPressed: () {
                          Navigator.pop(sheetContext);
                          retrySource(feature);
                        },
                        child: const Text('重新获取'),
                      ),
                    if (uiErrorDetailsAction(sheetContext, error)
                        case final action?)
                      TextButton(onPressed: action, child: const Text('错误详情')),
                  ],
                ),
              ],
            ],
          ),
        if (home.scheduleWeeks?.data != null || weeksError != null)
          _SyncDetailItem(
            title: '当前教学周：${weeksError?.title ?? '已取得数据'}',
            tag: UiTag(
              weeksError != null ? '更新失败' : '已更新',
              tone: weeksError != null ? UiTagTone.error : UiTagTone.neutral,
            ),
            body: [
              if (weeksError != null) ...[
                Text(weeksError.message, style: muted),
                if ((weeksError.action == UiErrorAction.login &&
                        login != null) ||
                    uiErrorDetailsAction(sheetContext, weeksError) != null)
                  Wrap(
                    spacing: 4,
                    children: [
                      if (weeksError.action == UiErrorAction.login &&
                          login != null)
                        TextButton(
                          onPressed: () {
                            Navigator.pop(sheetContext);
                            if (context.mounted) login(context);
                          },
                          child: const Text('重新登录'),
                        ),
                      if (uiErrorDetailsAction(sheetContext, weeksError)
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
        if (projectionIssue != null &&
            (showProjectionLogin || projectionDetails != null))
          _SyncDetailItem(
            title: '待办更新失败：${projectionIssue.message}',
            tag: const UiTag('更新失败', tone: UiTagTone.error),
            body: [
              Wrap(
                spacing: 4,
                children: [
                  if (showProjectionLogin)
                    TextButton(
                      onPressed: () {
                        Navigator.pop(sheetContext);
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
          ),
      ];
      return UiSheetBody(
        title: '首页更新状态',
        actions: [
          OutlinedButton(
            onPressed: () => Navigator.pop(sheetContext),
            child: const Text('关闭'),
          ),
        ],
        children: [
          for (final (i, item) in items.indexed) ...[
            if (i > 0) const Divider(height: 1),
            item,
          ],
        ],
      );
    },
  );
}

class _SyncDetailItem extends StatelessWidget {
  const _SyncDetailItem({
    required this.title,
    required this.tag,
    this.body = const [],
  });

  final String title;
  final Widget tag;
  final List<Widget> body;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Expanded(
                child: Text(
                  title,
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Flexible(child: tag),
            ],
          ),
          if (body.isNotEmpty) ...[const SizedBox(height: 4), ...body],
        ],
      ),
    );
  }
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

/// 体育课决定默认提醒，用户手动选择优先；体育课结果未就绪且未手动指定时返回 `null`。
YgdkReminderSettings? effectiveYgdkReminder(
  YgdkReminderSettings settings,
  bool? hasPe,
) {
  if (settings.manualEnabled case final manual?) {
    return settings.copyWith(enabled: manual);
  }
  if (!settings.enabled) return settings;
  if (hasPe == null) return null;
  return settings.copyWith(enabled: hasPe);
}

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
