import 'dart:async';
import 'package:ubaa_app/platform.dart' show LocalAccount;
import 'package:flutter/material.dart';
import 'package:ubaa_app/domain.dart';
import 'app_service/privacy.dart'
    show uiShowPrivacyAgreement, uiShowPrivacyPolicy;
import '../theme.dart' show UbaaTheme;
import '../shared/feedback.dart' show UbaaFeedback, UbaaFeedbackKind;
import '../shared/loading.dart' show LoadingGlyph;
import '../shared/layout/rail_identity.dart' show UiAppIcon;
import '../common/app_links.dart' show uiShowAppLinkFailure;
import '../common/error_card.dart'
    show
        FriendlyErrorCard,
        UiDiagnosticsScope,
        uiDiagnosticsGuidance,
        uiShowDiagnosticsDialog;

/// 登录表单。状态由应用协调器持有，组件本身不保存密码。
class UbaaLoginView extends StatefulWidget {
  const UbaaLoginView({
    this.accounts = const [],
    this.onSavedLogin,
    this.onRemove,
    this.resetAndroid,
    required this.username,
    required this.password,
    required this.error,
    required this.isLoading,
    required this.credentialPersistenceAvailable,
    required ValueChanged<String>? onUsernameChanged,
    required this.onPasswordChanged,
    required this.onSubmit,
    required this.privacyAccepted,
    required this.onAcceptPrivacy,
    this.onClearError,
    this.appServiceAvailable = false,
    this.onReadDiagnostics,
    this.onOpenAppLink,
    this.verification,
    super.key,
  }) : _onUsernameChanged = onUsernameChanged;

  final List<LocalAccount> accounts;
  final Future<bool> Function(LocalAccount)? onSavedLogin;
  final Future<void> Function(LocalAccount)? onRemove;
  final Future<void> Function()? resetAndroid;
  final String username;
  final String password;
  final UiError? error;
  final bool isLoading;
  final bool credentialPersistenceAvailable;
  final ValueChanged<String>? _onUsernameChanged;
  final ValueChanged<String> onPasswordChanged;
  final VoidCallback onSubmit;
  final VoidCallback? onClearError;
  final bool privacyAccepted;
  final Future<void> Function() onAcceptPrivacy;
  final bool appServiceAvailable;
  final String Function()? onReadDiagnostics;
  final Future<bool> Function(AppLink)? onOpenAppLink;
  final LoginVerificationState? verification;

  void onUsernameChanged(String value) => _onUsernameChanged?.call(value);

  @override
  State<UbaaLoginView> createState() => _UbaaLoginViewState();
}

class _UbaaLoginViewState extends State<UbaaLoginView> {
  late final TextEditingController _usernameController;
  late final TextEditingController _passwordController;
  bool _obscurePassword = true;
  bool _openingProject = false;
  bool _privacyChecked = false;
  bool _submittingPrivacy = false;

