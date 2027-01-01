import '../shared/dialogs/sheet.dart' show showUiSheet, UiSheetBody;
import '../theme.dart' show UbaaTheme;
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
    this.onErrorShown,
    this.exportLabel = '分享诊断报告',
    this.openAppLink,
    required super.child,
    super.key,
  });
  final Future<String?> Function(String report)? exportReport;
  final String exportLabel;
  final UiIssueAccess? issues;
  final void Function(BuildContext)? onLogin;
  final void Function(UiError error, {String? feature})? onErrorShown;
  final Future<bool> Function(AppLink)? openAppLink;

  static UiDiagnosticsScope? of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<UiDiagnosticsScope>();

  @override
  bool updateShouldNotify(UiDiagnosticsScope oldWidget) =>
      onLogin != oldWidget.onLogin ||
      onErrorShown != oldWidget.onErrorShown ||
      issues != oldWidget.issues ||
      exportReport != oldWidget.exportReport ||
      exportLabel != oldWidget.exportLabel ||
      openAppLink != oldWidget.openAppLink;
}

/// 未提供单项导出能力时指向设置。
const uiDiagnosticsGuidance = '如需反馈，请查看「设置 › 诊断信息」。';

/// 统一解析错误在卡片、状态面板和行内重试中的语义色与图标。
({Color accent, IconData icon}) uiErrorVisualTone(
  UiError error,
  ColorScheme colors,
) {
  if (error.isUpstreamServiceIssue) {
    return (
      accent: UbaaTheme.warning(colors),
      icon: switch (error.code) {
        UbaaErrorCode.timeout => Icons.schedule_rounded,
        UbaaErrorCode.networkError => Icons.wifi_off_rounded,
        _ => Icons.cloud_off_rounded,
      },
    );
  }
  if (error.action == UiErrorAction.login &&
      error.code != UbaaErrorCode.invalidCredentials &&
      error.code != UbaaErrorCode.passwordRiskConfirmationFailed) {
    return (accent: colors.primary, icon: Icons.lock_outline_rounded);
  }
  if (error.action == UiErrorAction.update) {
    return (accent: colors.primary, icon: Icons.system_update_rounded);
  }
  if (error.code == UbaaErrorCode.outcomeUnknown) {
    return (
      accent: UbaaTheme.warning(colors),
      icon: Icons.warning_amber_rounded,
    );
  }
  return (accent: colors.error, icon: Icons.error_outline_rounded);
}

/// 统一错误卡片，避免将上游正文、URL 或堆栈直接展示给用户。
class FriendlyErrorCard extends StatefulWidget {
  const FriendlyErrorCard({
    required this.error,
    this.feature,
    this.onRetry,
    this.allowManualRetry = false,
    this.showLoginAction = true,
    this.diagnosticsGuidance = uiDiagnosticsGuidance,
    super.key,
  });

  final UiError error;
  final String? feature;
  final VoidCallback? onRetry;
  final bool allowManualRetry;
  final bool showLoginAction;

  /// 设置页不可达的现场（如登录页）可改为指向就近的诊断入口。
  final String diagnosticsGuidance;

  @override
  State<FriendlyErrorCard> createState() => _FriendlyErrorCardState();
}

class _FriendlyErrorCardState extends State<FriendlyErrorCard> {
  (String?, String)? _lastReportedKey;
  bool _reportScheduled = false;

