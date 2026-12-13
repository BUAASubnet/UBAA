import 'package:flutter/material.dart';
import 'package:ubaa_domain/ubaa_domain.dart';

import 'chat_agenda.dart';
import 'chat_campus.dart';
import 'chat_markdown.dart';
import 'chat_tools.dart';
import 'guide_public.dart';

part 'chat_turn.dart';

class ChatThinking extends StatelessWidget {
  const ChatThinking({super.key});

  @override
  Widget build(BuildContext context) => ExpansionTile(
    tilePadding: EdgeInsets.zero,
    dense: true,
    title: const Text('思考中…'),
    children: const [
      Align(alignment: Alignment.centerLeft, child: Text('正在等待模型返回内容，可以随时停止。')),
    ],
  );
}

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
                plain
                    ? Icons.receipt_long_outlined
                    : Icons.auto_awesome_outlined,
                size: 18,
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
            SelectionArea(child: plain ? Text(answer) : ChatMarkdown(answer))
          else if (generating && !plain)
            const ChatThinking(),
          if (error case final message?)
            Text(
              message,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: theme.colorScheme.error,
              ),
            ),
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
    return Align(
      alignment: Alignment.centerRight,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          ChatCopy('提问', () => text),
          if (onAskAgain != null)
            IconButton(
              tooltip: '重新提问',
              onPressed: onAskAgain,
              icon: const Icon(Icons.edit_note_outlined),
            ),
          Flexible(
            child: Container(
              margin: const EdgeInsets.only(bottom: 12),
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
              decoration: BoxDecoration(
                color: colors.primaryContainer,
                borderRadius: BorderRadius.circular(18),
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
          ),
        ],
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
