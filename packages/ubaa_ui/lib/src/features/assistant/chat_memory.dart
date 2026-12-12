import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:ubaa_domain/ubaa_domain.dart';

import '../../shared/dialogs/scope_boundary.dart';
import 'memories.dart';
import 'memory_editor.dart';

/// 只有用户打开本机选择器时才读取列表。只传回用户选定的类别和主题。
Future<AiRecall?> chooseRecall(
  BuildContext context,
  ValueListenable<int> generation,
  AiMemoryService service,
  AiModelProfile profile,
) {
  final data = service.read();
  return showDialog<AiRecall>(
    context: context,
    builder: (context) => UiScopeBoundary(
      generation: generation,
      child: AlertDialog(
        scrollable: true,
        title: const Text('本轮参考个人记忆'),
        content: SizedBox(
          width: 420,
          child: FutureBuilder(
            future: data,
            builder: (context, state) {
              if (state.hasError) return const Text('无法读取个人记忆，请在模型设置中检查。');
              final snapshot = state.data;
              if (snapshot == null) return const LinearProgressIndicator();
              if (!snapshot.enabled) return const Text('请先在模型设置中启用个人记忆。');
              if (snapshot.items.isEmpty) return const Text('还没有个人记忆。');
              final topics = {
                for (final m in snapshot.items) (kind: m.kind, topic: m.topic),
              };
              return Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '请选择一个主题，并在提问中写明主题。${profile.name}（${Uri.parse(profile.baseUrl).authority}）本轮最多可收到该类别和主题下最新的 1 条记忆正文。',
                  ),
                  for (final topic in topics)
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      title: Text(topic.topic),
                      subtitle: Text(topic.kind.label),
                      onTap: () => Navigator.pop(context, topic),
                    ),
                ],
              );
            },
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('取消'),
          ),
        ],
      ),
    ),
  );
}

Future<int> decideMemory(
  BuildContext context,
  ValueListenable<int> generation,
  AiService service,
  AiMemoryRequest request, {
  CourseHubSnapshot Function()? courseHub,
}) async {
  if (request.action == AiMemoryAction.show) {
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => UiScopeBoundary(
          generation: generation,
          child: AiMemoriesPage(
            service: service.memories,
            courseHub: courseHub,
            generation: generation,
          ),
        ),
      ),
    );
    return 0;
  }
  final deleting = request.action == AiMemoryAction.choose;
  int? selected;
  return await showDialog<int>(
        context: context,
        builder: (context) => UiScopeBoundary(
          generation: generation,
          child: StatefulBuilder(
            builder: (context, update) => AlertDialog(
              title: Text(deleting ? '选择要删除的记忆' : '保存这条推断？'),
              scrollable: true,
              content: SizedBox(
                width: 420,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      [
                        if (request.kind != null) request.kind!.label,
                        request.topic,
                      ].join(' · '),
                    ),
                    const SizedBox(height: 12),
                    if (deleting) ...[
                      const Text('仅删除选中的一条记忆，删除后无法恢复。下次同步时，其他设备也会删除这条记忆。'),
                      for (final (i, item) in request.choices.indexed)
                        ListTile(
                          contentPadding: EdgeInsets.zero,
                          leading: Icon(
                            selected == i
                                ? Icons.radio_button_checked
                                : Icons.radio_button_off,
                          ),
                          title: Text(item),
                          onTap: () => update(() => selected = i),
                        ),
                    ] else ...[
                      Text(request.text),
                      const SizedBox(height: 12),
                      const Text('保存到本机个人记忆。以后授权使用这一主题时，模型服务可能收到这条内容。'),
                    ],
                  ],
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(context),
                  child: const Text('取消'),
                ),
                FilledButton(
                  onPressed: deleting && selected == null
                      ? null
                      : () => Navigator.pop(context, selected ?? 0),
                  child: Text(deleting ? '确认删除' : '确认保存'),
                ),
              ],
            ),
          ),
        ),
      ) ??
      -1;
}
