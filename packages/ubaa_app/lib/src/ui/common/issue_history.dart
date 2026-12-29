part of 'error_card.dart';

/// 宿主仅投影安全字段。单次分享不接收报告正文，按编号重新读取关联记录。
typedef UiRecentIssue = ({
  UiError error,
  String operation,
  DateTime time,
  int count,
  List<String> details,
});

typedef UiReportPreview = ({String coverage, Future<String?> Function() send});

class UiIssueAccess {
  const UiIssueAccess({
    required this.recent,
    required this.lookup,
    required this.clear,
    required this.export,
    required this.share,
    required this.markReadback,
    this.formatSummaryText,
    this.prepareFull,
    this.rawCaptureEnabled,
    this.setRawCaptureEnabled,
  });
  final Future<List<UiRecentIssue>> Function() recent;
  final UiRecentIssue? Function(String) lookup;
  final Future<void> Function() clear;
  final Future<String?> Function(String) export;
  final bool share;
  final void Function(WriteOperation, UiError, UiError?) markReadback;
  final String Function(String)? formatSummaryText;
  final Future<UiReportPreview> Function()? prepareFull;
  final bool Function()? rawCaptureEnabled;
  final void Function(bool)? setRawCaptureEnabled;
}

String _issueTime(DateTime time) => DateFormat('MM-dd HH:mm:ss').format(time);

Future<void> _showRecent(BuildContext context, UiIssueAccess access) async {
  final issues = await access.recent();
  if (!context.mounted) return;
  await showUiSheet<void>(
    context,
    builder: (context) => UiSheetBody(
      title: '最近的问题',
      subtitle: '本机保存 7 天，最多 100 条。点开一条即可单独反馈。',
      actions: [
        if (issues.isNotEmpty)
          TextButton.icon(
            icon: const Icon(Icons.delete_outline),
            label: const Text('清空记录'),
            onPressed: () async {
              final confirmed = await showDialog<bool>(
                context: context,
                builder: (context) => AlertDialog(
                  title: const Text('清空问题记录？'),
                  content: const Text('将删除当前列表中的本地错误摘要，不影响课程数据。'),
                  actions: [
                    TextButton(
                      onPressed: () => Navigator.pop(context, false),
                      child: const Text('取消'),
                    ),
                    FilledButton(
                      onPressed: () => Navigator.pop(context, true),
                      child: const Text('清空'),
                    ),
                  ],
                ),
              );
              if (confirmed != true || !context.mounted) return;
              await access.clear();
              if (context.mounted) Navigator.pop(context);
            },
          ),
      ],
      children: [
        if (issues.isEmpty)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 24),
            child: Center(child: Text('近期没有问题记录')),
          ),
        for (final issue in issues)
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: Text('${issue.operation} · ${issue.error.title}'),
            subtitle: Text(
              '${_issueTime(issue.time)}${issue.count > 1 ? ' · 重复 ${issue.count} 次' : ''}',
            ),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => _issueSheet(context, issue.error, access),
          ),
      ],
    ),
  );
}

