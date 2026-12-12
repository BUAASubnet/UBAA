import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';

import '../../shared/feedback.dart';

// 保留链接内的行内格式，替代默认的可点击链接构建器。
class _TextLink extends MarkdownElementBuilder {}

class AiChatMessage extends StatelessWidget {
  const AiChatMessage({
    required this.model,
    required this.answer,
    required this.generating,
    required this.stopped,
    this.error,
    this.plain = false,
    super.key,
  });
  final String model, answer;
  final bool generating, stopped;
  final String? error;
  final bool plain;

  Future<void> _copy(BuildContext context) async {
    try {
      await Clipboard.setData(ClipboardData(text: answer));
      if (context.mounted) UbaaFeedback.show(context, '已复制回答');
    } on Object {
      if (context.mounted) {
        UbaaFeedback.show(context, '复制失败，请重试', kind: UbaaFeedbackKind.error);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final caption = theme.textTheme.bodySmall?.copyWith(
      color: colors.onSurfaceVariant,
    );
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(
                Icons.auto_awesome_outlined,
                size: 18,
                color: colors.primary,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  model,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: caption,
                ),
              ),
              if (generating) Text('生成中…', style: caption),
              if (stopped) Text('已停止生成', style: caption),
            ],
          ),
          const SizedBox(height: 8),
          if (answer.isNotEmpty && plain)
            Text(answer)
          else if (answer.isNotEmpty)
            MarkdownBody(
              data: answer,
              softLineBreak: true,
              styleSheet: MarkdownStyleSheet.fromTheme(theme).copyWith(
                p: theme.textTheme.bodyLarge?.copyWith(height: 1.55),
                a: TextStyle(color: colors.onSurface),
              ),
              builders: {'a': _TextLink()},
              imageBuilder: (_, _, alt) =>
                  Text(alt?.isNotEmpty == true ? alt! : '［图片］'),
            ),
          if (error case final message?)
            Text(
              message,
              style: theme.textTheme.bodyMedium?.copyWith(color: colors.error),
            ),
          if (answer.isNotEmpty && !generating)
            Align(
              alignment: Alignment.centerLeft,
              child: IconButton(
                tooltip: '复制回答',
                onPressed: () => _copy(context),
                icon: const Icon(Icons.copy_outlined, size: 18),
              ),
            ),
        ],
      ),
    );
  }
}

class AiChatPrompt extends StatelessWidget {
  const AiChatPrompt(this.text, {this.onAskAgain, super.key});
  final VoidCallback? onAskAgain;
  final String text;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Align(
      alignment: Alignment.centerRight,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (onAskAgain != null)
            IconButton(
              tooltip: '重新提问',
              onPressed: onAskAgain,
              icon: const Icon(Icons.edit_note_outlined),
            ),
          Flexible(
            child: Container(
              margin: EdgeInsets.only(
                left: onAskAgain == null ? 36 : 0,
                bottom: 12,
              ),
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
              decoration: BoxDecoration(
                color: colors.primaryContainer,
                borderRadius: BorderRadius.circular(18),
              ),
              child: Text(
                text,
                style: theme.textTheme.bodyLarge?.copyWith(
                  color: colors.onPrimaryContainer,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
