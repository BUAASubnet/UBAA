import 'dart:async';

import 'package:clock/clock.dart';
import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:ubaa_app/domain.dart';

import '../../common/agenda_colors.dart' show uiAgendaSourceColor;
import '../../shared/feedback.dart' show UbaaFeedback, UbaaFeedbackKind;
import '../../shared/text.dart' show uiNonBlank;
import '../../shared/when.dart'
    show uiCampusNow, uiClock, uiDay, uiDeadlineHint, uiDisplayDeadline;
import '../../theme.dart' show UbaaTheme, UiDisplayPreferencesScope;
import '../agenda/entry_actions.dart'
    show
        agendaCompleteLocal,
        agendaDeleteLocalEntry,
        agendaEditLocalEntry,
        agendaShowLocalDetailSheet;
import '../agenda/format.dart' show AgendaAccess, agendaCachedValue;

/// 课程作业区展示的自建待办卡片，支持直接勾选完成与打开详情。
class CourseHubLocalTodoCard extends StatelessWidget {
  const CourseHubLocalTodoCard({
    super.key,
    required this.entry,
    required this.now,
    this.busy = false,
    this.onToggleComplete,
    this.onTap,
  });

  final AgendaEntry entry;
  final DateTime now;
  final bool busy;
  final VoidCallback? onToggleComplete;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final local = entry.local;
    if (local == null) return const SizedBox.shrink();
    final content = local.content;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final accent = uiAgendaSourceColor(
      null,
      scheme,
      title: content.title,
      customColor: content.color,
    );
    return Card.outlined(
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(UbaaTheme.cardRadius),
        side: BorderSide(color: scheme.outlineVariant),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        borderRadius: BorderRadius.circular(UbaaTheme.cardRadius),
        onTap: onTap,
        child: IntrinsicHeight(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Container(width: 4, color: accent),
              Padding(
                padding: const EdgeInsets.only(left: 4),
                child: Center(
                  child: Checkbox(
                    key: ValueKey(
                      'course-hub-local-todo-check-${local.itemId}:${local.recurrenceId}',
                    ),
                    value: entry.completed,
                    onChanged: onToggleComplete == null || busy
                        ? null
                        : (_) => onToggleComplete!(),
                  ),
                ),
              ),
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(4, 12, 16, 12),
                  child: Row(
                    children: [
                      Expanded(
                        child: _buildDetails(
                          theme,
                          content,
                          adjustMidnight:
                              UiDisplayPreferencesScope.adjustMidnightDeadlineOf(
                                context,
                              ),
                        ),
                      ),
                      if (onTap != null) ...[
                        const SizedBox(width: 4),
                        Icon(
                          Icons.chevron_right,
                          size: 20,
                          color: scheme.onSurfaceVariant,
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildDetails(
    ThemeData theme,
    AgendaContent content, {
    required bool adjustMidnight,
  }) {
    final scheme = theme.colorScheme;
    final due = agendaCachedValue(content.due);
    final displayDue = due == null
        ? null
        : uiDisplayDeadline(due, adjustMidnight: adjustMidnight);
    final hint = due == null || entry.completed
        ? null
        : uiDeadlineHint(due, now: now, adjustMidnight: adjustMidnight);
    final overdue = due != null && !entry.completed && !due.isAfter(now);
    final dueSoon =
        due != null &&
        !entry.completed &&
        due.isAfter(now) &&
        due.difference(now) <= const Duration(days: 3);
    final muted = theme.textTheme.bodySmall?.copyWith(
      color: scheme.onSurfaceVariant,
    );
    final meta = [?uiNonBlank(content.location), ?uiNonBlank(content.notes)];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        Text(
          content.title,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: theme.textTheme.titleMedium?.copyWith(
            fontWeight: FontWeight.w500,
            color: entry.completed ? scheme.onSurfaceVariant : null,
            decoration: entry.completed ? TextDecoration.lineThrough : null,
          ),
        ),
        const SizedBox(height: 4),
        Text.rich(
          TextSpan(
            children: [
              TextSpan(
                text: displayDue == null
                    ? '无日期'
                    : '截止 ${uiDay(displayDue, now: now)} ${uiClock(displayDue)}',
              ),
              if (hint != null)
                TextSpan(
                  text: ' · $hint',
                  style: overdue || dueSoon
                      ? TextStyle(
                          color: overdue
                              ? scheme.error
                              : UbaaTheme.warning(scheme),
                          fontWeight: FontWeight.w500,
                        )
                      : null,
                ),
            ],
          ),
          style: muted,
        ),
        if (meta.isNotEmpty)
          Text(
            meta.join(' · '),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: muted,
          ),
      ],
    );
  }
}

/// 课程主页与全部作业页共用的自建待办操作（勾选完成、详情、编辑、删除）。
final class CourseHubLocalTodoInteractor {
  CourseHubLocalTodoInteractor({
    required this.context,
    required this.isMounted,
    required this.setBusy,
    required this.isBusy,
    this.agendaAccess,
    this.courseHub,
  });

  final BuildContext Function() context;
  final bool Function() isMounted;
  final ValueChanged<bool> setBusy;
  final bool Function() isBusy;
  AgendaAccess? agendaAccess;
  ValueListenable<CourseHubSnapshot>? courseHub;

  final scopeGeneration = ValueNotifier<int>(0);

  void updateScope(AgendaAccess? previous, AgendaAccess? next) {
    if (previous?.service != next?.service ||
        previous?.service?.accountId != next?.service?.accountId) {
      scopeGeneration.value++;
    }
    agendaAccess = next;
  }

  void dispose() {
    scopeGeneration.value++;
    scopeGeneration.dispose();
  }

  bool _current(int token, AgendaService service, String accountId) =>
      isMounted() &&
      token == scopeGeneration.value &&
      agendaAccess?.service == service &&
      service.accountId == accountId;

  Future<void> _runChange(
    int token,
    AgendaService service,
    String accountId,
    Future<void> Function() action,
  ) async {
    setBusy(true);
    try {
      await action();
      if (!_current(token, service, accountId)) return;
      agendaAccess?.onChanged?.call();
    } on Object {
      if (_current(token, service, accountId)) {
        UbaaFeedback.show(context(), '操作失败，请重试', kind: UbaaFeedbackKind.error);
      }
    } finally {
      if (isMounted()) setBusy(false);
    }
  }

  Future<void> toggleComplete(AgendaEntry entry) async {
    final service = agendaAccess?.service;
    final local = entry.local;
    final accountId = service?.accountId;
    if (isBusy() || service == null || local == null || accountId == null) {
      return;
    }
    final token = scopeGeneration.value;
    await _runChange(
      token,
      service,
      accountId,
      () => agendaCompleteLocal(service, local, !entry.completed),
    );
  }

  Future<void> openDetail(
    AgendaEntry entry, {
    VoidCallback? onOpenCourse,
  }) async {
    final service = agendaAccess?.service;
    final local = entry.local;
    final accountId = service?.accountId;
    if (local == null) return;
    final token = scopeGeneration.value;
    await agendaShowLocalDetailSheet(
      context(),
      entry: entry,
      generation: scopeGeneration,
      isCurrent: () => isMounted() && token == scopeGeneration.value,
      busy: isBusy() || service == null || accountId == null,
      onComplete: () => unawaited(toggleComplete(entry)),
      onEdit: () => unawaited(_edit(entry)),
      onDelete: () => unawaited(_delete(entry)),
      onOpenCourse: onOpenCourse,
    );
  }

  Future<void> _edit(AgendaEntry entry) async {
    final service = agendaAccess?.service;
    final local = entry.local;
    final accountId = service?.accountId;
    if (isBusy() || service == null || local == null || accountId == null) {
      return;
    }
    final token = scopeGeneration.value;
    final done = await agendaEditLocalEntry(
      context(),
      entry: entry,
      service: () => service,
      generation: scopeGeneration,
      isCurrent: () => _current(token, service, accountId),
      now: uiCampusNow(),
      courseHub: courseHub,
      buildConflictQuery: (start, end) => AgendaQuery(
        route: ConnectionMode.direct,
        term: agendaAccess?.term ?? '',
        from: agendaDate(start),
        to: agendaDate(end),
        now: agendaTime(campusDate(clock.now())),
        includeHidden: true,
        ygdkEnabled: false,
        ygdkWeekDone: false,
        ygdkTermDone: false,
      ),
    );
    if (done && _current(token, service, accountId)) {
      agendaAccess?.onChanged?.call();
    }
  }

  Future<void> _delete(AgendaEntry entry) async {
    final service = agendaAccess?.service;
    final local = entry.local;
    final accountId = service?.accountId;
    if (isBusy() || service == null || local == null || accountId == null) {
      return;
    }
    final token = scopeGeneration.value;
    await agendaDeleteLocalEntry(
      context(),
      entry: entry,
      service: service,
      generation: scopeGeneration,
      isCurrent: () => _current(token, service, accountId),
      runChange: (action) => _runChange(token, service, accountId, action),
    );
  }
}