Future<void> _issueSheet(
  BuildContext context,
  UiError error,
  UiIssueAccess? access,
) async {
  final id = _safeIssueId(error);
  if (id == null) return;
  final issue = access?.lookup(id);
  final summary = issue == null
      ? null
      : access?.formatSummaryText?.call(id) ??
            [
              '操作：${issue.operation}',
              '时间：${_issueTime(issue.time)}',
              '错误：${issue.error.code.wireName}',
              ...issue.details,
              '编号：$id',
            ].join('\n');
  await showUiSheet<void>(
    context,
    builder: (context) {
      final theme = Theme.of(context);
      final colors = theme.colorScheme;
      final isDark = theme.brightness == Brightness.dark;
      final muted = theme.textTheme.bodySmall?.copyWith(
        color: colors.onSurfaceVariant,
        height: 1.45,
      );
      final metaStyle = theme.textTheme.bodySmall?.copyWith(
        color: colors.onSurface,
        height: 1.45,
      );
      final message = error.message.trim();
      final isUpstream = error.isUpstreamServiceIssue;

      Future<void> copyText(String text, String successMessage) async {
        try {
          await Clipboard.setData(ClipboardData(text: text));
          if (context.mounted) {
            if (ScaffoldMessenger.maybeOf(context) case final messenger?) {
              uiShowFeedbackNotice(messenger, successMessage);
            }
          }
        } on Object {
          if (context.mounted) {
            if (ScaffoldMessenger.maybeOf(context) case final messenger?) {
              uiShowFeedbackNotice(messenger, '复制失败，可长按编号手动复制');
            }
          }
        }
      }

      final fullExport = access?.prepareFull == null
          ? null
          : _ReportExportButton(
              secondary: true,
              report: () => id,
              export: (_) => _confirmFull(context, access!),
              label: '导出完整诊断',
            );
      final techLines = <String>[
        '错误代码：${(issue?.error ?? error).code.wireName}',
        if (issue != null) ...issue.details,
      ];

      if (isUpstream) {
        final warning = UbaaTheme.warning(colors);
        final compactTextStyle = TextButton.styleFrom(
          minimumSize: const Size(0, 40),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
        );
        final compactOutlinedStyle = OutlinedButton.styleFrom(
          minimumSize: const Size(0, 40),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
        );
        final upstreamSingleExport = issue == null || access == null
            ? null
            : _ReportExportButton(
                secondary: true,
                style: compactOutlinedStyle,
                report: () => id,
                export: access.export,
                label: access.share ? '分享本次问题' : '保存本次问题',
              );
        final upstreamFullExport = access?.prepareFull == null
            ? null
            : _ReportExportButton(
                secondary: true,
                style: compactOutlinedStyle,
                report: () => id,
                export: (_) => _confirmFull(context, access!),
                label: '导出完整诊断',
              );
        return UiSheetBody(
          title: '错误详情',
          subtitle: issue == null
              ? error.title
              : '${issue.operation} · ${_issueTime(issue.time)}',
          children: [
            Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: Color.alphaBlend(
                  warning.withValues(alpha: isDark ? 0.14 : 0.07),
                  colors.surfaceContainerLow,
                ),
                borderRadius: BorderRadius.circular(UbaaTheme.controlRadius),
                border: Border.all(
                  color: warning.withValues(alpha: isDark ? 0.32 : 0.24),
                ),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(Icons.cloud_off_rounded, size: 20, color: warning),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '这通常是学校系统或网络波动导致',
                          style: theme.textTheme.titleSmall?.copyWith(
                            color: colors.onSurface,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          '应用端无法直接修复学校服务超时、限流或维护。建议稍后重试，或先用浏览器确认学校对应官网能否正常访问。',
                          style: muted,
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            if (message.isNotEmpty) ...[
              const SizedBox(height: 12),
              Text(
                message,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: colors.onSurface,
                  height: 1.45,
                ),
              ),
            ],
            const SizedBox(height: 16),
            Material(
              color: UbaaTheme.insetFill(colors),
              borderRadius: BorderRadius.circular(UbaaTheme.controlRadius),
              clipBehavior: Clip.antiAlias,
              child: ExpansionTile(
                shape: const Border(),
                collapsedShape: const Border(),
                tilePadding: const EdgeInsets.symmetric(horizontal: 14),
                childrenPadding: const EdgeInsets.fromLTRB(14, 0, 14, 14),
                expandedCrossAxisAlignment: CrossAxisAlignment.start,
                title: Text(
                  '官网正常？查看技术信息与反馈',
                  style: theme.textTheme.titleSmall?.copyWith(
                    color: colors.onSurface,
                  ),
                ),
                children: [
                  Text('若学校官网可正常打开但本应用持续失败，可导出以下信息协助排查。', style: muted),
                  const SizedBox(height: 10),
                  SelectableText('错误编号：$id', style: metaStyle),
                  for (final line in techLines)
                    SelectableText(line, style: metaStyle),
                  if (issue == null) ...[
                    const SizedBox(height: 6),
                    Text(
                      access == null ? uiDiagnosticsGuidance : '本次记录已过期或已清空。',
                      style: muted,
                    ),
                  ],
                  const SizedBox(height: 12),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      if (summary != null)
                        TextButton.icon(
                          style: compactTextStyle,
                          onPressed: () => copyText(summary, '诊断摘要已复制'),
                          icon: const Icon(Icons.copy_all_outlined, size: 18),
                          label: const Text('复制诊断摘要'),
                        ),
                      TextButton.icon(
                        style: compactTextStyle,
                        onPressed: () => copyText(id, '编号已复制'),
                        icon: const Icon(Icons.copy_outlined, size: 18),
                        label: const Text('复制编号'),
                      ),
                      ?upstreamSingleExport,
                      ?upstreamFullExport,
                    ],
                  ),
                ],
              ),
            ),
            const SizedBox(height: 12),
          ],
        );
      }

      return UiSheetBody(
        title: '错误详情',
        subtitle: issue == null
            ? error.title
            : '${issue.operation} · ${_issueTime(issue.time)}',
        primaryAction: issue == null || access == null
            ? fullExport
            : _ReportExportButton(
                report: () => id,
                export: access.export,
                label: access.share ? '分享本次问题' : '保存本次问题',
              ),
        actions: [if (issue != null && fullExport != null) fullExport],
        children: [
          if (message.isNotEmpty)
            Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: UbaaTheme.insetFill(colors),
                borderRadius: BorderRadius.circular(UbaaTheme.controlRadius),
              ),
              child: Text(
                message,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: colors.onSurface,
                  height: 1.45,
                ),
              ),
            ),
          const SizedBox(height: 12),
          Container(
            padding: const EdgeInsets.fromLTRB(14, 6, 6, 6),
            decoration: BoxDecoration(
              color: UbaaTheme.insetFill(colors),
              borderRadius: BorderRadius.circular(UbaaTheme.controlRadius),
            ),
            child: Row(
              children: [
                Expanded(child: SelectableText('错误编号：$id', style: metaStyle)),
                IconButton(
                  tooltip: '复制编号',
                  visualDensity: VisualDensity.compact,
                  onPressed: () => copyText(id, '编号已复制'),
                  icon: const Icon(Icons.copy_outlined, size: 18),
                ),
              ],
            ),
          ),
          if (summary != null) ...[
            const SizedBox(height: 10),
            Align(
              alignment: Alignment.centerLeft,
              child: FilledButton.tonalIcon(
                onPressed: () => copyText(summary, '诊断摘要已复制'),
                icon: const Icon(Icons.copy_all_outlined, size: 18),
                label: const Text('复制诊断摘要'),
              ),
            ),
          ],
          if (issue != null) ...[
            const SizedBox(height: 12),
            Material(
              color: UbaaTheme.insetFill(colors),
              borderRadius: BorderRadius.circular(UbaaTheme.controlRadius),
              clipBehavior: Clip.antiAlias,
              child: ExpansionTile(
                shape: const Border(),
                collapsedShape: const Border(),
                tilePadding: const EdgeInsets.symmetric(horizontal: 14),
                childrenPadding: const EdgeInsets.fromLTRB(14, 0, 14, 12),
                expandedCrossAxisAlignment: CrossAxisAlignment.start,
                title: Text(
                  '技术信息',
                  style: theme.textTheme.titleSmall?.copyWith(
                    color: colors.onSurface,
                  ),
                ),
                children: [
                  for (final line in techLines)
                    SelectableText(line, style: metaStyle),
                ],
              ),
            ),
            const SizedBox(height: 10),
            Text('仅包含本次问题和关联操作的错误摘要，不含请求记录或其他问题。', style: muted),
          ] else ...[
            const SizedBox(height: 12),
            SelectableText('错误代码：${error.code.wireName}', style: metaStyle),
            const SizedBox(height: 4),
            Text(
              access == null ? uiDiagnosticsGuidance : '本次记录已过期或已清空。',
              style: muted,
            ),
          ],
        ],
      );
    },
  );
}

Future<String?> _confirmFull(BuildContext context, UiIssueAccess access) async {
  final preview = await access.prepareFull!();
  if (!context.mounted) return null;
  final confirmed = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: const Text('确认诊断范围'),
      content: Text(preview.coverage),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, false),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context, true),
          child: Text(access.share ? '确认分享' : '确认保存'),
        ),
      ],
    ),
  );
  if (!context.mounted || confirmed != true) return null;
  return preview.send();
}
