import '../shared/dialogs/sheet.dart' show showUiSheet, UiSheetBody;
import 'feedback_notice.dart' show uiShowFeedbackNotice;
import 'app_links.dart' show uiShowAppLinkFailure;
import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:intl/intl.dart';
import 'package:ubaa_app/domain.dart';

part 'issue_history.dart';

/// 所有错误卡共用本次运行的诊断出口，包括弹窗中的错误卡。
class UiDiagnosticsScope extends InheritedWidget {
  const UiDiagnosticsScope({
    this.exportReport,
    this.issues,
    this.onLogin,
    this.exportLabel = '分享诊断报告',
    this.openAppLink,
    required super.child,
    super.key,
  });
  final Future<String?> Function(String report)? exportReport;
  final String exportLabel;
  final UiIssueAccess? issues;
  final void Function(BuildContext)? onLogin;
  final Future<bool> Function(AppLink)? openAppLink;

  static UiDiagnosticsScope? of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<UiDiagnosticsScope>();

  @override
  bool updateShouldNotify(UiDiagnosticsScope oldWidget) =>
      onLogin != oldWidget.onLogin ||
      issues != oldWidget.issues ||
      exportReport != oldWidget.exportReport ||
      exportLabel != oldWidget.exportLabel ||
      openAppLink != oldWidget.openAppLink;
}

/// 未提供单项导出能力时指向设置。
const uiDiagnosticsGuidance = '如需反馈，请查看「设置 › 诊断信息」。';

/// 统一错误卡片，避免将上游正文、URL 或堆栈直接展示给用户。
class FriendlyErrorCard extends StatelessWidget {
  const FriendlyErrorCard({
    required this.error,
    this.onRetry,
    this.allowManualRetry = false,
    this.showLoginAction = true,
    this.diagnosticsGuidance = uiDiagnosticsGuidance,
    super.key,
  });

  final UiError error;
  final VoidCallback? onRetry;
  final bool allowManualRetry;
  final bool showLoginAction;

