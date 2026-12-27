import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show Clipboard;
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/host.dart' show UbaaHostMedia;

import '../../shared/feedback.dart' show UbaaFeedback, UbaaFeedbackKind;
import '../../shared/loading.dart' show LoadingGlyph;
import '../../theme.dart';
import 'access.dart';
import 'format.dart';
import 'webview_auth_page.dart';

final _mailWebmailUri = Uri.parse('https://mail.buaa.edu.cn/');

/// 校园邮箱绑定引导页（根据宿主 WebView 能力自动切换一键生成引导或 3 步浏览器引导）。
class MailSetupPage extends StatefulWidget {
  const MailSetupPage({
    super.key,
    required this.access,
    required this.onBound,
    this.notice,
  });

  final MailAccess access;
  final ValueChanged<MailBindingStatus> onBound;
  final String? notice;

  @override
  State<MailSetupPage> createState() => _MailSetupPageState();
}

class _MailSetupPageState extends State<MailSetupPage> {
  late final TextEditingController _email;
  final TextEditingController _password = TextEditingController();
  bool _obscurePassword = true;
  bool _manualExpanded = false;
  bool _submitting = false;
  String? _errorMessage;

  @override
  void initState() {
    super.initState();
    _email = TextEditingController(text: widget.access.defaultEmail ?? '');
  }

