import 'package:flutter/material.dart';
import 'package:ubaa_app/domain.dart';
import '../../shared/dialogs/form_page.dart' show showUiPage;
import '../../theme.dart' show UbaaTheme;

/// 登录或恢复会话前征求明示同意。拒绝返回 false，不改变本机账号。
Future<bool> uiShowPrivacyAgreement(
  BuildContext context, {
  required bool appServiceAvailable,
  required Future<void> Function() onAgree,
}) async =>
    await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (_) => PopScope(
        canPop: false,
        child: _PrivacyAgreementDialog(
          appServiceAvailable: appServiceAvailable,
          onAgree: onAgree,
        ),
      ),
    ) ??
    false;

class _PrivacyAgreementDialog extends StatefulWidget {
  const _PrivacyAgreementDialog({
    required this.appServiceAvailable,
    required this.onAgree,
  });

  final bool appServiceAvailable;
  final Future<void> Function() onAgree;

  @override
  State<_PrivacyAgreementDialog> createState() =>
      _PrivacyAgreementDialogState();
}

class _PrivacyAgreementDialogState extends State<_PrivacyAgreementDialog> {
  bool _saving = false;
  bool _failed = false;

  Future<void> _agree() async {
    setState(() {
      _saving = true;
      _failed = false;
    });
    try {
      await widget.onAgree();
      if (mounted) Navigator.of(context).pop(true);
    } on Object {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _failed = true;
      });
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('隐私政策'),
    scrollable: true,
    content: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text('请阅读并同意《隐私政策》后使用 UBAA。'),
        if (widget.appServiceAvailable) ...[
          const SizedBox(height: 8),
          const Text(
            '首次同意后将开启产品改进统计，按天汇总功能使用情况与错误类别，不包含密码、成绩、课表等内容，可随时在设置中关闭；此前已关闭统计的设备在重新同意后保持关闭。',
          ),
        ],
        const SizedBox(height: 8),
        TextButton.icon(
          style: TextButton.styleFrom(padding: EdgeInsets.zero),
          onPressed: _saving
              ? null
              : () => uiShowPrivacyPolicy(context, bundledPrivacyPolicy),
          icon: const Icon(Icons.description_outlined, size: 18),
          label: const Text('查看隐私政策全文'),
        ),
        const SizedBox(height: 8),
        Text(
          '本软件为学生开发的第三方工具，与北京航空航天大学官方无关。',
          style: Theme.of(context).textTheme.bodySmall?.copyWith(
            color: Theme.of(context).colorScheme.onSurfaceVariant,
          ),
        ),
        if (_failed) ...[
          const SizedBox(height: 8),
          Text(
            '隐私政策同意未保存，请重试。',
            style: TextStyle(color: Theme.of(context).colorScheme.error),
          ),
        ],
      ],
    ),
    actions: [
      TextButton(
        onPressed: _saving ? null : () => Navigator.of(context).pop(false),
        child: const Text('不同意'),
      ),
      FilledButton(onPressed: _saving ? null : _agree, child: const Text('同意')),
    ],
  );
}

/// 隐私政策全文。正文随应用构建嵌入，查看时不联网。
Future<void> uiShowPrivacyPolicy(
  BuildContext context,
  PrivacyPolicyDocument policy,
) => showUiPage<void>(
  context,
  fixedHeight: true,
  builder: (_) => PrivacyPolicyPage(policy: policy),
);

class PrivacyPolicyPage extends StatelessWidget {
  const PrivacyPolicyPage({super.key, required this.policy});
  final PrivacyPolicyDocument policy;
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(titleSpacing: 4, title: Text(policy.title)),
      body: SelectionArea(
        child: ListView(
          key: const ValueKey('privacy-policy-body'),
          padding: UbaaTheme.pageInsets(context, top: 8, bottom: 24),
          children: [
            Text(
              '第 ${policy.version} 版',
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 8),
            for (final block in policy.blocks) _PolicyBlock(block),
          ],
        ),
      ),
    );
  }
}

class _PolicyBlock extends StatelessWidget {
  const _PolicyBlock(this.block);
  final PrivacyPolicyBlock block;
  Widget _text(TextStyle? style) {
    if (block.bold.isEmpty) return Text(block.text, style: style);
    final spans = <TextSpan>[];
    var offset = 0;
    for (final (start, end) in block.bold) {
      spans.add(TextSpan(text: block.text.substring(offset, start)));
      spans.add(
        TextSpan(
          text: block.text.substring(start, end),
          style: const TextStyle(fontWeight: FontWeight.bold),
        ),
      );
      offset = end;
    }
    spans.add(TextSpan(text: block.text.substring(offset)));
    return Text.rich(TextSpan(children: spans), style: style);
  }

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    return switch (block.kind) {
      PrivacyPolicyBlockKind.heading => Padding(
        padding: const EdgeInsets.only(top: 16, bottom: 8),
        child: _text(
          (block.level <= 2 ? text.titleMedium : text.titleSmall)?.copyWith(
            fontWeight: FontWeight.w500,
          ),
        ),
      ),
      PrivacyPolicyBlockKind.paragraph => Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: _text(text.bodyMedium?.copyWith(height: 1.5)),
      ),
      PrivacyPolicyBlockKind.bullet => Padding(
        padding: const EdgeInsets.only(left: 4, bottom: 6),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Padding(padding: EdgeInsets.only(right: 8), child: Text('•')),
            Expanded(child: _text(text.bodyMedium?.copyWith(height: 1.5))),
          ],
        ),
      ),
    };
  }
}
