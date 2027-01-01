import 'dart:async';

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:ubaa_app/domain.dart';

import '../../app/navigation/shell_utility.dart' show UtilityLaunchRequest;
import '../../common/state_panel.dart';
import '../../shared/feedback.dart' show UbaaFeedback;
import '../../shared/loading.dart' show LoadingPlaceholder;
import 'access.dart';
import 'format.dart';
import 'inbox_page.dart';
import 'setup_page.dart';

/// 校园邮箱主入口视图：自动恢复本机安全存储的专用密码，在绑定引导页与收件箱页之间无缝切换。
class MailFeatureView extends StatefulWidget {
  const MailFeatureView({
    super.key,
    required this.access,
    this.scopeKey,
    this.connecting = false,
    this.launchRequest,
  });

  final MailAccess? access;
  final Object? scopeKey;
  final bool connecting;
  final ValueListenable<UtilityLaunchRequest?>? launchRequest;

  @override
  State<MailFeatureView> createState() => _MailFeatureViewState();
}

class _MailFeatureViewState extends State<MailFeatureView> {
  MailBindingStatus? _binding;
  bool _loading = true;
  bool _unbinding = false;
  bool _forceSetup = false;
  String? _setupNotice;
  int _revision = 0;

  @override
  void initState() {
    super.initState();
    unawaited(_restoreAndResolve());
  }

  @override
  void didUpdateWidget(covariant MailFeatureView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.scopeKey != widget.scopeKey ||
        !identical(oldWidget.access, widget.access)) {
      _revision++;
      _binding = null;
      _forceSetup = false;
      _setupNotice = null;
      unawaited(_restoreAndResolve());
    }
  }

  @override
  void dispose() {
    _revision++;
    super.dispose();
  }

  Future<void> _restoreAndResolve() async {
    final access = widget.access;
    if (access == null) {
      if (mounted) setState(() => _loading = false);
      return;
    }
    final rev = ++_revision;
    setState(() => _loading = true);
    try {
      final status = await access.ensureRestored();
      if (!mounted || rev != _revision) return;
      setState(() {
        _binding = status;
        _loading = false;
      });
    } on Object {
      if (!mounted || rev != _revision) return;
      setState(() {
        _binding = const MailBindingStatus(
          aliases: [],
          bound: false,
          bindingEpoch: 0,
        );
        _loading = false;
      });
    }
  }

  Future<void> _handleUnbind() async {
    final access = widget.access;
    if (access == null || _unbinding) return;
    _unbinding = true;
    try {
      await access.unbind();
      if (!mounted) return;
      setState(() {
        _binding = const MailBindingStatus(
          aliases: [],
          bound: false,
          bindingEpoch: 0,
        );
        _forceSetup = false;
        _setupNotice = '已解绑校园邮箱';
      });
    } on Object catch (error) {
      if (!mounted) return;
      final issue = mailUiError(error, '解绑校园邮箱失败，无法清除本机保存的专用密码，请稍后重试');
      UbaaFeedback.showError(context, issue.message, issue);
    } finally {
      _unbinding = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final access = widget.access;
    if (access == null) {
      return const UiStatePanel(icon: Icons.mail_outline, title: '此版本暂不支持校园邮箱');
    }
    if (_loading) return const LoadingPlaceholder();
    final binding = _binding;
    if (binding == null || !binding.bound || _forceSetup) {
      return MailSetupPage(
        access: access,
        notice: _setupNotice,
        onBound: (status) => setState(() {
          _binding = status;
          _forceSetup = false;
          _setupNotice = null;
        }),
      );
    }
    return MailInboxPage(
      access: access,
      binding: binding,
      connecting: widget.connecting,
      launchRequest: widget.launchRequest,
      onBindingUpdated: (status) => setState(() => _binding = status),
      onRebind: () => setState(() {
        _forceSetup = true;
        _setupNotice = null;
      }),
      onUnbind: () => unawaited(_handleUnbind()),
    );
  }
}
