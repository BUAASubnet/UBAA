part of 'chat.dart';

extension on _AiChatPageState {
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
      if (profile != null && _canRecall)
        ('本轮参考记忆', Icons.bookmark_outline, () => _chooseMemory(profile)),
      ('新会话', Icons.add_comment_outlined, _newChat),
      ('模型服务', Icons.tune_outlined, _settings),
    ];
    return PopupMenuButton<VoidCallback>(
      tooltip: '更多操作',
      enabled: !_loading && _active == null,
      onSelected: (action) {
        if (mounted &&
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
}
