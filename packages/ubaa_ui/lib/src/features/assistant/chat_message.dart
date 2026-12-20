import 'package:flutter/material.dart';
import 'package:ubaa_domain/ubaa_domain.dart';

import 'chat_campus.dart';
import 'chat_markdown.dart';
import 'chat_tools.dart';
import 'tool_steps.dart';

part 'chat_turn.dart';

class ChatThinking extends StatelessWidget {
  const ChatThinking({super.key});

  @override
  Widget build(BuildContext context) => const ChatDisclosure(
    label: '思考中…',
    leading: Icon(Icons.auto_awesome_outlined),
    content: Text('正在等待模型返回内容，可以随时停止。'),
  );
}

class ChatNotice extends StatelessWidget {
  const ChatNotice(this.text, {this.error = false, super.key});
  final String text;
  final bool error;
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Container(
      margin: const EdgeInsets.symmetric(vertical: 6),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: error ? colors.errorContainer : colors.surfaceContainer,
        borderRadius: BorderRadius.circular(14),
      ),
      child: Text(
        text,
        style: theme.textTheme.bodyMedium?.copyWith(
          color: error ? colors.onErrorContainer : colors.onSurfaceVariant,
        ),
      ),
    );
  }
}

class AiChatMessage extends StatelessWidget {
  const AiChatMessage({
    required this.model,
    required this.answer,
    required this.generating,
    required this.stopped,
    this.error,
    super.key,
  });
  final String model, answer;
  final bool generating, stopped;
  final String? error;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final caption = theme.textTheme.bodySmall?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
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
                size: 15,
                color: theme.colorScheme.onSurfaceVariant,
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
              if (generating && answer.isNotEmpty) Text('生成中…', style: caption),
              if (stopped) Text('已停止生成', style: caption),
            ],
          ),
          const SizedBox(height: 8),
          if (answer.isNotEmpty)
            SelectionArea(child: ChatMarkdown(answer))
          else if (generating)
            const ChatThinking(),
          if (error case final message?) ChatNotice(message, error: true),
          if (answer.isNotEmpty && !generating)
            Align(
              alignment: Alignment.centerLeft,
              child: ChatCopy('回答', () => answer),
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
    return LayoutBuilder(
      builder: (context, constraints) => Padding(
        padding: const EdgeInsets.only(top: 6, bottom: 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            Container(
              constraints: BoxConstraints(maxWidth: constraints.maxWidth * .82),
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              decoration: BoxDecoration(
                color: colors.primaryContainer,
                borderRadius: const BorderRadius.only(
                  topLeft: Radius.circular(18),
                  topRight: Radius.circular(18),
                  bottomLeft: Radius.circular(18),
                  bottomRight: Radius.circular(4),
                ),
              ),
              child: SelectionArea(
                child: Text(
                  text,
                  style: theme.textTheme.bodyLarge?.copyWith(
                    color: colors.onPrimaryContainer,
                  ),
                ),
              ),
            ),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                ChatCopy('提问', () => text),
                if (onAskAgain != null)
                  IconButton(
                    tooltip: '重新提问',
                    onPressed: onAskAgain,
                    visualDensity: VisualDensity.compact,
                    color: colors.onSurfaceVariant,
                    icon: const Icon(Icons.edit_outlined, size: 15),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

String aiConversationTitle(String prompt) {
  final first = prompt.split(RegExp(r'[。！？!?；;\r\n]')).first.trim();
  final title = (first.isEmpty ? prompt : first).replaceAll(
    RegExp(r'\s+'),
    ' ',
  );
  return title.characters.length > 24 ? '${title.characters.take(24)}…' : title;
}
