part of 'chat.dart';

extension on _AiChatPageState {
  Future<AiModelProfile?> _upgrade(AiModelProfile profile) async {
    final service = widget.service;
    final route = ModalRoute.of(context);
    bool current() =>
        mounted &&
        identical(service, widget.service) &&
        route?.isCurrent == true &&
        _profile == profile;
    if (!current()) return null;
    final agreed = await confirmAiAccess(
      context,
      generation: _scope,
      draft: profile,
    );
    if (!agreed || !current()) return null;
    _setLoading(true);
    try {
      final saved = (await service.profiles()).firstOrNull;
      if (!current()) return null;
      if (saved == null || !saved.matchesTask(profile)) {
        throw const AiException('模型服务已变更，请重新选择');
      }
      final upgraded = saved.copyWith(consentConfirmed: true);
      await service.save(upgraded, null);
      if (!current()) return null;
      _profile = upgraded;
      _profiles = [upgraded, ..._profiles.skip(1)];
      return upgraded;
    } on AiException catch (error) {
      if (mounted && current()) {
        UbaaFeedback.showError(_feedbackContext, error.message, error);
      }
      return null;
    } finally {
      if (mounted && identical(service, widget.service)) {
        _setLoading(false);
      }
    }
  }

  Future<T?> _open<T>(Widget page) {
    _prepareOpen();
    return Navigator.of(context).push<T>(
      MaterialPageRoute(
        builder: (_) => UiScopeBoundary(generation: _scope, child: page),
      ),
    );
  }

  Future<void> _leaveFor(AssistantLink link) async {
    final service = widget.service;
    final route = ModalRoute.of(context);
    bool current() =>
        !_busy &&
        identical(service, widget.service) &&
        route?.isCurrent == true;
    if (_input.text.isNotEmpty &&
        !await uiConfirmIrreversible(
          context,
          generation: _scope,
          title: '离开助手？',
          message: '打开「${link.label}」后，未发送的草稿不会保留。',
          action: '离开',
        )) {
      return;
    }
    if (mounted && current()) {
      Navigator.pop(context, link);
    }
  }

  Future<void> _setup() async {
    final service = widget.service;
    final ready = await _open<bool>(AiSetupPage(service: service));
    if (mounted && ready == true && identical(service, widget.service)) {
      await _loadProfiles();
    }
  }

  Widget _more() {
    final service = widget.service;
    final actions = <(String, IconData, VoidCallback)>[
      ('个人记忆', Icons.bookmarks_outlined, _memories),
      ('模型服务', Icons.tune_outlined, _settings),
    ];
    return PopupMenuButton<VoidCallback>(
      tooltip: '更多操作',
      enabled: !_loading && !_busy,
      onSelected: (action) {
        if (mounted &&
            !_busy &&
            service == widget.service &&
            ModalRoute.isCurrentOf(context) == true) {
          action();
        }
      },
      itemBuilder: (_) => [
        for (final (label, icon, action) in actions)
          PopupMenuItem(
            value: action,
            child: UiScopeBoundary(
              generation: _scope,
              child: Row(
                children: [Icon(icon), const SizedBox(width: 12), Text(label)],
              ),
            ),
          ),
      ],
    );
  }

  Widget _body() {
    if (_active != null) {
      return _conversation();
    }
    if (_loading) return const LoadingPlaceholder();
    if (_conversationId != null) {
      return _conversation();
    }
    if (_profileError case final message?) {
      return _statePanel(
        UiStatePanel(
          icon: Icons.error_outline,
          title: message,
          action: '重试',
          onAction: _loadProfiles,
          error: _profileUiError,
        ),
      );
    }
    if (_profile == null) {
      return _statePanel(
        UiStatePanel(
          icon: Icons.tune_outlined,
          title: '先添加一个模型服务',
          detail: '添加服务后即可提问。无需配置服务，也可以点右上角的历史图标查看和管理本机对话。',
          action: '设置模型服务',
          actionIcon: Icons.add,
          onAction: _setup,
        ),
      );
    }
    return _conversation();
  }

  Widget? _bottomBar() {
    if (_active case final turn?) {
      return _composer(_profile ?? turn.profile);
    }
    if (_loading) return null;
    if (_conversationId != null) {
      final profile = _profileError == null ? _profile : null;
      if (profile != null) return _composer(profile);
      if (_profileError case final message?) {
        return Padding(
          padding: const EdgeInsets.symmetric(vertical: 6),
          child: TextButton.icon(
            onPressed: _loadProfiles,
            icon: const Icon(Icons.refresh),
            label: Text('$message · 重试'),
          ),
        );
      }
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: TextButton.icon(
          onPressed: _settings,
          icon: const Icon(Icons.tune),
          label: const Text('设置模型服务后可继续提问'),
        ),
      );
    }
    if (_profileError != null || _profile == null) return null;
    return _composer(_profile!);
  }

  Widget _statePanel(Widget child) => Center(
    child: SingleChildScrollView(
      keyboardDismissBehavior: _dismissKeyboard,
      child: child,
    ),
  );

  Widget _conversation() => _turns.isEmpty && _restored.isEmpty
      ? const SizedBox.shrink()
      : _timeline();
}
