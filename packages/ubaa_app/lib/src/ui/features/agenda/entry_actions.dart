import 'package:clock/clock.dart' show clock;
import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:ubaa_app/domain.dart';

import '../../shared/dialogs/confirmation.dart' show uiConfirmIrreversible;
import '../../shared/dialogs/form_page.dart' show showUiPage;
import '../../shared/dialogs/scope_boundary.dart' show UiScopeBoundary;
import '../../shared/dialogs/sheet.dart' show UiSheetBody, showUiSheet;
import '../../shared/feedback.dart' show UbaaFeedback, UbaaFeedbackKind;
import 'calendar_values.dart' show agendaContentConflicts;
import 'detail_content.dart' show AgendaDetailContent;
import 'editor.dart' show AgendaEditor;
import 'format.dart' show agendaCachedValue, recurrenceAt;

/// 重复事项的操作范围选择面板（日程页与课程中心共用）。
Future<AgendaEditScope?> agendaChooseEditScope(
  BuildContext context, {
  ValueListenable<int>? generation,
}) => showUiSheet<AgendaEditScope>(
  context,
  builder: (sheet) => UiScopeBoundary.wrap(
    generation,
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

/// 读取待编辑/删除的原始自建事项；读取失败时在当前作用域内提示错误。
Future<AgendaItem?> agendaLoadItem(
  BuildContext context,
  AgendaService service,
  String id, {
  required bool Function() isCurrent,
}) async {
  try {
    final item = await service.get(id);
    return isCurrent() ? item : null;
  } on Object {
    if (context.mounted && isCurrent()) {
      UbaaFeedback.show(context, '事项读取失败，请重试', kind: UbaaFeedbackKind.error);
    }
    return null;
  }
}

/// 确认删除范围：重复事项选范围，单次事项弹不可逆确认框。
Future<AgendaEditScope?> agendaConfirmDeleteScope(
  BuildContext context,
  AgendaItem item, {
  ValueListenable<int>? generation,
}) async {
  if (item.rrule != null) {
    return agendaChooseEditScope(context, generation: generation);
  }
  final confirmed = await uiConfirmIrreversible(
    context,
    title: '删除事项？',
    message: item.content.title,
    action: '删除',
    danger: true,
    generation: generation,
  );
  return confirmed ? AgendaEditScope.all : null;
}

/// 切换自建事项（或某次重复实例）的完成状态。
Future<void> agendaCompleteLocal(
  AgendaService service,
  AgendaOccurrence local,
  bool value,
) => service.complete(
  local.itemId,
  recurrenceAt(local),
  value,
  agendaTime(campusDate(clock.now())),
);

/// 删除自建事项（按选定的重复作用域）。
Future<void> agendaDeleteLocal(
  AgendaService service,
  String itemId,
  AgendaEditScope scope,
  AgendaOccurrence local,
) => service.delete(
  itemId,
  scope,
  recurrenceAt(local),
  agendaTime(campusDate(clock.now())),
);

/// 按起止日期查询时间冲突；若查询期间作用域已失效则返回 null 保留草稿。
Future<List<AgendaEntry>?> agendaFindContentConflicts(
  AgendaService service,
  AgendaContent content, {
  required bool Function() isCurrent,
  required AgendaQuery Function(DateTime start, DateTime end) buildQuery,
}) async {
  final start = agendaCachedValue(content.start),
      end = agendaCachedValue(content.end);
  if (start == null || end == null) return [];
  try {
    final value = await service.query(
      buildQuery(agendaDay(start), agendaDay(end).add(const Duration(days: 1))),
    );
    if (isCurrent()) return agendaContentConflicts(content, value.entries);
  } on Object {
    if (isCurrent()) rethrow;
  }
  return null;
}

/// 打开日程编辑器（新建或编辑），内置冲突查询与作用域守卫。
Future<bool> agendaOpenEditor(
  BuildContext context, {
  required AgendaService Function() service,
  required ValueListenable<int> editorGeneration,
  required ValueListenable<int> dialogGeneration,
  required bool Function() isCurrent,
  required bool Function(int token) isConflictCurrent,
  required DateTime now,
  required AgendaQuery Function(DateTime start, DateTime end)
  buildConflictQuery,
  AgendaItem? item,
  AgendaOccurrence? occurrence,
  AgendaEditScope scope = AgendaEditScope.all,
  ValueListenable<CourseHubSnapshot>? courseHub,
  ValueListenable<int>? tick,
}) async {
  Widget boundary(Widget child) =>
      UiScopeBoundary(generation: dialogGeneration, child: child);

  Widget buildEditor() => AgendaEditor(
    service: service(),
    boundary: boundary,
    isCurrent: isCurrent,
    item: item,
    occurrence: occurrence,
    scope: scope,
    now: now,
    courseHub: courseHub,
    findConflicts: (content) {
      final queryToken = dialogGeneration.value;
      return agendaFindContentConflicts(
        service(),
        content,
        isCurrent: () => isConflictCurrent(queryToken),
        buildQuery: buildConflictQuery,
      );
    },
  );

  final done = await showUiPage<bool>(
    context,
    builder: (_) => UiScopeBoundary(
      generation: editorGeneration,
      child: tick == null
          ? buildEditor()
          : ValueListenableBuilder<int>(
              valueListenable: tick,
              builder: (_, _, _) => buildEditor(),
            ),
    ),
  );
  return done == true;
}

/// 完整的自建日程编辑流：读取原事项 -> 重复范围选择 -> 打开编辑器。
Future<bool> agendaEditLocalEntry(
  BuildContext context, {
  required AgendaEntry entry,
  required AgendaService Function() service,
  required ValueListenable<int> generation,
  ValueListenable<int>? editorGeneration,
  required bool Function() isCurrent,
  bool Function()? isEditorCurrent,
  required DateTime now,
  required AgendaQuery Function(DateTime start, DateTime end)
  buildConflictQuery,
  ValueListenable<CourseHubSnapshot>? courseHub,
  ValueListenable<int>? tick,
}) async {
  final local = entry.local;
  if (local == null) return false;
  final item = await agendaLoadItem(
    context,
    service(),
    local.itemId,
    isCurrent: isCurrent,
  );
  if (item == null || !context.mounted || !isCurrent()) return false;
  final scope = item.rrule == null
      ? AgendaEditScope.all
      : await agendaChooseEditScope(context, generation: generation);
  if (scope == null || !context.mounted || !isCurrent()) return false;
  return agendaOpenEditor(
    context,
    service: service,
    editorGeneration: editorGeneration ?? generation,
    dialogGeneration: generation,
    isCurrent: isEditorCurrent ?? isCurrent,
    isConflictCurrent: (_) => isCurrent(),
    now: now,
    buildConflictQuery: buildConflictQuery,
    item: item,
    occurrence: local,
    scope: scope,
    courseHub: courseHub,
    tick: tick,
  );
}

/// 完整的自建日程删除流：读取原事项 -> 重复范围/不可逆确认 -> 执行删除。
Future<void> agendaDeleteLocalEntry(
  BuildContext context, {
  required AgendaEntry entry,
  required AgendaService service,
  required ValueListenable<int> generation,
  required bool Function() isCurrent,
  required Future<void> Function(Future<void> Function() action) runChange,
}) async {
  final local = entry.local;
  if (local == null) return;
  final item = await agendaLoadItem(
    context,
    service,
    local.itemId,
    isCurrent: isCurrent,
  );
  if (item == null || !context.mounted || !isCurrent()) return;
  final scope = await agendaConfirmDeleteScope(
    context,
    item,
    generation: generation,
  );
  if (scope == null || !isCurrent()) return;
  await runChange(() => agendaDeleteLocal(service, item.id, scope, local));
}

/// 以底部/居中面板打开自建待办详情，点击任意操作先校验作用域并关闭面板。
Future<void> agendaShowLocalDetailSheet(
  BuildContext context, {
  required AgendaEntry entry,
  required ValueListenable<int> generation,
  required bool Function() isCurrent,
  required bool busy,
  required VoidCallback onComplete,
  required VoidCallback onEdit,
  required VoidCallback onDelete,
  VoidCallback? onOpenCourse,
  List<AgendaEntry> conflicts = const [],
}) => showUiSheet<void>(
  context,
  builder: (sheet) {
    void action(VoidCallback run) {
      if (!isCurrent()) return;
      Navigator.pop(sheet);
      run();
    }

    return UiScopeBoundary(
      generation: generation,
      child: AgendaDetailContent(
        entry: entry,
        conflicts: conflicts,
        busy: busy,
        modal: true,
        onClose: () => Navigator.pop(sheet),
        onComplete: () => action(onComplete),
        onEdit: () => action(onEdit),
        onDelete: () => action(onDelete),
        onSaveNote: (_) {},
        onHide: () {},
        onOpenSchool: () {},
        onOpenCourse: onOpenCourse == null ? null : () => action(onOpenCourse),
      ),
    );
  },
);
