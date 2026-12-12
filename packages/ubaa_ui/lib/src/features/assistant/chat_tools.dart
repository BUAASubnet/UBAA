import 'package:flutter/material.dart';

import '../../shared/dialogs/scope_boundary.dart';

/// 只记录这一轮原生工具实际交付的事件。授权和回答文本都不是执行凭据。
class AiToolProgress {
  AiToolProgress({required this.campus, required this.recall});
  final bool campus, recall;
  bool receivedCard = false;
  bool memoryRequested = false;
  bool waiting = false;
  bool declined = false;

  Widget? status(BuildContext context, bool active) {
    final lines = [
      if (receivedCard)
        '已收到校园工具卡片，数据范围见卡片'
      else if (campus)
        active ? '等待校园工具结果' : '未收到校园工具卡片，无法判断是否调用',
      if (memoryRequested)
        waiting
            ? '记忆工具等待你选择'
            : declined
            ? '已取消本次记忆请求'
            : '已回应记忆工具请求，记录以个人记忆页为准'
      else if (recall)
        active ? '已选择参考主题，等待模型回答' : '已选择参考主题，无法确认模型是否引用',
    ];
    if (lines.isEmpty) return null;
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Text(
        lines.join('\n'),
        style: Theme.of(context).textTheme.bodySmall,
      ),
    );
  }
}

Future<void> showToolEvidence(
  BuildContext context,
  ValueNotifier<int> scope, {
  required bool campus,
  required bool memory,
}) => showDialog<void>(
  context: context,
  builder: (context) => UiScopeBoundary(
    generation: scope,
    child: AlertDialog(
      title: const Text('工具能力'),
      scrollable: true,
      content: Text(
        '校园查询：${campus ? '已收到原生工具卡片' : '尚未验证'}\n'
        '个人记忆：${memory ? '已收到原生工具请求' : '尚未验证'}\n\n'
        '仅根据当前对话中所选模型的实际调用判断，不额外联网。未收到工具事件不代表模型不支持。测试连接只检查文本回答。',
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('知道了'),
        ),
      ],
    ),
  ),
);
