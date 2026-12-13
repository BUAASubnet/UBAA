import 'package:flutter/material.dart';
import 'package:ubaa_domain/ubaa_domain.dart' show homeDateKey;

import '../../shared/when.dart' show uiClock, uiDay;

/// 业务页只获得打开草稿的入口，不持有模型服务或校园查询权限。
class AssistantSuggestions extends InheritedWidget {
  const AssistantSuggestions({
    required this.onAsk,
    required super.child,
    super.key,
  });
  final ValueChanged<String>? onAsk;

  static ValueChanged<String>? of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<AssistantSuggestions>()?.onAsk;

  @override
  bool updateShouldNotify(AssistantSuggestions oldWidget) =>
      oldWidget.onAsk != onAsk;
}

Widget? assistantSuggestion(BuildContext context, String label, String draft) {
  final ask = AssistantSuggestions.of(context);
  if (ask == null) return null;
  return Align(
    alignment: Alignment.centerLeft,
    child: Tooltip(
      message: '问助手，发送前可修改',
      child: TextButton.icon(
        key: const ValueKey('assistant-suggestion'),
        onPressed: () => ask(draft),
        icon: const Icon(Icons.auto_awesome_outlined, size: 18),
        label: Text(label),
      ),
    ),
  );
}

Widget? assignmentSuggestion(BuildContext context, int count, DateTime? due) {
  if (due == null || count == 0) return null;
  final deadline = '${homeDateKey(due)} ${uiClock(due)}';
  return assistantSuggestion(
    context,
    count == 1
        ? '${uiDay(due)} ${uiClock(due)} 截止 · 提交前查什么？'
        : '$count 项待交 · 先检查最早截止的作业',
    count == 1
        ? '我有 1 项作业在北京时间 $deadline 截止。请列一份简短的提交前检查清单，包括提交后如何确认成功。'
        : '当前列表有 $count 项待交作业，最早的截止时间是北京时间 $deadline。请给出排序建议，留出提交和检查时间。缺少哪些信息请先问我。',
  );
}