  /// 设置页不可达的现场（如登录页）可改为指向就近的诊断入口。
  final String diagnosticsGuidance;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final fg = colors.onErrorContainer;
    final message = error.message.trim();
    final login = UiDiagnosticsScope.of(context)?.onLogin;
    return Card(
      color: colors.errorContainer,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Icon(Icons.error_outline, color: fg),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    error.title,
                    style: theme.textTheme.titleSmall?.copyWith(
                      color: fg,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                  if (!uiErrorMessageRestatesTitle(error.title, message)) ...[
                    const SizedBox(height: 4),
                    Text(
                      message,
                      style: theme.textTheme.bodyMedium?.copyWith(color: fg),
                    ),
                  ],
                  if (_safeIssueId(error) != null &&
                      UiDiagnosticsScope.of(context)?.issues != null)
                    TextButton.icon(
                      onPressed: uiErrorDetailsAction(context, error),
                      icon: const Icon(Icons.info_outline, size: 18),
                      label: const Text('错误详情'),
                    )
                  else if (_safeIssueId(error) case final id?)
                    _ErrorDetails(
                      issueId: id,
                      code: error.code.wireName,
                      guidance: diagnosticsGuidance,
                    ),
                  if (error.action == UiErrorAction.login &&
                      showLoginAction &&
                      login != null) ...<Widget>[
                    const SizedBox(height: 12),
                    FilledButton.tonal(
                      onPressed: () => login(context),
                      child: const Text('重新登录'),
                    ),
                  ] else if (error.action != UiErrorAction.verify &&
                      error.action != UiErrorAction.update &&
                      error.action != UiErrorAction.login &&
                      (error.retryable || allowManualRetry) &&
                      onRetry != null) ...<Widget>[
                    const SizedBox(height: 12),
                    FilledButton.tonal(
                      onPressed: onRetry,
                      child: Text(error.actionLabel ?? '重试'),
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

String? _safeIssueId(UiError error) {
  final id = error.issueId;
  return id != null && RegExp(r'^[A-Za-z0-9_-]{1,64}$').hasMatch(id)
      ? id
      : null;
}

/// 行内状态与短提示使用同一个错误详情入口。
VoidCallback? uiErrorDetailsAction(BuildContext context, UiError? error) {
  if (error == null || _safeIssueId(error) == null) return null;
  return () {
    if (context.mounted) unawaited(uiShowErrorDetails(context, error));
  };
}

Future<void> uiShowErrorDetails(BuildContext context, UiError error) =>
    _issueSheet(
      context,
      error,
      context.getInheritedWidgetOfExactType<UiDiagnosticsScope>()?.issues,
    );

/// 说明只是换一种说法重复标题时（“暂/暂时”、结尾“请稍后重试”）不再显示。
bool uiErrorMessageRestatesTitle(String title, String message) {
  String core(String text) => text
      .trim()
      .replaceAll(RegExp(r'[，,。.！!\s]*请稍后(再)?重试[。.！!]*$'), '')
      .replaceAll(RegExp(r'[。.！!]+$'), '')
      .replaceAll('暂时', '暂');
  final body = core(message);
  return body.isEmpty || body == core(title);
}

/// 错误编号默认收起；展开后以小字列出，并指引到诊断信息分享。
class _ErrorDetails extends StatefulWidget {
  const _ErrorDetails({
    required this.issueId,
    required this.code,
    required this.guidance,
  });
  final String issueId, code, guidance;

  @override
  State<_ErrorDetails> createState() => _ErrorDetailsState();
}

class _ErrorDetailsState extends State<_ErrorDetails> {
  bool _open = false;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final fg = theme.colorScheme.onErrorContainer;
    final small = theme.textTheme.bodySmall?.copyWith(color: fg);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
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
          onPressed: () => setState(() => _open = !_open),
          icon: Icon(_open ? Icons.expand_less : Icons.expand_more, size: 18),
          label: const Text('错误详情'),
        ),
        if (_open) ...[
          SelectableText('错误编号：${widget.issueId}', style: small),
          SelectableText('错误代码：${widget.code}', style: small),
          const SizedBox(height: 6),
          Text(widget.guidance, style: small),
        ],
      ],
    );
  }
}

/// 完整诊断仅从此处主动导出。
Future<void> uiShowDiagnosticsDialog(
  BuildContext context,
  String Function() readDiagnostics, {
  bool summaryOnly = false,
}) async {
  String? readReport() {
    try {
      return readDiagnostics();
    } on Object {
      return null;
    }
  }

  final scope = context.getInheritedWidgetOfExactType<UiDiagnosticsScope>();
  await showUiSheet<void>(
    context,
    builder: (context) {
      final theme = Theme.of(context);
      final colors = theme.colorScheme;
      final muted = theme.textTheme.bodySmall?.copyWith(
        color: colors.onSurfaceVariant,
      );
      return UiSheetBody(
        title: '诊断信息',
        primaryAction: switch (scope?.exportReport) {
          final export? => _ReportExportButton(
            secondary: scope?.issues != null,
            report: readReport,
            export: !summaryOnly && scope?.issues?.prepareFull != null
                ? (_) => _confirmFull(context, scope!.issues!)
                : export,
            label: summaryOnly && scope!.issues != null
                ? (scope.issues!.share ? '分享错误摘要' : '保存错误摘要')
                : scope!.exportLabel,
          ),
          null => null,
        },
        children: [
          if (scope?.issues case final issues?)
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.history),
              title: const Text('最近的问题'),
              subtitle: const Text('选一条错误单独反馈，不含请求记录'),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => _showRecent(context, issues),
            ),
          if (!summaryOnly &&
              scope?.issues?.rawCaptureEnabled != null &&
              scope?.issues?.setRawCaptureEnabled != null)
            StatefulBuilder(
              builder: (context, setState) {
                final enabled = scope!.issues!.rawCaptureEnabled!();
                return SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('记录本次运行请求（脱敏）'),
                  subtitle: const Text('默认开启，仅存于本次运行内存、不落盘；关闭后立即清空记录'),
                  value: enabled,
                  onChanged: (value) {
                    scope.issues!.setRawCaptureEnabled!(value);
                    setState(() {});
                  },
                );
              },
            ),
          const SizedBox(height: 16),
          if (!summaryOnly && scope?.issues?.prepareFull != null)
            const Text('完整诊断可能包含其他问题和本次运行的脱敏请求记录，仅在需要进一步排查时使用。'),
          const SizedBox(height: 12),
          Text('分享或保存文件不会自动上传，也不会提交反馈。', style: muted),
          if (scope?.openAppLink case final openAppLink?) ...[
            const SizedBox(height: 12),
            Text('反馈时可说明设备系统、连接方式和复现步骤，也可附上诊断文件。', style: muted),
            const SizedBox(height: 4),
            Wrap(
              spacing: 8,
              runSpacing: 4,
              children: [
                TextButton.icon(
                  onPressed: () => unawaited(
                    _openAppLink(context, openAppLink, AppLink.feedback),
                  ),
                  icon: const Icon(Icons.open_in_new, size: 18),
                  label: const Text('打开反馈页面'),
                ),
                TextButton.icon(
                  onPressed: () => unawaited(
                    _openAppLink(context, openAppLink, AppLink.userGroup),
                  ),
                  icon: const Icon(Icons.groups_outlined, size: 18),
                  label: const Text('加入用户群'),
                ),
              ],
            ),
          ],
          if (scope?.exportReport == null) ...[
            const SizedBox(height: 12),
            Text('当前构建不支持分享诊断。', style: muted),
          ],
        ],
      );
    },
  );
}

