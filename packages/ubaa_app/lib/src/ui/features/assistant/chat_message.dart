import 'package:flutter/material.dart';
import 'package:ubaa_app/domain.dart';

import '../../common/error_card.dart' show uiErrorDetailsAction;
import '../../shared/file_list/file_tile.dart' show uiFileIcon;
import '../../theme.dart' show UbaaTheme;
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
  const ChatNotice(this.text, {this.error = false, this.issueId, super.key});
  final String text;
  final bool error;
  final String? issueId;
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final fg = error ? colors.onErrorContainer : colors.onSurfaceVariant;
    final showDetails = error && issueId != null
        ? uiErrorDetailsAction(
            context,
            UiError(
              code: UbaaErrorCode.upstreamUnavailable,
              kind: UbaaErrorKind.internal,
              title: '助手请求失败',
              message: text,
              issueId: issueId,
            ),
          )
        : null;
    return Container(
      margin: const EdgeInsets.symmetric(vertical: 6),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: error ? colors.errorContainer : colors.surfaceContainer,
        borderRadius: BorderRadius.circular(UbaaTheme.cardRadius),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(text, style: theme.textTheme.bodyMedium?.copyWith(color: fg)),
          if (showDetails != null) ...[
            const SizedBox(height: 4),
            TextButton.icon(
              style: TextButton.styleFrom(
                foregroundColor: fg,
                padding: EdgeInsets.zero,
                minimumSize: const Size(0, 32),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                visualDensity: VisualDensity.compact,
                textStyle: theme.textTheme.labelMedium,
              ),
              onPressed: showDetails,
              icon: const Icon(Icons.info_outline, size: 16),
              label: const Text('错误详情'),
            ),
          ],
        ],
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
    this.errorIssueId,
    super.key,
  });
  final String model, answer;
  final bool generating, stopped;
  final String? error;
  final String? errorIssueId;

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
          if (answer.isNotEmpty)
            SelectionArea(child: ChatMarkdown(answer))
          else if (generating)
            const ChatThinking(),
          if (error case final message?)
            ChatNotice(message, error: true, issueId: errorIssueId),
          if ((answer.isNotEmpty && !generating) || stopped)
            Row(
              children: [
                if (answer.isNotEmpty && !generating)
                  ChatCopy('回答', () => answer),
                if (stopped)
                  Padding(
                    padding: EdgeInsets.only(
                      left: answer.isNotEmpty && !generating ? 6 : 0,
                      top: answer.isNotEmpty && !generating ? 0 : 4,
                    ),
                    child: Text('已停止生成', style: caption),
                  ),
              ],
            ),
        ],
      ),
    );
  }
}

class AiChatPrompt extends StatelessWidget {
  const AiChatPrompt(
    this.text, {
    this.images = const [],
    this.files = const [],
    this.onAskAgain,
    super.key,
  });
  final VoidCallback? onAskAgain;
  final List<AiImageAttachment> images;
  final List<String> files;
  final String text;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final hasText = text.isNotEmpty;
    final hasImages = images.isNotEmpty;
    final hasFiles = files.isNotEmpty;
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
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (hasImages)
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        for (final image in images)
                          ClipRRect(
                            borderRadius: BorderRadius.circular(12),
                            child: images.length == 1
                                ? ConstrainedBox(
                                    constraints: const BoxConstraints(
                                      maxWidth: 200,
                                      maxHeight: 200,
                                    ),
                                    child: Image.memory(
                                      image.bytes,
                                      fit: BoxFit.cover,
                                      cacheWidth: 400,
                                    ),
                                  )
                                : Image.memory(
                                    image.bytes,
                                    width: 92,
                                    height: 92,
                                    fit: BoxFit.cover,
                                    cacheWidth: 240,
                                  ),
                          ),
                      ],
                    ),
                  if (hasImages && (hasFiles || hasText))
                    const SizedBox(height: 8),
                  if (hasFiles)
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        for (final name in files)
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 4,
                            ),
                            decoration: BoxDecoration(
                              color: colors.surface.withValues(alpha: .55),
                              borderRadius: BorderRadius.circular(
                                UbaaTheme.controlRadius,
                              ),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  uiFileIcon(name),
                                  size: 15,
                                  color: colors.onPrimaryContainer,
                                ),
                                const SizedBox(width: 4),
                                ConstrainedBox(
                                  constraints: const BoxConstraints(
                                    maxWidth: 180,
                                  ),
                                  child: Text(
                                    name,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: theme.textTheme.labelMedium
                                        ?.copyWith(
                                          color: colors.onPrimaryContainer,
                                        ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                      ],
                    ),
                  if (hasFiles && hasText) const SizedBox(height: 8),
                  if (hasText)
                    SelectionArea(
                      child: Text(
                        text,
                        style: theme.textTheme.bodyLarge?.copyWith(
                          color: colors.onPrimaryContainer,
                        ),
                      ),
                    )
                  else if (!hasImages && !hasFiles)
                    Icon(
                      Icons.image_outlined,
                      size: 20,
                      color: colors.onPrimaryContainer,
                    ),
                ],
              ),
            ),
            if (hasText || onAskAgain != null)
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (hasText) ChatCopy('提问', () => text),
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

String aiConversationTitle(
  String prompt, {
  int imageCount = 0,
  int fileCount = 0,
}) {
  final first = prompt.split(RegExp(r'[。！？!?；;\r\n]')).first.trim();
  final title = (first.isEmpty ? prompt : first)
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
  if (title.isEmpty) {
    if (fileCount > 0) return '文件对话';
    return imageCount > 0 ? '图片对话' : '新对话';
  }
  return title.characters.length > 24 ? '${title.characters.take(24)}…' : title;
}