  bool _other = false;
  bool _busy = false;
  Future<void> _confirm([LocalAccount? account]) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(account == null ? '重置安全存储？' : '移除该账号？'),
        content: Text(
          account == null
              ? '所有已保存账号和密钥将被删除，本机加密数据将无法恢复。重置后即可直接重新登录。'
              : '将删除 ${account.username} 在本机的凭据、日程、缓存和助手数据。此操作无法撤销。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(account == null ? '重置' : '移除'),
          ),
        ],
      ),
    );
    if (!mounted || confirmed != true) return;
    setState(() => _busy = true);
    try {
      if (account == null) {
        final reset = widget.resetAndroid;
        if (reset == null) return;
        await reset();
        if (mounted) {
          UbaaFeedback.show(
            context,
            '安全存储已重置，现在可以重新登录。',
            kind: UbaaFeedbackKind.success,
          );
        }
      } else {
        final remove = widget.onRemove;
        if (remove == null) return;
        await remove(account);
      }
    } on Object catch (error) {
      if (mounted) UbaaFeedback.showError(context, '本机数据清理未完成，请重试。', error);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _submit([LocalAccount? account]) async {
    if (widget.isLoading || _submittingPrivacy) return;
    if (!widget.privacyAccepted) {
      setState(() => _submittingPrivacy = true);
      try {
        if (_privacyChecked) {
          await widget.onAcceptPrivacy();
        } else if (!await uiShowPrivacyAgreement(
          context,
          appServiceAvailable: widget.appServiceAvailable,
          onAgree: widget.onAcceptPrivacy,
        )) {
          return;
        }
        if (mounted) setState(() => _privacyChecked = true);
      } on Object catch (error) {
        if (mounted) {
          UbaaFeedback.showError(
            context,
            error is UiError ? error.message : '隐私政策同意未保存，请重试。',
            error,
          );
        }
        return;
      } finally {
        if (mounted) setState(() => _submittingPrivacy = false);
      }
    }
    if (!mounted) return;
    if (account == null) {
      widget.onSubmit();
      return;
    }
    setState(() => _busy = true);
    try {
      final savedLogin = widget.onSavedLogin;
      final used = savedLogin == null ? false : await savedLogin(account);
      if (!used && mounted) {
        widget.onUsernameChanged(account.username);
        widget.onPasswordChanged('');
        setState(() => _other = true);
      }
    } on Object catch (error) {
      if (mounted) UbaaFeedback.showError(context, '读取账号失败，请手动登录。', error);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  void initState() {
    super.initState();
    _usernameController = TextEditingController(text: widget.username);
    _passwordController = TextEditingController(text: widget.password);
  }

  @override
  void didUpdateWidget(covariant UbaaLoginView oldWidget) {
    super.didUpdateWidget(oldWidget);
    _syncController(_usernameController, widget.username);
    _syncController(_passwordController, widget.password);
    if (!_other &&
        widget.error?.code == UbaaErrorCode.invalidCredentials &&
        widget.error != oldWidget.error &&
        widget.username.isNotEmpty) {
      _other = true;
    }
  }

  void _syncController(TextEditingController controller, String newValue) {
    if (controller.text == newValue) return;
    controller.value = controller.value.copyWith(
      text: newValue,
      selection: TextSelection.collapsed(offset: newValue.length),
      composing: TextRange.empty,
    );
  }

  @override
  void dispose() {
    _usernameController.dispose();
    _passwordController.dispose();
    super.dispose();
  }

  Future<void> _openProject() async {
    if (widget.isLoading || _openingProject || widget.onOpenAppLink == null) {
      return;
    }
    setState(() => _openingProject = true);
    var opened = false;
    try {
      opened = await widget.onOpenAppLink!(AppLink.project);
    } on Object {
      opened = false;
    }
    if (!mounted) return;
    if (!opened && !widget.isLoading) {
      await uiShowAppLinkFailure(context, AppLink.project);
    }
    if (mounted) setState(() => _openingProject = false);
  }

  Widget _buildUsernameField() => TextField(
    controller: _usernameController,
    readOnly: widget._onUsernameChanged == null,
    enabled: !widget.isLoading,
    autofillHints: const <String>[AutofillHints.username],
    textInputAction: TextInputAction.next,
    decoration: const InputDecoration(labelText: '学号'),
    onChanged: widget._onUsernameChanged,
  );

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: SafeArea(
        child: Column(
          children: <Widget>[
            Expanded(
              child: Center(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.all(32),
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 440),
                    child: AutofillGroup(
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: <Widget>[
                          const Center(child: UiAppIcon(size: 72)),
                          const SizedBox(height: 16),
                          // 大字号下整体缩小，不把“UBAA 登录”拆成两行。
                          FittedBox(
                            fit: BoxFit.scaleDown,
                            child: Text(
                              'UBAA 登录',
                              maxLines: 1,
                              style: Theme.of(context).textTheme.headlineMedium,
                            ),
                          ),
                          const SizedBox(height: 32),
                          if (!widget.credentialPersistenceAvailable) ...[
                            Text(
                              widget.resetAndroid == null
                                  ? '安全存储暂不可用。本次登录仅在内存中保留，退出后不会保存账号和数据，也不会启用后台通知。'
                                  : 'Android 无法解密本机数据。可临时登录或重置。',
                              style: Theme.of(context).textTheme.bodySmall,
                            ),
                            if (widget.resetAndroid != null)
                              TextButton(
                                onPressed: _busy ? null : () => _confirm(),
                                child: const Text('重置安全存储'),
                              ),
                            const SizedBox(height: 16),
                          ],
                          if (widget.accounts.isNotEmpty && !_other) ...[
                            Text(
                              '已保存的账号',
                              style: Theme.of(context).textTheme.titleSmall,
                            ),
                            const SizedBox(height: 8),
                            for (final account in widget.accounts)
                              Card.filled(
                                clipBehavior: Clip.antiAlias,
                                margin: const EdgeInsets.only(bottom: 8),
                                child: ListTile(
                                  enabled: !widget.isLoading && !_busy,
                                  leading: const Icon(Icons.person_outline),
                                  title: Text(
                                    account.displayName.isEmpty
                                        ? account.username
                                        : account.displayName,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                  subtitle: account.displayName.isEmpty
                                      ? null
                                      : Text(account.username),
                                  onTap: () => _submit(account),
                                  trailing: IconButton(
                                    tooltip: '移除该账号',
                                    onPressed: widget.isLoading || _busy
                                        ? null
                                        : () => _confirm(account),
                                    icon: const Icon(Icons.delete_outline),
                                  ),
                                ),
                              ),
                            const SizedBox(height: 8),
                            OutlinedButton.icon(
                              onPressed: widget.isLoading || _busy
                                  ? null
                                  : () {
                                      widget.onUsernameChanged('');
                                      widget.onPasswordChanged('');
                                      widget.onClearError?.call();
                                      setState(() => _other = true);
                                    },
                              icon: const Icon(Icons.person_add_alt),
                              label: const Text('登录其他账号'),
                            ),
                          ] else ...[
                            _buildUsernameField(),
                            const SizedBox(height: 16),
                            TextField(
                              controller: _passwordController,
                              enabled: !widget.isLoading,
                              obscureText: _obscurePassword,
                              autofillHints: const <String>[
                                AutofillHints.password,
                              ],
                              textInputAction: TextInputAction.done,
                              decoration: InputDecoration(
                                labelText: '密码',
                                suffixIcon: IconButton(
                                  tooltip: _obscurePassword ? '显示密码' : '隐藏密码',
                                  onPressed: widget.isLoading
                                      ? null
                                      : () => setState(
                                          () => _obscurePassword =
                                              !_obscurePassword,
                                        ),
                                  icon: Icon(
                                    _obscurePassword
                                        ? Icons.visibility_outlined
                                        : Icons.visibility_off_outlined,
                                  ),
                                ),
                              ),
                              onChanged: widget.onPasswordChanged,
                              onSubmitted: (_) => _submitFromKeyboard(),
                            ),
                            if (widget.credentialPersistenceAvailable &&
                                widget._onUsernameChanged != null) ...[
                              const SizedBox(height: 12),
                              Text(
                                '密码将安全保存在本机，移除账号即可删除。',
                                style: Theme.of(context).textTheme.bodySmall
                                    ?.copyWith(
                                      color: Theme.of(
                                        context,
                                      ).colorScheme.onSurfaceVariant,
                                    ),
                              ),
                            ],
                            const SizedBox(height: 20),
                            SizedBox(
                              height: 48,
                              child: FilledButton(
                                onPressed: _canSubmit ? _submit : null,
                                child: widget.isLoading
                                    ? LoadingGlyph(
                                        color: Theme.of(
                                          context,
                                        ).colorScheme.onPrimary,
                                      )
                                    : const Text('登录'),
                              ),
                            ),
                            const SizedBox(height: 8),
                            if (widget.accounts.isNotEmpty)
                              TextButton(
                                onPressed: widget.isLoading
                                    ? null
                                    : () {
                                        widget.onUsernameChanged('');
                                        widget.onPasswordChanged('');
                                        widget.onClearError?.call();
                                        setState(() => _other = false);
                                      },
                                child: const Text('返回已保存的账号'),
                              ),
                          ],
                          _PrivacyAgreementRow(
                            accepted: widget.privacyAccepted,
                            checked: widget.privacyAccepted || _privacyChecked,
                            onChanged:
                                widget.privacyAccepted ||
                                    widget.isLoading ||
                                    _submittingPrivacy
                                ? null
                                : (value) =>
                                      setState(() => _privacyChecked = value),
                            onOpenPolicy: () => uiShowPrivacyPolicy(
                              context,
                              bundledPrivacyPolicy,
                            ),
                          ),
                          if (widget.error case final error?) ...<Widget>[
                            const SizedBox(height: 16),
                            FriendlyErrorCard(
                              error: error,
                              showLoginAction: false,
                              diagnosticsGuidance:
                                  widget.onReadDiagnostics == null
                                  ? uiDiagnosticsGuidance
                                  : '如需反馈，请点下方「诊断信息」查看最近的问题。',
                            ),
                            if (widget.onReadDiagnostics != null)
                              TextButton.icon(
                                onPressed: () => uiShowDiagnosticsDialog(
                                  context,
                                  widget.onReadDiagnostics!,
                                  summaryOnly:
                                      context
                                          .getInheritedWidgetOfExactType<
                                            UiDiagnosticsScope
                                          >()
                                          ?.issues
                                          ?.prepareFull ==
                                      null,
                                ),
                                icon: const Icon(Icons.bug_report_outlined),
                                label: const Text('诊断信息'),
                              ),
                          ],
                          const SizedBox(height: 32),
                          Text(
                            '本软件由学生开发者制作并维护，为第三方工具，与北京航空航天大学官方无任何利益关系',
                            style: Theme.of(context).textTheme.bodySmall
                                ?.copyWith(
                                  color: Theme.of(
                                    context,
                                  ).colorScheme.onSurfaceVariant,
                                ),
                            textAlign: TextAlign.center,
                          ),
                          const SizedBox(height: 8),
                          Semantics(
                            link: true,
                            child: InkWell(
                              borderRadius: BorderRadius.circular(
                                UbaaTheme.controlRadius,
                              ),
                              onTap:
                                  widget.isLoading ||
                                      _openingProject ||
                                      widget.onOpenAppLink == null
                                  ? null
                                  : _openProject,
                              child: Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 12,
                                  vertical: 8,
                                ),
                                child: Text(
                                  '开源项目: github.com/BUAASubnet/UBAA',
                                  style: Theme.of(context).textTheme.bodySmall
                                      ?.copyWith(
                                        color: Theme.of(
                                          context,
                                        ).colorScheme.primary,
                                      ),
                                  textAlign: TextAlign.center,
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// 键盘回车提交：按输入框当前内容判断，不等外层重建后的属性。
  void _submitFromKeyboard() {
    if (!widget.isLoading &&
        _usernameController.text.trim().isNotEmpty &&
        _passwordController.text.isNotEmpty &&
        (widget.verification == null || widget.verification!.canSubmit)) {
      unawaited(_submit());
    }
  }

  bool get _canSubmit =>
      !widget.isLoading &&
      !_submittingPrivacy &&
      widget.username.trim().isNotEmpty &&
      widget.password.isNotEmpty &&
      (widget.verification == null || widget.verification!.canSubmit);
}

class _PrivacyAgreementRow extends StatelessWidget {
  const _PrivacyAgreementRow({
    required this.accepted,
    required this.checked,
    required this.onChanged,
    required this.onOpenPolicy,
  });

  final bool accepted;
  final bool checked;
  final ValueChanged<bool>? onChanged;
  final VoidCallback onOpenPolicy;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final style = theme.textTheme.bodySmall?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
    );
    final policyLink = Semantics(
      link: true,
      child: InkWell(
        borderRadius: BorderRadius.circular(UbaaTheme.controlRadius),
        onTap: onOpenPolicy,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: Text(
            '《隐私政策》',
            style: style?.copyWith(color: theme.colorScheme.primary),
          ),
        ),
      ),
    );
    if (accepted) {
      return Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Flexible(child: Text('已阅读并同意', style: style)),
          policyLink,
        ],
      );
    }
    final toggle = onChanged == null ? null : () => onChanged!(!checked);
    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        SizedBox.square(
          dimension: 32,
          child: Checkbox(
            value: checked,
            onChanged: onChanged == null ? null : (v) => onChanged!(v ?? false),
            materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
            visualDensity: VisualDensity.compact,
            semanticLabel: '我已阅读并同意《隐私政策》',
          ),
        ),
        Flexible(
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: toggle,
            child: ExcludeSemantics(child: Text('我已阅读并同意', style: style)),
          ),
        ),
        policyLink,
      ],
    );
  }
}
