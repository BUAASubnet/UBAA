import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show Clipboard;
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/host.dart' show UbaaHostMedia;

import '../../common/tag.dart';
import '../../shared/feedback.dart' show UbaaFeedback, UbaaFeedbackKind;
import '../../shared/loading.dart' show LoadingGlyph;
import '../../theme.dart';
import '../cloud_sync/format.dart' show CloudSyncWeakBanner;
import '../cloud_sync/scope.dart' show CloudSyncScope;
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
  bool _prefilledDefaultEmail = false;
  bool _obscurePassword = true;
  bool _manualExpanded = false;
  bool _submitting = false;
  String? _errorMessage;

  @override
  void initState() {
    super.initState();
    final initial = widget.access.defaultEmail ?? '';
    _prefilledDefaultEmail = initial.isNotEmpty;
    _email = TextEditingController(text: initial);
  }

  @override
  void didUpdateWidget(covariant MailSetupPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.access, widget.access)) {
      _prefilledDefaultEmail = false;
    }
    if (!_prefilledDefaultEmail && _email.text.trim().isEmpty) {
      final resolved = widget.access.defaultEmail;
      if (resolved != null && resolved.isNotEmpty) {
        _prefilledDefaultEmail = true;
        _email.text = resolved;
      }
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
        textInputAction: TextInputAction.next,
        decoration: const InputDecoration(
          labelText: '北航邮箱地址',
          hintText: '学号或别名，可省略 @buaa.edu.cn',
          prefixIcon: Icon(Icons.alternate_email_rounded, size: 19),
        ),
      ),
      const SizedBox(height: 12),
      TextField(
        key: const ValueKey('mail-setup-password'),
        controller: _password,
        enabled: !_submitting,
        obscureText: _obscurePassword,
        textInputAction: TextInputAction.done,
        onSubmitted: (_) => _submitManual(),
        decoration: InputDecoration(
          labelText: '客户端专用密码',
          hintText: '粘贴网页邮箱生成的专用密码',
          prefixIcon: const Icon(Icons.vpn_key_outlined, size: 19),
          suffixIcon: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextButton(
                key: const ValueKey('mail-setup-paste'),
                style: TextButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  minimumSize: const Size(0, 34),
                ),
                onPressed: _submitting ? null : _pastePassword,
                child: const Text('粘贴'),
              ),
              IconButton(
                tooltip: _obscurePassword ? '显示密码' : '隐藏密码',
                visualDensity: VisualDensity.compact,
                onPressed: () =>
                    setState(() => _obscurePassword = !_obscurePassword),
                icon: Icon(
                  _obscurePassword
                      ? Icons.visibility_outlined
                      : Icons.visibility_off_outlined,
                  size: 20,
                ),
              ),
              const SizedBox(width: 4),
            ],
          ),
        ),
      ),
      if (_errorMessage case final error?) ...[
        const SizedBox(height: 10),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.only(top: 1),
              child: Icon(
                Icons.error_outline_rounded,
                size: 16,
                color: colors.error,
              ),
            ),
            const SizedBox(width: 6),
            Expanded(
              child: Text(
                error,
                style: theme.textTheme.bodySmall?.copyWith(color: colors.error),
              ),
            ),
          ],
        ),
      ],
      const SizedBox(height: 16),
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

    return Align(
      alignment: Alignment.topCenter,
      child: SingleChildScrollView(
        key: const ValueKey('mail-setup-page'),
        padding: UbaaTheme.pageInsets(context, top: 12, bottom: 24),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 540),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (widget.notice case final notice?)
                Container(
                  margin: const EdgeInsets.only(bottom: 12),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 10,
                  ),
                  decoration: BoxDecoration(
                    color: colors.secondaryContainer.withValues(alpha: 0.75),
                    borderRadius: BorderRadius.circular(
                      UbaaTheme.controlRadius,
                    ),
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Icon(
                        Icons.info_outline_rounded,
                        size: 18,
                        color: colors.onSecondaryContainer,
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          notice,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: colors.onSecondaryContainer,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              if (CloudSyncScope.maybeOf(context) case final cloudSync?)
                ValueListenableBuilder<CloudSyncSnapshot>(
                  valueListenable: cloudSync,
                  builder: (context, snapshot, _) {
                    final needsUnlock =
                        snapshot.masterEnabled &&
                        !snapshot.vaultUnlocked &&
                        (snapshot.vaultIdentity != null ||
                            (snapshot
                                    .domains[SyncDomain.secretsVault]
                                    ?.enabled ??
                                false));
                    if (snapshot.masterEnabled && !needsUnlock) {
                      return const SizedBox.shrink();
                    }
                    return Padding(
                      padding: const EdgeInsets.only(bottom: 12),
                      child: CloudSyncWeakBanner(
                        key: const ValueKey('mail-setup-cloud-sync-banner'),
                        icon: needsUnlock
                            ? Icons.lock_outline
                            : Icons.cloud_sync_outlined,
                        warning: needsUnlock,
                        message: needsUnlock
                            ? '检测到已同步的邮箱配置'
                            : '北航邮箱最多支持 6 个客户端专用密码，也可开启云端同步加密漫游',
                        actionLabel: needsUnlock ? '去解锁恢复' : '开启同步',
                        onTap: () => CloudSyncScope.openPage(
                          context,
                          service: cloudSync,
                        ),
                      ),
                    );
                  },
                ),
              // 顶部紧凑引导头
              Padding(
                padding: const EdgeInsets.fromLTRB(4, 2, 4, 14),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Container(
                          width: 44,
                          height: 44,
                          decoration: BoxDecoration(
                            color: colors.primaryContainer,
                            borderRadius: BorderRadius.circular(13),
                          ),
                          child: Icon(
                            Icons.mark_email_read_outlined,
                            size: 24,
                            color: colors.primary,
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                '绑定北航校园邮箱',
                                style: theme.textTheme.titleMedium?.copyWith(
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                '使用客户端专用密码直连，不保存邮箱主密码',
                                style: theme.textTheme.bodySmall?.copyWith(
                                  color: colors.onSurfaceVariant,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    const Wrap(
                      spacing: 8,
                      runSpacing: 6,
                      children: [
                        UiTag(
                          '不存邮箱主密码',
                          tone: UiTagTone.primary,
                          icon: Icons.shield_outlined,
                        ),
                        UiTag(
                          '与统一认证会话隔离',
                          tone: UiTagTone.neutral,
                          icon: Icons.lock_outline_rounded,
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              if (webViewAvailable) ...[
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(18),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Row(
                          children: [
                            Text(
                              '推荐方式',
                              style: theme.textTheme.titleSmall?.copyWith(
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            const SizedBox(width: 8),
                            const UiTag('自动生成', tone: UiTagTone.primary),
                          ],
                        ),
                        const SizedBox(height: 6),
                        Text(
                          '在内嵌网页登录北航邮箱后，一键自动创建并绑定 UBAA 专用密码，退出即清空网页会话。',
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: colors.onSurfaceVariant,
                            height: 1.45,
                          ),
                        ),
                        const SizedBox(height: 14),
                        TextField(
                          key: const ValueKey('mail-setup-prefill-email'),
                          controller: _email,
                          enabled: !_submitting,
                          keyboardType: TextInputType.emailAddress,
                          decoration: const InputDecoration(
                            labelText: '北航邮箱地址',
                            hintText: '学号或别名，可省略 @buaa.edu.cn',
                            prefixIcon: Icon(
                              Icons.alternate_email_rounded,
                              size: 19,
                            ),
                          ),
                        ),
                        const SizedBox(height: 14),
                        FilledButton.icon(
                          key: const ValueKey('mail-setup-webview-btn'),
                          onPressed: _submitting ? null : _openWebViewGuide,
                          icon: const Icon(Icons.vpn_key_outlined, size: 18),
                          label: const Text('网页登录一键生成 UBAA 专用密码'),
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                Card(
                  child: Theme(
                    data: theme.copyWith(dividerColor: Colors.transparent),
                    child: ExpansionTile(
                      key: const ValueKey('mail-setup-manual-toggle'),
                      initiallyExpanded: _manualExpanded,
                      onExpansionChanged: (v) =>
                          setState(() => _manualExpanded = v),
                      tilePadding: const EdgeInsets.symmetric(
                        horizontal: 18,
                        vertical: 2,
                      ),
                      shape: const Border(),
                      collapsedShape: const Border(),
                      leading: Icon(
                        Icons.keyboard_outlined,
                        size: 20,
                        color: colors.onSurfaceVariant,
                      ),
                      title: Text(
                        '已有专用密码？直接手动输入',
                        style: theme.textTheme.titleSmall?.copyWith(
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                      childrenPadding: const EdgeInsets.fromLTRB(18, 4, 18, 18),
                      children: [_buildManualForm(theme, colors)],
                    ),
                  ),
                ),
              ] else ...[
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(18),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Text(
                          '3 步获取客户端专用密码',
                          style: theme.textTheme.titleSmall?.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: 12),
                        const _SetupStepRow(
                          step: 1,
                          text: '在浏览器打开 mail.buaa.edu.cn 并完成登录与二次验证',
                        ),
                        const SizedBox(height: 10),
                        const _SetupStepRow(
                          step: 2,
                          text: '进入「设置 → 账号安全 → 客户端专用密码」（北航邮箱最多同时保留 6 个专用密码）',
                        ),
                        const SizedBox(height: 10),
                        const _SetupStepRow(
                          step: 3,
                          text: '新建一条专用密码并复制，回到下方一键粘贴并绑定',
                        ),
                        const SizedBox(height: 14),
                        OutlinedButton.icon(
                          key: const ValueKey('mail-setup-open-browser'),
                          onPressed: () =>
                              widget.access.openExternalUrl(_mailWebmailUri),
                          icon: const Icon(Icons.open_in_new_rounded, size: 18),
                          label: const Text('打开北航网页邮箱（mail.buaa.edu.cn）'),
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(18),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Text(
                          '填写邮箱与专用密码',
                          style: theme.textTheme.titleSmall?.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: 14),
                        _buildManualForm(theme, colors),
                      ],
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _SetupStepRow extends StatelessWidget {
  const _SetupStepRow({required this.step, required this.text});

  final int step;
  final String text;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          width: 22,
          height: 22,
          margin: const EdgeInsets.only(top: 1),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: colors.primaryContainer,
          ),
          child: Text(
            '$step',
            style: theme.textTheme.labelSmall?.copyWith(
              color: colors.onPrimaryContainer,
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Text(
            text,
            style: theme.textTheme.bodySmall?.copyWith(
              color: colors.onSurfaceVariant,
              height: 1.5,
            ),
          ),
        ),
      ],
    );
  }
}
