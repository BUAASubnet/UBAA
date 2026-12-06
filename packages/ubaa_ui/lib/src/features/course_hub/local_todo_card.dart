import 'dart:async';

import 'package:clock/clock.dart';
import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:ubaa_domain/ubaa_domain.dart';

import '../../common/agenda_colors.dart' show uiAgendaSourceColor;
import '../../shared/dialogs/confirmation.dart' show uiDangerButtonStyle;
import '../../shared/dialogs/form_page.dart' show showUiPage;
import '../../shared/dialogs/scope_boundary.dart' show UiScopeBoundary;
import '../../shared/dialogs/sheet.dart' show UiSheetBody, showUiSheet;
import '../../shared/feedback.dart' show UbaaFeedback, UbaaFeedbackKind;
import '../../shared/text.dart' show uiNonBlank;
import '../../shared/when.dart' show uiCampusNow, uiClock, uiDay, uiDeadlineHint;
import '../../theme.dart' show UbaaTheme;
import '../agenda/calendar_values.dart' show agendaContentConflicts;
import '../agenda/detail_content.dart' show AgendaDetailContent;
import '../agenda/editor.dart' show AgendaEditor;
import '../agenda/format.dart' show AgendaAccess, agendaCachedValue, recurrenceAt;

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
    final due = agendaCachedValue(content.due);
    final hint = due == null || entry.completed
        ? null
        : uiDeadlineHint(due, now: now);
    final overdue = due != null && !entry.completed && !due.isAfter(now);
    final dueSoon =
        due != null &&
        !entry.completed &&
        due.isAfter(now) &&
        due.difference(now) <= const Duration(days: 3);
    final muted = theme.textTheme.bodySmall?.copyWith(
      color: scheme.onSurfaceVariant,
    );
    final meta = [
      ?uiNonBlank(content.location),
      ?uiNonBlank(content.notes),
    ];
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
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Text(
                              content.title,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.titleMedium?.copyWith(
                                fontWeight: FontWeight.w500,
                                color: entry.completed
                                    ? scheme.onSurfaceVariant
                                    : null,
                                decoration: entry.completed
                                    ? TextDecoration.lineThrough
                                    : null,
                              ),
                            ),
                            const SizedBox(height: 4),
                            Text.rich(
                              TextSpan(
                                children: [
                                  TextSpan(
                                    text: due == null
                                        ? '无日期'
                                        : '截止 ${uiDay(due, now: now)} ${uiClock(due)}',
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

  Widget _bound(Widget child) =>
      UiScopeBoundary(generation: scopeGeneration, child: child);

  Future<void> toggleComplete(AgendaEntry entry) async {
    final service = agendaAccess?.service;
    final local = entry.local;
    final accountId = service?.accountId;
    if (isBusy() || service == null || local == null || accountId == null) {
      return;
    }
    final token = scopeGeneration.value;
    setBusy(true);
    try {
      await service.complete(
        local.itemId,
        recurrenceAt(local),
        !entry.completed,
        agendaTime(campusDate(clock.now())),
      );
      if (!_current(token, service, accountId)) return;
      agendaAccess?.onChanged?.call();
    } on Object {
      if (_current(token, service, accountId)) {
        UbaaFeedback.show(
          context(),
          '操作失败，请重试',
          kind: UbaaFeedbackKind.error,
        );
      }
    } finally {
      if (isMounted()) setBusy(false);
    }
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
    await showUiSheet<void>(
      context(),
      builder: (sheet) {
        void action(VoidCallback run) {
          if (!isMounted() || token != scopeGeneration.value) return;
          Navigator.pop(sheet);
          run();
        }

        return _bound(
          AgendaDetailContent(
            entry: entry,
            conflicts: const [],
            busy: isBusy() || service == null || accountId == null,
            modal: true,
            onClose: () => Navigator.pop(sheet),
            onComplete: () =>
                action(() => unawaited(toggleComplete(entry))),
            onEdit: () => action(() => unawaited(_edit(entry))),
            onDelete: () => action(() => unawaited(_delete(entry))),
            onSaveNote: (_) {},
            onHide: () {},
            onOpenSchool: () {},
            onOpenCourse: onOpenCourse == null
                ? null
                : () => action(onOpenCourse),
          ),
        );
      },
    );
  }

  Future<AgendaItem?> _loadItem(
    String id,
    int token,
    AgendaService service,
    String accountId,
  ) async {
    try {
      final item = await service.get(id);
      return _current(token, service, accountId) ? item : null;
    } on Object {
      if (_current(token, service, accountId)) {
        UbaaFeedback.show(
          context(),
          '事项读取失败，请重试',
          kind: UbaaFeedbackKind.error,
        );
      }
      return null;
    }
  }

  Future<AgendaEditScope?> _chooseScope() => showUiSheet<AgendaEditScope>(
    context(),
    builder: (sheet) => _bound(
      UiSheetBody(
        title: '处理重复事项',
        children: [
          for (final (scope, label, icon) in [
            (AgendaEditScope.thisOccurrence, '仅此次', Icons.event_outlined),
            (AgendaEditScope.thisAndFuture, '此次及以后', Icons.redo),
            (AgendaEditScope.all, '全部', Icons.event_repeat_outlined),
          ])
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: Icon(icon),
              title: Text(label),
              onTap: () => Navigator.pop(sheet, scope),
            ),
        ],
      ),
    ),
  );

  Future<void> _edit(AgendaEntry entry) async {
    final service = agendaAccess?.service;
    final local = entry.local;
    final accountId = service?.accountId;
    if (isBusy() || service == null || local == null || accountId == null) {
      return;
    }
    final token = scopeGeneration.value;
    final item = await _loadItem(local.itemId, token, service, accountId);
    if (item == null || !_current(token, service, accountId)) return;
    final scope = item.rrule == null
        ? AgendaEditScope.all
        : await _chooseScope();
    if (scope == null || !_current(token, service, accountId)) return;
    final now = uiCampusNow();
    final done = await showUiPage<bool>(
      context(),
      builder: (_) => _bound(
        AgendaEditor(
          service: service,
          boundary: _bound,
          isCurrent: () => _current(token, service, accountId),
          item: item,
          occurrence: local,
          scope: scope,
          now: now,
          courseHub: courseHub,
          findConflicts: (content) async {
            final start = agendaCachedValue(content.start),
                end = agendaCachedValue(content.end);
            if (start == null || end == null) return [];
            try {
              final value = await service.query(
                AgendaQuery(
                  route: ConnectionMode.direct,
                  term: agendaAccess?.term ?? '',
                  from: agendaDate(agendaDay(start)),
                  to: agendaDate(agendaDay(end).add(const Duration(days: 1))),
                  now: agendaTime(campusDate(clock.now())),
                  includeHidden: true,
                  ygdkEnabled: false,
                  ygdkWeekDone: false,
                  ygdkTermDone: false,
                ),
              );
              if (_current(token, service, accountId)) {
                return agendaContentConflicts(content, value.entries);
              }
            } on Object {
              if (_current(token, service, accountId)) rethrow;
            }
            return null;
          },
        ),
      ),
    );
    if (done == true && _current(token, service, accountId)) {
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
    final item = await _loadItem(local.itemId, token, service, accountId);
    if (item == null || !_current(token, service, accountId)) return;
    final scope = item.rrule != null
        ? await _chooseScope()
        : await showDialog<AgendaEditScope>(
            context: context(),
            builder: (dialog) => _bound(
              AlertDialog(
                title: const Text('删除事项？'),
                content: Text(item.content.title),
                actions: [
                  TextButton(
                    onPressed: () => Navigator.pop(dialog),
                    child: const Text('取消'),
                  ),
                  FilledButton(
                    style: uiDangerButtonStyle(dialog),
                    onPressed: () => Navigator.pop(dialog, AgendaEditScope.all),
                    child: const Text('删除'),
                  ),
                ],
              ),
            ),
          );
    if (scope == null || !_current(token, service, accountId)) return;
    setBusy(true);
    try {
      await service.delete(
        item.id,
        scope,
        recurrenceAt(local),
        agendaTime(campusDate(clock.now())),
      );
      if (!_current(token, service, accountId)) return;
      agendaAccess?.onChanged?.call();
    } on Object {
      if (_current(token, service, accountId)) {
        UbaaFeedback.show(
          context(),
          '操作失败，请重试',
          kind: UbaaFeedbackKind.error,
        );
      }
    } finally {
      if (isMounted()) setBusy(false);
    }
  }
}
