import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:ubaa_domain/ubaa_domain.dart';

import '../../shared/dialogs/scope_boundary.dart';

/// 直接读取已保存的消息，避免把页面上中断的回答列为将要发送的上下文。
Future<({int? revision, String? switchTo})?> confirmHistoryRecipient(
  BuildContext context, {
  required ValueListenable<int> generation,
  required AiModelProfile profile,
  required AiModelProfile? original,
  required Future<AiPreview> Function() messages,
}) {
  var expanded = false;
  Future<AiPreview>? preview;
  return showDialog<({int? revision, String? switchTo})>(
    context: context,
    builder: (context) => UiScopeBoundary(
      generation: generation,
      child: FutureBuilder(
        future: preview ??= messages().then((data) {
          final items = data.messages;
          // 普通历史按完整问答保存，每轮依次为一条提问和一条回答。
          const limit = 10 * 2;
          return (
            revision: data.revision,
            messages: items.length > limit
                ? items.sublist(items.length - limit)
                : items,
          );
        }),
        builder: (context, snapshot) => StatefulBuilder(
          builder: (context, update) => AlertDialog(
            scrollable: true,
            title: const Text('将这段对话发给新服务？'),
            content: SizedBox(
              width: 440,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '接收方：${profile.name}（${Uri.parse(profile.baseUrl).authority}）',
                  ),
                  if (original != null)
                    Text('原服务：${original.name} · ${original.model}'),
                  const SizedBox(height: 12),
                  if (snapshot.hasError)
                    const Text('无法读取历史消息，请取消后重试。')
                  else if (snapshot.data?.messages case final items?) ...[
                    Text(
                      '将发送本次提问和此对话最近最多 10 轮问答（本次共 ${items.length ~/ 2} 轮）。内容过长时，较早问答只发送本机摘录。下方可查看摘录前的原文，不会发送其他对话。',
                    ),
                    const Text('同意后，此服务将成为本对话的接收方。换回原服务时需要再次确认。'),
                    TextButton(
                      onPressed: () => update(() => expanded = !expanded),
                      child: Text(expanded ? '收起消息' : '查看消息'),
                    ),
                    if (expanded)
                      for (final item in items)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 12),
                          child: Text(
                            '${item.fromUser ? '你' : '助手'}：${item.text}',
                          ),
                        ),
                  ] else
                    const LinearProgressIndicator(),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('取消'),
              ),
              if (original != null)
                TextButton(
                  onPressed: () => Navigator.pop(context, (
                    revision: null,
                    switchTo: original.id,
                  )),
                  child: const Text('切回原服务继续'),
                ),
              FilledButton(
                onPressed: snapshot.hasData
                    ? () => Navigator.pop(context, (
                        revision: snapshot.requireData.revision,
                        switchTo: null,
                      ))
                    : null,
                child: const Text('同意并发送'),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}
