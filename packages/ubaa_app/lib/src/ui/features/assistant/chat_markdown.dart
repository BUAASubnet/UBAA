import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../shared/feedback.dart';

/// 仅在用户点击时取值，回答、代码和卡片使用各自的内容。
class ChatCopy extends StatelessWidget {
  const ChatCopy(this.label, this.text, {this.showLabel = false, super.key});
  final String label;
  final String Function() text;
  final bool showLabel;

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
  Widget build(BuildContext context) {
    final color = Theme.of(context).colorScheme.onSurfaceVariant;
    if (showLabel) {
      return SelectionContainer.disabled(
        child: Tooltip(
          message: '复制$label',
          child: TextButton.icon(
            style: TextButton.styleFrom(
              foregroundColor: color,
              visualDensity: VisualDensity.compact,
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              minimumSize: const Size(0, 30),
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            onPressed: () => _copy(context),
            icon: const Icon(Icons.copy_outlined, size: 14),
            label: const Text('复制'),
          ),
        ),
      );
    }
    return SelectionContainer.disabled(
      child: IconButton(
        visualDensity: VisualDensity.compact,
        color: color,
        tooltip: '复制$label',
        onPressed: () => _copy(context),
        icon: const Icon(Icons.copy_outlined, size: 15),
      ),
    );
  }
}

String? _codeLanguage(dynamic element) {
  final children = element.children;
  if (children is List && children.isNotEmpty) {
    final cls = children.first.attributes['class'] as String?;
    if (cls != null && cls.startsWith('language-')) {
      final lang = cls.substring('language-'.length).trim();
      if (lang.isNotEmpty) return lang;
    }
  }
  return null;
}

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
    final language = _codeLanguage(element);
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Container(
      decoration: BoxDecoration(
        color: colors.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: colors.outlineVariant.withValues(alpha: .7)),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (code.isNotEmpty)
            Container(
              padding: const EdgeInsets.fromLTRB(12, 4, 6, 4),
              decoration: BoxDecoration(
                color: colors.surfaceContainerHighest.withValues(alpha: .65),
                border: Border(
                  bottom: BorderSide(
                    color: colors.outlineVariant.withValues(alpha: .5),
                  ),
                ),
              ),
              child: Row(
                children: [
                  if (language != null)
                    Text(
                      language,
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: colors.onSurfaceVariant,
                        fontFamily: 'monospace',
                      ),
                    ),
                  const Spacer(),
                  ChatCopy('代码', () => code, showLabel: true),
                ],
              ),
            ),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            primary: false,
            padding: const EdgeInsets.all(12),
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
      ),
    );
  }
}

class ChatMarkdown extends StatelessWidget {
  const ChatMarkdown(this.text, {this.citations = const {}, super.key});
  final Map<int, VoidCallback> citations;
  final String text;

  Future<void> _openLink(BuildContext context, Uri uri) async {
    try {
      final opened = await launchUrl(uri, mode: LaunchMode.externalApplication);
      if (opened) return;
    } on Object {
      // 无法拉起浏览器时降级复制到剪贴板。
    }
    try {
      await Clipboard.setData(ClipboardData(text: uri.toString()));
      if (context.mounted) UbaaFeedback.show(context, '无法打开浏览器，已复制链接');
    } on Object {
      if (context.mounted) {
        UbaaFeedback.show(context, '打开链接失败，请重试', kind: UbaaFeedbackKind.error);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return MarkdownBody(
      data: citations.isEmpty
          ? text
          : text.replaceAllMapped(RegExp(r'\[([0-9]+)\]'), (match) {
              final label = match[1]!;
              return citations.containsKey(int.tryParse(label))
                  ? '[\\[$label\\]](citation:$label)'
                  : match[0]!;
            }),
      onTapLink: (_, href, _) {
        if (href == null || href.isEmpty) return;
        if (href.startsWith('citation:')) {
          citations[int.tryParse(href.substring('citation:'.length))]?.call();
          return;
        }
        final uri = Uri.tryParse(href);
        if (uri != null &&
            (uri.scheme == 'http' || uri.scheme == 'https') &&
            uri.hasAuthority &&
            uri.host.isNotEmpty) {
          unawaited(_openLink(context, uri));
        }
      },
      softLineBreak: true,
      styleSheet: MarkdownStyleSheet.fromTheme(theme).copyWith(
        blockSpacing: 12,
        p: theme.textTheme.bodyLarge?.copyWith(height: 1.55),
        a: TextStyle(
          color: colors.primary,
          decoration: TextDecoration.underline,
          decorationColor: colors.primary.withValues(alpha: .5),
        ),
        codeblockPadding: EdgeInsets.zero,
        codeblockDecoration: const BoxDecoration(),
        tableColumnWidth: const IntrinsicColumnWidth(),
        tableScrollbarThumbVisibility: true,
        tablePadding: const EdgeInsets.only(bottom: 10),
        tableCellsPadding: const EdgeInsets.symmetric(
          horizontal: 12,
          vertical: 8,
        ),
      ),
      builders: {'pre': _CodeBlock()},
      imageBuilder: (_, _, alt) =>
          Text(alt?.isNotEmpty == true ? alt! : '［图片］'),
    );
  }
}
