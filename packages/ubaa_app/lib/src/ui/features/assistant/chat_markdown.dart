import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';

import '../../shared/feedback.dart';

/// 仅在用户点击时取值，回答、代码和卡片使用各自的内容。
class ChatCopy extends StatelessWidget {
  const ChatCopy(this.label, this.text, {super.key});
  final String label;
  final String Function() text;

  Future<void> _copy(BuildContext context) async {
    try {
      await Clipboard.setData(ClipboardData(text: text()));
      if (context.mounted) UbaaFeedback.show(context, '已复制$label');
    } on Object {
      if (context.mounted) {
        UbaaFeedback.show(context, '复制失败，请重试', kind: UbaaFeedbackKind.error);
      }
    }
  }

  @override
  Widget build(BuildContext context) => SelectionContainer.disabled(
    child: IconButton(
      visualDensity: VisualDensity.compact,
      color: Theme.of(context).colorScheme.onSurfaceVariant,
      tooltip: '复制$label',
      onPressed: () => _copy(context),
      icon: const Icon(Icons.copy_outlined, size: 15),
    ),
  );
}

// 覆盖默认链接构建器，保留标签内的行内样式，不创建点击手势。
class _TextLink extends MarkdownElementBuilder {}

/// 由 Markdown 解析器区分行内代码、围栏和缩进代码块。
class _CodeBlock extends MarkdownElementBuilder {
  @override
  Widget visitElementAfterWithContext(
    BuildContext context,
    element,
    TextStyle? preferredStyle,
    TextStyle? parentStyle,
  ) {
    final String raw = element.textContent;
    // 解析器在非空代码块末尾补一个换行，内部的缩进、空行和行尾空格原样保留。
    final code = raw.endsWith('\n') ? raw.substring(0, raw.length - 1) : raw;
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (code.isNotEmpty)
          Align(
            alignment: Alignment.centerRight,
            child: ChatCopy('代码', () => code),
          ),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          primary: false,
          padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
          child: Text(
            code,
            softWrap: false,
            style: theme.textTheme.bodyMedium?.copyWith(
              fontFamily: 'monospace',
              height: 1.5,
            ),
          ),
        ),
      ],
    );
  }
}

class ChatMarkdown extends StatelessWidget {
  const ChatMarkdown(this.text, {this.citations = const {}, super.key});
  final Map<int, VoidCallback> citations;
  final String text;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return MarkdownBody(
      data: citations.isEmpty
          ? text
          : text.replaceAllMapped(RegExp(r'\[([0-9]+)\]'), (match) {
              final label = match[1]!;
              return citations.containsKey(int.tryParse(label))
                  ? '[\\[$label\\]](citation:$label)'
                  : match[0]!;
            }),
      onTapLink: citations.isEmpty
          ? null
          : (_, href, _) {
              if (href == null || !href.startsWith('citation:')) return;
              citations[int.tryParse(href.substring('citation:'.length))]
                  ?.call();
            },
      softLineBreak: true,
      styleSheet: MarkdownStyleSheet.fromTheme(theme).copyWith(
        blockSpacing: 12,
        p: theme.textTheme.bodyLarge?.copyWith(height: 1.55),
        a: TextStyle(color: theme.colorScheme.onSurface),
        tableColumnWidth: const IntrinsicColumnWidth(),
        tableScrollbarThumbVisibility: true,
        tablePadding: const EdgeInsets.only(bottom: 10),
        tableCellsPadding: const EdgeInsets.symmetric(
          horizontal: 12,
          vertical: 8,
        ),
      ),
      builders: {if (citations.isEmpty) 'a': _TextLink(), 'pre': _CodeBlock()},
      imageBuilder: (_, _, alt) =>
          Text(alt?.isNotEmpty == true ? alt! : '［图片］'),
    );
  }
}