Future<void> _openAppLink(
  BuildContext context,
  Future<bool> Function(AppLink) open,
  AppLink link,
) async {
  try {
    if (await open(link)) return;
  } on Object {
    // 系统浏览器不可用时提供可复制的地址。
  }
  if (context.mounted) await uiShowAppLinkFailure(context, link);
}

/// 一次只打开一个系统面板；失败后可重试。
class _ReportExportButton extends StatefulWidget {
  const _ReportExportButton({
    this.secondary = false,
    required this.report,
    required this.export,
    required this.label,
  });
  final bool secondary;
  final String? Function() report;
  final Future<String?> Function(String) export;
  final String label;
  @override
  State<_ReportExportButton> createState() => _ReportExportButtonState();
}

class _ReportExportButtonState extends State<_ReportExportButton> {
  bool _busy = false;
  Future<void> _export() async {
    if (_busy) return;
    setState(() => _busy = true);
    String? message;
    try {
      final report = widget.report();
      if (report == null) {
        message = '当前无法读取诊断信息，请稍后重试';
      } else {
        message = await widget.export(report);
      }
    } on Object catch (error) {
      message = error is UiError && error.code == UbaaErrorCode.unsupported
          ? error.message
          : '诊断未能导出，请重试';
    } finally {
      if (mounted) setState(() => _busy = false);
    }
    if (mounted && message != null) {
      if (ScaffoldMessenger.maybeOf(context) case final messenger?)
        uiShowFeedbackNotice(messenger, message);
    }
  }

  @override
  Widget build(BuildContext context) => widget.secondary
      ? OutlinedButton.icon(
          onPressed: _busy ? null : _export,
          icon: const Icon(Icons.ios_share_outlined, size: 18),
          label: Text(widget.label),
        )
      : FilledButton.icon(
          onPressed: _busy ? null : _export,
          icon: const Icon(Icons.ios_share_outlined, size: 18),
          label: Text(widget.label),
        );
}
