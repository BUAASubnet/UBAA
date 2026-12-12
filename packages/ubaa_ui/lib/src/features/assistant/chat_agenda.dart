import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:ubaa_domain/ubaa_domain.dart';

import '../../shared/dialogs/scope_boundary.dart';
import '../agenda/format.dart' show agendaTitle, agendaWhen;

String agendaReceiptLabel(AiAgendaStatus status) => switch (status) {
  AiAgendaStatus.applied => '日程回执 · 已执行',
  AiAgendaStatus.declined => '日程回执 · 已拒绝',
  AiAgendaStatus.failed => '日程回执 · 未成功',
  AiAgendaStatus.unknown => '日程回执 · 结果未知',
};

Future<String?> importNotice(
  BuildContext context,
  ValueListenable<int> generation,
  AiModelProfile profile,
  String initial,
) {
  var text = initial;
  return showDialog<String>(
    context: context,
    builder: (context) => UiScopeBoundary(
      generation: generation,
      child: StatefulBuilder(
        builder: (context, update) => AlertDialog(
          title: const Text('从通知导入'),
          scrollable: true,
          content: SizedBox(
            width: 420,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '接收方：${profile.name}（${Uri.parse(profile.baseUrl).authority}）',
                ),
                const SizedBox(height: 10),
                const Text('仅发送通知原文和当前北京时间，提取一项日程或待办。核对并确认后才会写入。普通对话会保存通知和回执。'),
                const SizedBox(height: 16),
                TextFormField(
                  initialValue: initial,
                  autofocus: true,
                  minLines: 3,
                  maxLines: 7,
                  decoration: const InputDecoration(
                    labelText: '通知原文',
                    hintText: '明天 16:00 到 17:00 在教室开组会',
                  ),
                  onChanged: (v) => update(() => text = v),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: text.trim().isEmpty
                  ? null
                  : () => Navigator.pop(context, text.trim()),
              child: const Text('提取并核对'),
            ),
          ],
        ),
      ),
    ),
  );
}

String _time(AgendaTime? value) {
  final t = agendaValue(value);
  if (t == null) return '未指定';
  return '${agendaDate(t)} ${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';
}

String _summary(AgendaContent item) {
  final timing = item.kind == AgendaKind.task
      ? '截止：${_time(item.due)}'
      : '${_time(item.start)} 至 ${_time(item.end)}${item.allDay ? '（全天，不含结束日）' : ''}';
  return [
    item.title,
    timing,
    if (item.location?.isNotEmpty == true) '地点：${item.location}',
  ].join('\n');
}

Future<bool> confirmAgenda(
  BuildContext context,
  ValueListenable<int> generation,
  AgendaContent? before,
  AgendaContent? after, {
  List<AgendaEntry> conflicts = const [],
  bool incomplete = false,
  String? series,
}) async {
  final item = after ?? before!;
  final action = before == null
      ? '创建'
      : after == null
      ? '删除'
      : '修改';
  final kind = item.kind == AgendaKind.event ? '日程' : '待办';
  return await showDialog<bool>(
        context: context,
        builder: (context) => UiScopeBoundary(
          generation: generation,
          child: AlertDialog(
            title: Text('确认$action$kind？'),
            scrollable: true,
            content: SizedBox(
              width: 420,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (series != null) ...[
                    Text('重复事项：$series'),
                    const SizedBox(height: 12),
                  ],
                  if (before != null) ...[
                    if (after != null) const Text('修改前'),
                    Text(_summary(before)),
                  ],
                  if (after != null) ...[
                    if (before != null) ...[
                      const Divider(height: 24),
                      const Text('修改后'),
                    ],
                    Text(_summary(after)),
                  ],
                  const SizedBox(height: 14),
                  if (conflicts.isNotEmpty) ...[
                    const Text(
                      '时间冲突',
                      style: TextStyle(fontWeight: FontWeight.bold),
                    ),
                    for (final entry in conflicts)
                      Text(
                        [
                          if (series != null && agendaStart(entry) != null)
                            agendaDate(agendaStart(entry)!),
                          agendaTitle(entry),
                          agendaWhen(entry),
                        ].join(' · '),
                      ),
                    const SizedBox(height: 12),
                  ],
                  if (incomplete)
                    Text(
                      series == null
                          ? '部分日程或学校缓存不可用，可能还有其他冲突。'
                          : '已预查重复时段（最多 366 天）。部分日期或学校数据可能未覆盖，请核对是否还有其他冲突。',
                    ),
                  if (conflicts.isNotEmpty || incomplete)
                    const Text('可以拒绝后重新安排，或保留当前时间。'),
                  const Text('时间为北京时间。操作会改变本机日程，开启同步后也会同步到云盘。'),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: const Text('拒绝'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(context, true),
                child: Text(conflicts.isEmpty ? '确认$action' : '仍然$action'),
              ),
            ],
          ),
        ),
      ) ??
      false;
}
