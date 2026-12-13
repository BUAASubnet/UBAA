import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import '../../shared/dialogs/confirmation.dart';
import '../../shared/dialogs/scope_boundary.dart';
import '../../shared/feedback.dart';

/// 写入的确认方式。
///
/// [confirmed] 为 true 表示用户已在发起界面明确确认（例如输入名称后点「新建」，
/// 或批量操作开头的统一确认），此时直接提交。
class BhpanWriteStyle {
  const BhpanWriteStyle({
    this.confirmed = false,
    this.note,
    this.summary,
    this.onConfirmed,
  });
  final bool confirmed;

  /// 显示在确认内容最前面的补充说明，例如「云端没有相同文件，将完整上传」。
  final String? note;

  /// 确认摘要（默认由 [request] 推导）。
  final String? summary;

  /// 用户确认写入（或 `confirmed == true` 直接执行）前调用，用于启动传输进度卡片。
  final VoidCallback? onConfirmed;
}

typedef BhpanWriteRunner =
    Future<ActionResult?> Function(
      BhpanMutation request, [
      BhpanWriteStyle style,
    ]);

/// 各类写入的确认标题、按钮文字和是否危险。
(String, String, bool) bhpanConfirmText(BhpanMutationKind kind) =>
    switch (kind) {
      BhpanMutationKind.createFolder => ('新建文件夹', '新建', false),
      BhpanMutationKind.rename => ('重命名', '重命名', false),
      BhpanMutationKind.move => ('移动到这里？', '移动', false),
      BhpanMutationKind.copy => ('复制到这里？', '复制', false),
      BhpanMutationKind.recycle => ('移入回收站？', '移入回收站', true),
      BhpanMutationKind.restore => ('从回收站恢复？', '恢复', false),
      BhpanMutationKind.deleteForever => ('永久删除？', '永久删除', true),
      BhpanMutationKind.createShare => ('创建分享链接', '创建', false),
      BhpanMutationKind.updateShare => ('保存分享设置', '保存', false),
      BhpanMutationKind.cancelShare => ('取消分享？', '取消分享', true),
      BhpanMutationKind.uploadFast => ('上传文件', '确认上传', false),
      BhpanMutationKind.upload => ('上传文件', '上传', false),
    };

/// 写入成功后的简短结论；失败仍沿用统一的提交结果文案。
String bhpanDoneText(BhpanMutationKind kind) => switch (kind) {
  BhpanMutationKind.createFolder => '已新建文件夹',
  BhpanMutationKind.rename => '已重命名',
  BhpanMutationKind.move => '已移动',
  BhpanMutationKind.copy => '已复制',
  BhpanMutationKind.recycle => '已移入回收站',
  BhpanMutationKind.restore => '已恢复',
  BhpanMutationKind.deleteForever => '已永久删除',
  BhpanMutationKind.createShare => '已创建分享',
  BhpanMutationKind.updateShare => '已保存分享设置',
  BhpanMutationKind.cancelShare => '已取消分享',
  BhpanMutationKind.uploadFast || BhpanMutationKind.upload => '上传成功',
};

void bhpanShowOutcome(
  BuildContext context,
  BhpanMutationKind kind,
  ActionResult result,
) {
  if (result.success) {
    UbaaFeedback.show(
      context,
      bhpanDoneText(kind),
      kind: UbaaFeedbackKind.success,
    );
  } else {
    UbaaFeedback.showActionResult(context, result);
  }
}

String? bhpanConsequence(BhpanMutationKind kind) => switch (kind) {
  BhpanMutationKind.deleteForever => '永久删除后无法找回。',
  BhpanMutationKind.cancelShare => '取消后，已发出的链接会立即失效。',
  BhpanMutationKind.uploadFast => '优先尝试云端秒传，若未命中则完整上传文件内容。',
  BhpanMutationKind.createFolder ||
  BhpanMutationKind.rename ||
  BhpanMutationKind.move ||
  BhpanMutationKind.copy ||
  BhpanMutationKind.recycle ||
  BhpanMutationKind.restore ||
  BhpanMutationKind.createShare ||
  BhpanMutationKind.updateShare ||
  BhpanMutationKind.upload => null,
};

String _defaultSummary(BhpanMutation request) => switch (request.kind) {
  BhpanMutationKind.createFolder => '新建文件夹「${request.name ?? ''}」',
  BhpanMutationKind.rename => '重命名为「${request.name ?? ''}」',
  BhpanMutationKind.move => '移动所选项目到目标目录',
  BhpanMutationKind.copy => '复制所选项目到目标目录',
  BhpanMutationKind.recycle => '将所选项目移入回收站',
  BhpanMutationKind.restore => '从回收站恢复所选项目',
  BhpanMutationKind.deleteForever => '永久删除所选项目',
  BhpanMutationKind.createShare => '创建分享链接',
  BhpanMutationKind.updateShare => '保存分享设置',
  BhpanMutationKind.cancelShare => '取消当前分享链接',
  BhpanMutationKind.uploadFast =>
    '上传「${request.name ?? request.source?.name ?? ''}」',
  BhpanMutationKind.upload =>
    '上传「${request.name ?? request.source?.name ?? ''}」',
};

/// 前端确认并直接执行网盘写入，不再使用两段式意图协商。
Future<ActionResult?> runBhpanWriteFlow({
  required BuildContext context,
  required BhpanMutation request,
  required ValueListenable<int> generation,
  required Future<ActionResult> Function(BhpanMutation request) execute,
  required bool Function() isCurrent,
  BhpanWriteStyle style = const BhpanWriteStyle(),
}) async {
  if (!isCurrent() || !context.mounted) return null;
  if (!style.confirmed) {
    final accepted =
        await showDialog<bool>(
          context: context,
          builder: (c) => UiScopeBoundary(
            generation: generation,
            child: _ConfirmDialog(
              kind: request.kind,
              summary: style.summary ?? _defaultSummary(request),
              note: style.note,
            ),
          ),
        ) ==
        true;
    if (!accepted || !isCurrent()) return null;
  }
  style.onConfirmed?.call();
  return await execute(request);
}

class _ConfirmDialog extends StatelessWidget {
  const _ConfirmDialog({required this.kind, required this.summary, this.note});
  final BhpanMutationKind kind;
  final String summary;
  final String? note;
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final (title, action, danger) = bhpanConfirmText(kind);
    final consequence = bhpanConsequence(kind);
    return AlertDialog(
      icon: danger
          ? Icon(Icons.warning_amber_rounded, color: colors.error)
          : null,
      title: Text(title),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (note != null) ...[
            Text(note!, style: theme.textTheme.bodyMedium),
            const SizedBox(height: 12),
          ],
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: colors.surfaceContainerHigh,
              borderRadius: BorderRadius.circular(12),
            ),
            child: Text(summary, style: theme.textTheme.bodyMedium),
          ),
          if (consequence != null) ...[
            const SizedBox(height: 12),
            Text(
              consequence,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: danger ? colors.error : colors.onSurfaceVariant,
              ),
            ),
          ],
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, false),
          child: const Text('取消'),
        ),
        FilledButton(
          style: danger ? uiDangerButtonStyle(context) : null,
          onPressed: () => Navigator.pop(context, true),
          child: Text(action),
        ),
      ],
    );
  }
}