  @override
  void didUpdateWidget(covariant MailSetupPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.access.defaultEmail != widget.access.defaultEmail &&
        _email.text.trim().isEmpty &&
        widget.access.defaultEmail != null) {
      _email.text = widget.access.defaultEmail!;
    }
  }

  @override
  void dispose() {
    _email.dispose();
    _password.dispose();
    super.dispose();
  }

  Future<void> _openWebViewGuide() async {
    if (_submitting) return;
    final rawEmail = _email.text.trim();
    String? initialEmail;
    if (rawEmail.isNotEmpty) {
      initialEmail = normalizeBuaaMailAddress(rawEmail);
      if (initialEmail == null) {
        UbaaFeedback.show(
          context,
          '请输入有效的北航学号或 @buaa.edu.cn 邮箱地址',
          kind: UbaaFeedbackKind.error,
        );
        return;
      }
      _email.text = initialEmail;
    }
    final status = await Navigator.of(context).push<MailBindingStatus>(
      MaterialPageRoute(
        builder: (_) => MailWebViewAuthPage(
          access: widget.access,
          initialEmail: initialEmail,
        ),
      ),
    );
    if (mounted && status != null && status.bound) {
      widget.onBound(status);
    }
  }

  Future<void> _pastePassword() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final text = data?.text?.trim();
    if (!mounted) return;
    if (text == null || text.isEmpty) {
      UbaaFeedback.show(context, '剪贴板为空');
      return;
    }
    setState(() {
      _password.text = text;
      _errorMessage = null;
    });
  }

  Future<void> _submitManual() async {
    if (_submitting) return;
    final email = normalizeBuaaMailAddress(_email.text);
    final password = _password.text.trim();
    if (email == null) {
      setState(() => _errorMessage = '请输入有效的北航学号或 @buaa.edu.cn 邮箱地址');
      return;
    }
    if (password.isEmpty) {
      setState(() => _errorMessage = '请输入客户端专用密码');
      return;
    }
    _email.text = email;
    setState(() {
      _submitting = true;
      _errorMessage = null;
    });
    try {
      final status = await widget.access.bind(email, password);
      if (!mounted) return;
      _password.clear();
      UbaaFeedback.show(context, '校园邮箱已绑定', kind: UbaaFeedbackKind.success);
      widget.onBound(status);
    } on Object catch (error) {
      if (!mounted) return;
      final issue = mailUiError(error, '验证失败，请确认填写的是客户端专用密码且网络直连可达');
      setState(() => _errorMessage = issue.message);
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  Widget _buildManualForm(ThemeData theme, ColorScheme colors) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      TextField(
        key: const ValueKey('mail-setup-email'),
        controller: _email,
        enabled: !_submitting,
        keyboardType: TextInputType.emailAddress,
        decoration: const InputDecoration(
          labelText: '北航邮箱地址',
          hintText: '北航学号或邮箱别名，可省略 @buaa.edu.cn',
          border: OutlineInputBorder(),
        ),
      ),
      const SizedBox(height: 12),
      TextField(
        key: const ValueKey('mail-setup-password'),
        controller: _password,
        enabled: !_submitting,
        obscureText: _obscurePassword,
        decoration: InputDecoration(
          labelText: '客户端专用密码',
          hintText: '请输入网页邮箱生成的客户端专用密码',
          border: const OutlineInputBorder(),
          suffixIcon: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextButton(
                key: const ValueKey('mail-setup-paste'),
                onPressed: _submitting ? null : _pastePassword,
                child: const Text('粘贴'),
              ),
              IconButton(
                tooltip: _obscurePassword ? '显示密码' : '隐藏密码',
                onPressed: () =>
                    setState(() => _obscurePassword = !_obscurePassword),
                icon: Icon(
                  _obscurePassword
                      ? Icons.visibility_outlined
                      : Icons.visibility_off_outlined,
                ),
              ),
            ],
          ),
        ),
      ),
      if (_errorMessage case final error?) ...[
        const SizedBox(height: 10),
        Text(
          error,
          style: theme.textTheme.bodySmall?.copyWith(color: colors.error),
        ),
      ],
      const SizedBox(height: 14),
      FilledButton.icon(
        key: const ValueKey('mail-setup-submit'),
        onPressed: _submitting ? null : _submitManual,
        icon: _submitting
            ? LoadingGlyph(dimension: 16, color: colors.onPrimary)
            : const Icon(Icons.check_rounded, size: 18),
        label: Text(_submitting ? '正在验证并绑定…' : '验证并绑定'),
      ),
    ],
  );

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final webViewAvailable = UbaaHostMedia.of(context).webView.isAvailable;
    return ListView(
      key: const ValueKey('mail-setup-page'),
      padding: UbaaTheme.pageInsets(context, top: 12),
      children: [
        if (widget.notice case final notice?)
          Container(
            margin: const EdgeInsets.only(bottom: 12),
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: colors.secondaryContainer,
              borderRadius: BorderRadius.circular(UbaaTheme.controlRadius),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(
                  Icons.info_outline,
                  size: 18,
                  color: colors.onSecondaryContainer,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    notice,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: colors.onSecondaryContainer,
                    ),
                  ),
                ),
              ],
            ),
          ),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(Icons.mail_outline, color: colors.primary),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        '绑定北航校园邮箱',
                        style: theme.textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Text(
                  '为保护账号安全，校园邮箱仅使用「客户端专用密码」直连北航邮箱服务器，App 不保存你的邮箱主密码，且与学校统一认证会话严格隔离。',
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: colors.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 14),
                if (webViewAvailable) ...[
                  TextField(
                    key: const ValueKey('mail-setup-prefill-email'),
                    controller: _email,
                    enabled: !_submitting,
                    keyboardType: TextInputType.emailAddress,
                    decoration: const InputDecoration(
                      labelText: '北航邮箱地址',
                      hintText: '北航学号或邮箱别名，可省略 @buaa.edu.cn',
                      border: OutlineInputBorder(),
                    ),
                  ),
                  const SizedBox(height: 12),
                  FilledButton.icon(
                    key: const ValueKey('mail-setup-webview-btn'),
                    onPressed: _submitting ? null : _openWebViewGuide,
                    icon: const Icon(Icons.vpn_key_outlined, size: 18),
                    label: const Text('网页登录一键生成 UBAA 专用密码'),
                  ),
                ] else ...[
                  Text(
                    '3 步获取客户端专用密码',
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    '1. 点击下方按钮在浏览器打开 mail.buaa.edu.cn 并完成登录与二次验证；\n'
                    '2. 进入「设置 → 账号安全 → 客户端专用密码」（北航邮箱最多同时保留 6 个专用密码）；\n'
                    '3. 新建一条专用密码并复制，回到本页一键粘贴并绑定。',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: colors.onSurfaceVariant,
                      height: 1.5,
                    ),
                  ),
                  const SizedBox(height: 12),
                  OutlinedButton.icon(
                    key: const ValueKey('mail-setup-open-browser'),
                    onPressed: () =>
                        widget.access.openExternalUrl(_mailWebmailUri),
                    icon: const Icon(Icons.open_in_new, size: 18),
                    label: const Text('打开北航网页邮箱（mail.buaa.edu.cn）'),
                  ),
                ],
              ],
            ),
          ),
        ),
        const SizedBox(height: 12),
        if (webViewAvailable)
          Card(
            child: ExpansionTile(
              key: const ValueKey('mail-setup-manual-toggle'),
              initiallyExpanded: _manualExpanded,
              onExpansionChanged: (v) => setState(() => _manualExpanded = v),
              title: const Text('已有专用密码？直接手动输入'),
              childrenPadding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
              children: [_buildManualForm(theme, colors)],
            ),
          )
        else
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: _buildManualForm(theme, colors),
            ),
          ),
      ],
    );
  }
}
