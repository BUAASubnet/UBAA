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
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(error.message)));
      }
      return null;
    } finally {
      if (mounted && identical(service, widget.service)) {
        _setLoading(false);
      }
    }
  }

  Widget _examples() => ValueListenableBuilder(
    valueListenable: _input,
    builder: (_, value, _) => value.text.isNotEmpty
        ? const SizedBox.shrink()
        : Wrap(
            spacing: 8,
            runSpacing: 4,
            alignment: WrapAlignment.center,
            children: [
              for (final example in ['下一场考试前会到期的书还有几本？', '查明天的课表和考试'])
                ActionChip(
                  label: Text(example),
                  onPressed: () {
                    _exampleDraft = example;
                    _input.value = TextEditingValue(
                      text: example,
                      selection: TextSelection.collapsed(
                        offset: example.length,
                      ),
                    );
                  },
                ),
            ],
          ),
  );

  Future<T?> _open<T>(Widget page) {
    _prepareOpen();
    return Navigator.of(context).push<T>(
      MaterialPageRoute(
        builder: (_) => UiScopeBoundary(generation: _scope, child: page),
      ),
    );
  }

  Future<void> _guide() async {
    final service = widget.service;
    final route = ModalRoute.of(context);
    bool current() =>
        identical(service, widget.service) && route?.isCurrent == true;
    final link = await _open<AssistantLink>(
      AssistantGuide(links: widget.links),
    );
    if (!mounted || link == null || !current()) return;
    await _leaveFor(link);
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
    if (mounted && current()) Navigator.pop(context, link);
  }

  Future<void> _setup() async {
    final service = widget.service;
    final ready = await _open<bool>(AiSetupPage(service: service));
    if (mounted && ready == true && identical(service, widget.service)) {
      await _loadProfiles();
    }
  }

  void _openFiles() => _open<void>(
    AiFilesPage(
      access: widget.files!,
      service: widget.service,
      profile: _profile!,
      scope: _scope,
    ),
  );

  Widget _more() {
    final service = widget.service;
    final profile = _profileError == null ? _profile : null;
    final actions = <(String, IconData, VoidCallback)>[
      if (widget.files != null && profile != null)
        ('文件办理', Icons.folder_outlined, _openFiles),
      ('校园资料与导航', Icons.explore_outlined, _guide),
      if (profile != null)
        ('从通知导入', Icons.event_note_outlined, () => _import(profile)),
      if (profile != null)
        ('工具能力', Icons.info_outline, () => _showTools(profile)),
      if (_narrow) ('新会话', Icons.add_comment_outlined, _newChat),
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
    if (_active case final turn?) {
      return _conversation(_profile ?? turn.profile);
    }
    if (_loading) return const Center(child: LoadingPlaceholder());
    if (_conversationId != null) {
      return _conversation(_profileError == null ? _profile : null);
    }
    if (_profileError case final message?) {
      return _notice(
        icon: Icons.error_outline,
        title: message,
        action: FilledButton.tonal(
          onPressed: _loadProfiles,
          child: const Text('重试'),
        ),
      );
    }
    final profile = _profile;
    if (profile == null) {
      return _notice(
        icon: Icons.tune_outlined,
        title: '先添加一个模型服务',
        description: '添加服务后即可提问。无需配置服务，也可以点右上角的历史图标查看和管理本机对话。',
        action: FilledButton.icon(
          onPressed: _setup,
          icon: const Icon(Icons.add),
          label: const Text('设置模型服务'),
        ),
      );
    }
    return _conversation(profile);
  }

  Widget _notice({
    required IconData icon,
    required String title,
    String? description,
    Widget? action,
  }) {
    final theme = Theme.of(context);
    return Center(
      child: SingleChildScrollView(
        keyboardDismissBehavior: _dismissKeyboard,
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 40, color: theme.colorScheme.primary),
            const SizedBox(height: 16),
            Text(
              title,
              style: theme.textTheme.titleLarge,
              textAlign: TextAlign.center,
            ),
            if (description != null) ...[
              const SizedBox(height: 8),
              Text(
                description,
                textAlign: TextAlign.center,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ],
            if (action != null) ...[const SizedBox(height: 20), action],
            if (_conversationId == null &&
                (_profile == null || _profileError != null))
              TextButton.icon(
                onPressed: _guide,
                icon: const Icon(Icons.explore_outlined),
                label: const Text('校园资料与导航'),
              ),
          ],
        ),
      ),
    );
  }

  Widget _conversation(AiModelProfile? profile) => Column(
    children: [
      AiChatToolbar(
        title: _title ?? '新会话',
        temporary: _temporary,
        busy: _busy,
        onToggleTemporary: profile == null ? null : _toggleTemporary,
      ),
      Expanded(
        child: _turns.isEmpty && _restored.isEmpty
            ? _notice(
                icon: _temporary
                    ? Icons.visibility_off_outlined
                    : Icons.auto_awesome_outlined,
                title: widget.initialDraft.isNotEmpty && _input.text.isNotEmpty
                    ? '可先修改问题再发送'
                    : '有什么想问的？',
                description: _temporary
                    ? '退出后清空对话，已办理的事项会保留。'
                    : '对话保存在本机。请勿输入密码、密钥或验证码。',
                action: profile == null ? null : _examples(),
              )
            : _timeline(),
      ),
      if (_active?.fileStep case final step?) Flexible(flex: 2, child: step),
      if (profile != null)
        _composer(profile)
      else if (_profileError case final message?)
        TextButton.icon(
          onPressed: _loadProfiles,
          icon: const Icon(Icons.refresh),
          label: Text('$message · 重试'),
        )
      else
        TextButton.icon(
          onPressed: _settings,
          icon: const Icon(Icons.tune),
          label: const Text('设置模型服务后可继续提问'),
        ),
    ],
  );
}