  (String?, String) _dedupeKey(UiError error) =>
      (widget.feature, _safeIssueId(error) ?? error.code.wireName);

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (UiDiagnosticsScope.of(context)?.onErrorShown != null &&
        _dedupeKey(widget.error) != _lastReportedKey) {
      _scheduleReport();
    }
  }

  @override
  void didUpdateWidget(FriendlyErrorCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.feature != widget.feature ||
        _dedupeKey(widget.error) != _lastReportedKey) {
      _scheduleReport();
    }
  }

  void _scheduleReport() {
    if (_reportScheduled) return;
    _reportScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _reportScheduled = false;
      if (!mounted) return;
      final onErrorShown = context
          .getInheritedWidgetOfExactType<UiDiagnosticsScope>()
          ?.onErrorShown;
      if (onErrorShown == null) return;
      final key = _dedupeKey(widget.error);
      if (key == _lastReportedKey) return;
      _lastReportedKey = key;
      onErrorShown(widget.error, feature: widget.feature);
    });
  }

  @override
  Widget build(BuildContext context) {
    final error = widget.error;
    final onRetry = widget.onRetry;
    final allowManualRetry = widget.allowManualRetry;
    final showLoginAction = widget.showLoginAction;
    final diagnosticsGuidance = widget.diagnosticsGuidance;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final tone = uiErrorVisualTone(error, colors);
    final accent = tone.accent;
    final message = error.message.trim();
    final login = UiDiagnosticsScope.of(context)?.onLogin;
    final issueId = _safeIssueId(error);
    final hasSheetDetails =
        issueId != null && UiDiagnosticsScope.of(context)?.issues != null;
    final hasInlineDetails = issueId != null && !hasSheetDetails;
    final buttonStyle = FilledButton.styleFrom(
      minimumSize: const Size(0, 40),
      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 10),
    );
    final primaryAction =
        error.action == UiErrorAction.login && showLoginAction && login != null
        ? FilledButton.tonal(
            style: buttonStyle,
            onPressed: () => login(context),
            child: const Text('重新登录'),
          )
        : error.action != UiErrorAction.verify &&
              error.action != UiErrorAction.update &&
              error.action != UiErrorAction.login &&
              (error.retryable || allowManualRetry) &&
              onRetry != null
        ? FilledButton.tonal(
            style: buttonStyle,
            onPressed: onRetry,
            child: Text(error.actionLabel ?? '重试'),
          )
        : null;
    return Material(
      color: Color.alphaBlend(
        accent.withValues(alpha: isDark ? 0.11 : 0.05),
        colors.surfaceContainerLow,
      ),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(UbaaTheme.cardRadius),
        side: BorderSide(color: accent.withValues(alpha: isDark ? 0.30 : 0.22)),
      ),
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Container(
                  width: 40,
                  height: 40,
                  decoration: BoxDecoration(
                    color: accent.withValues(alpha: isDark ? 0.18 : 0.12),
                    borderRadius: BorderRadius.circular(
                      UbaaTheme.controlRadius,
                    ),
                  ),
                  child: Icon(tone.icon, size: 22, color: accent),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(
                        error.title,
                        style: theme.textTheme.titleMedium?.copyWith(
                          color: colors.onSurface,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      if (!uiErrorMessageRestatesTitle(
                        error.title,
                        message,
                      )) ...[
                        const SizedBox(height: 6),
                        Text(
                          message,
                          style: theme.textTheme.bodyMedium?.copyWith(
                            color: colors.onSurfaceVariant,
                            height: 1.45,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ],
            ),
            if (hasInlineDetails) ...<Widget>[
              const SizedBox(height: 16),
              _ErrorDetails(
                issueId: issueId,
                code: error.code.wireName,
                guidance: diagnosticsGuidance,
                primaryAction: primaryAction,
              ),
            ] else if (primaryAction != null || hasSheetDetails) ...<Widget>[
              const SizedBox(height: 16),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: <Widget>[
                  ?primaryAction,
                  if (hasSheetDetails)
                    TextButton.icon(
                      style: _detailsButtonStyle(colors),
                      onPressed: uiErrorDetailsAction(context, error),
                      icon: const Icon(Icons.info_outline_rounded, size: 17),
                      label: const Text('错误详情'),
                    ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }
}

ButtonStyle _detailsButtonStyle(ColorScheme colors) => TextButton.styleFrom(
  foregroundColor: colors.onSurfaceVariant,
  minimumSize: const Size(0, 40),
  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
);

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

/// 错误编号默认收起；展开后在柔和圆角容器内列出，并指引到诊断信息分享。
class _ErrorDetails extends StatefulWidget {
  const _ErrorDetails({
    required this.issueId,
    required this.code,
    required this.guidance,
    this.primaryAction,
  });
  final String issueId, code, guidance;
  final Widget? primaryAction;

  @override
  State<_ErrorDetails> createState() => _ErrorDetailsState();
}

class _ErrorDetailsState extends State<_ErrorDetails> {
  bool _open = false;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final detail = theme.textTheme.bodySmall?.copyWith(
      color: colors.onSurface,
      height: 1.45,
    );
    final muted = theme.textTheme.bodySmall?.copyWith(
      color: colors.onSurfaceVariant,
      height: 1.45,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            ?widget.primaryAction,
            TextButton.icon(
              style: _detailsButtonStyle(colors),
              onPressed: () => setState(() => _open = !_open),
              icon: Icon(
                _open ? Icons.expand_less_rounded : Icons.info_outline_rounded,
                size: 17,
              ),
              label: const Text('错误详情'),
            ),
          ],
        ),
        if (_open) ...[
          const SizedBox(height: 12),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: UbaaTheme.insetFill(colors),
              borderRadius: BorderRadius.circular(UbaaTheme.controlRadius),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SelectableText('错误编号：${widget.issueId}', style: detail),
                SelectableText('错误代码：${widget.code}', style: detail),
                const SizedBox(height: 6),
                Text(widget.guidance, style: muted),
              ],
            ),
          ),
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
    this.style,
    required this.report,
    required this.export,
    required this.label,
  });
  final bool secondary;
  final ButtonStyle? style;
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
          style: widget.style,
          onPressed: _busy ? null : _export,
          icon: const Icon(Icons.ios_share_outlined, size: 18),
          label: Text(widget.label),
        )
      : FilledButton.icon(
          style: widget.style,
          onPressed: _busy ? null : _export,
          icon: const Icon(Icons.ios_share_outlined, size: 18),
          label: Text(widget.label),
        );
}
