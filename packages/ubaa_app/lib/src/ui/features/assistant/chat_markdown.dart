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

Uri? _parseHttpUri(String? raw) {
  if (raw == null) return null;
  final trimmed = raw.trim();
  if (trimmed.isEmpty || trimmed.contains(RegExp(r'\s'))) return null;
  final uri = Uri.tryParse(trimmed);
  if (uri == null ||
      (uri.scheme != 'http' && uri.scheme != 'https') ||
      !uri.hasAuthority ||
      uri.host.isEmpty) {
    return null;
  }
  return uri;
}

String _extractLinkLabel(dynamic element) {
  final children = element.children;
  if (children is! List || children.isEmpty) {
    return (element.textContent as String?) ?? '';
  }
  final buffer = StringBuffer();
  for (final child in children) {
    if (child is Object) {
      final dynamic node = child;
      try {
        if (node.tag == 'img') {
          final alt = (node.attributes['alt'] as String?)?.trim();
          buffer.write(alt != null && alt.isNotEmpty ? alt : '［图片］');
          continue;
        }
        buffer.write(_extractLinkLabel(node));
      } on NoSuchMethodError {
        buffer.write((node.textContent as String?) ?? '');
      }
    }
  }
  return buffer.toString();
}

bool _containsStrong(dynamic element) {
  final children = element.children;
  if (children is! List) return false;
  for (final child in children) {
    final dynamic node = child;
    try {
      if (node.tag == 'strong' || node.tag == 'b') return true;
      if (_containsStrong(node)) return true;
    } on NoSuchMethodError {
      continue;
    }
  }
  return false;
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

/// 隔离 SelectionArea 的点击竞争，保证触屏和桌面点击链接可靠响应。
class _LinkSpanWidget extends StatelessWidget {
  const _LinkSpanWidget({
    required this.label,
    required this.style,
    required this.onTap,
    this.monospaceBackground = false,
  });

  final String label;
  final TextStyle style;
  final VoidCallback onTap;
  final bool monospaceBackground;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    Widget content = Text(label, style: style);
    if (monospaceBackground) {
      content = Container(
        padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
        decoration: BoxDecoration(
          color: colors.surfaceContainerHighest.withValues(alpha: .75),
          borderRadius: BorderRadius.circular(6),
        ),
        child: content,
      );
    }
    return SelectionContainer.disabled(
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          child: content,
        ),
      ),
    );
  }
}

class _LinkBuilder extends MarkdownElementBuilder {
  _LinkBuilder({required this.citations, required this.onTapUri});

  final Map<int, VoidCallback> citations;
  final void Function(BuildContext context, Uri uri) onTapUri;

  @override
  Widget? visitElementAfterWithContext(
    BuildContext context,
    element,
    TextStyle? preferredStyle,
    TextStyle? parentStyle,
  ) {
    final href = element.attributes['href'];
    if (href == null || href.isEmpty) return null;
    final label = _extractLinkLabel(element);
    if (label.isEmpty) return null;
    final baseStyle = (parentStyle ?? Theme.of(context).textTheme.bodyLarge)
        ?.merge(preferredStyle);
    final style = (baseStyle ?? const TextStyle()).copyWith(
      fontWeight: _containsStrong(element)
          ? FontWeight.w600
          : baseStyle?.fontWeight,
    );

    if (href.startsWith('citation:')) {
      final onCitation =
          citations[int.tryParse(href.substring('citation:'.length))];
      if (onCitation == null) return null;
      return _LinkSpanWidget(label: label, style: style, onTap: onCitation);
    }

    final uri = _parseHttpUri(href);
    if (uri == null) return null;
    return _LinkSpanWidget(
      label: label,
      style: style,
      onTap: () => onTapUri(context, uri),
    );
  }
}

class _InlineCodeLinkBuilder extends MarkdownElementBuilder {
  _InlineCodeLinkBuilder({required this.onTapUri});

  final void Function(BuildContext context, Uri uri) onTapUri;

  @override
  Widget? visitElementAfterWithContext(
    BuildContext context,
    element,
    TextStyle? preferredStyle,
    TextStyle? parentStyle,
  ) {
    final String raw = element.textContent;
    if (raw.contains('\n')) return null;
    final uri = _parseHttpUri(raw);
    if (uri == null) return null;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final base = preferredStyle ?? parentStyle ?? theme.textTheme.bodyMedium;
    final style = (base ?? const TextStyle()).copyWith(
      fontFamily: 'monospace',
      color: colors.primary,
      decoration: TextDecoration.underline,
      decorationColor: colors.primary.withValues(alpha: .5),
    );
    return _LinkSpanWidget(
      label: raw.trim(),
      style: style,
      monospaceBackground: true,
      onTap: () => onTapUri(context, uri),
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

  Future<void> _copyLink(BuildContext context, Uri uri) async {
    try {
      await Clipboard.setData(ClipboardData(text: uri.toString()));
      if (context.mounted) UbaaFeedback.show(context, '已复制链接');
    } on Object {
      if (context.mounted) {
        UbaaFeedback.show(context, '复制链接失败，请重试', kind: UbaaFeedbackKind.error);
      }
    }
  }

  void _showLinkActions(BuildContext context, Uri uri) {
    final hostContext = context;
    unawaited(
      showModalBottomSheet<void>(
        context: context,
        showDragHandle: true,
        useSafeArea: true,
        constraints: const BoxConstraints(maxWidth: 480),
        builder: (sheetContext) {
          final theme = Theme.of(sheetContext);
          final colors = theme.colorScheme;
          return Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 10,
                  ),
                  decoration: BoxDecoration(
                    color: colors.surfaceContainerHigh,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Text(
                    uri.toString(),
                    maxLines: 4,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall?.copyWith(
                      fontFamily: 'monospace',
                      color: colors.onSurfaceVariant,
                    ),
                  ),
                ),
                const SizedBox(height: 8),
                ListTile(
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                  leading: Icon(
                    Icons.open_in_new_rounded,
                    color: colors.primary,
                  ),
                  title: const Text('打开链接'),
                  subtitle: const Text('在系统浏览器中打开'),
                  onTap: () {
                    Navigator.pop(sheetContext);
                    if (hostContext.mounted) {
                      unawaited(_openLink(hostContext, uri));
                    }
                  },
                ),
                ListTile(
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                  leading: const Icon(Icons.copy_outlined),
                  title: const Text('复制链接'),
                  onTap: () {
                    Navigator.pop(sheetContext);
                    if (hostContext.mounted) {
                      unawaited(_copyLink(hostContext, uri));
                    }
                  },
                ),
              ],
            ),
          );
        },
      ),
    );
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
        final uri = _parseHttpUri(href);
        if (uri != null) {
          _showLinkActions(context, uri);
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
      builders: {
        'pre': _CodeBlock(),
        'a': _LinkBuilder(citations: citations, onTapUri: _showLinkActions),
        'code': _InlineCodeLinkBuilder(onTapUri: _showLinkActions),
      },
      imageBuilder: (_, _, alt) =>
          Text(alt?.isNotEmpty == true ? alt! : '［图片］'),
    );
  }
}
