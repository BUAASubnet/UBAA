import 'dart:async';

import 'package:flutter/material.dart';
import 'package:ubaa_app/domain.dart';

import '../../app/app_service/privacy.dart' show PrivacyPolicyPage;
import '../../common/state_panel.dart';
import '../../shared/dialogs/confirmation.dart';
import '../../shared/dialogs/scope_boundary.dart';
import '../../shared/feedback.dart' show UbaaFeedback;
import '../../shared/layout/sub_page_scaffold.dart';
import '../../shared/loading.dart';
import '../../shared/sync_status.dart' show uiIsTouchPlatform;
import '../../theme.dart';
import '../../write_callbacks.dart' show YgdkPhotoPicker;
import '../mail/compose_page.dart' show MailComposePage;
import '../cloud_sync/scope.dart' show CloudSyncScope;
import '../../../services/cloud_sync.dart' show CloudSyncService;
import 'recording_link.dart';
import 'chat_business.dart';
import 'chat_composer.dart';
import 'chat_files.dart';
import 'chat_images.dart';
import 'chat_message.dart';
import 'chat_session.dart';
import 'chat_task.dart';
import 'chat_toolbar.dart';
import 'tool_steps.dart';
import 'consent.dart';
import 'assistant_shell.dart';
import 'host_actions.dart';
import 'history.dart';
import 'memories.dart';
import 'page_scope.dart';
import 'settings.dart';

part 'chat_actions.dart';
part 'chat_pages.dart';
part 'chat_timeline.dart';

class AiChatPage extends StatefulWidget {
  const AiChatPage({
    required this.service,
    this.pages,
    this.initialDraft = '',
    this.device,
    this.pickImage,
    this.pickFile,
    this.pickDownload,
    this.previewFile,
    this.scan,
    this.onTaskLogin,
    this.loadCgyyDefaults,
    this.saveCgyyDefaults,
    this.pickSportPhoto,
    this.captureSportPhoto,
    super.key,
  });
  final String initialDraft;
  final AiImagePicker? pickImage;
  final AiFilePicker? pickFile;
  final AiFileDownloadPicker? pickDownload;
  final AiFileDownloadPicker? previewFile;
  final AiBusinessScan? scan;
  final void Function(BuildContext, AiTaskAuthentication)? onTaskLogin;
  final Future<CgyyReservationDefaults?> Function()? loadCgyyDefaults;
  final Future<void> Function(CgyyReservationDefaults)? saveCgyyDefaults;
  final YgdkPhotoPicker? pickSportPhoto;
  final YgdkPhotoPicker? captureSportPhoto;
  final AiService service;
  final AssistantPageScope? pages;
  final AssistantShell? Function()? device;

  @override
  State<AiChatPage> createState() => _AiChatPageState();
}

class _AiChatPageState extends State<AiChatPage> implements AssistantChatHost {
  final _input = TextEditingController();
  final _feedbackKey = GlobalKey();
  BuildContext get _feedbackContext => _feedbackKey.currentContext ?? context;
  final _images = ChatImages();
  final _files = ChatFiles();
  final _scroll = ScrollController();
  final _scope = ValueNotifier(0);
  final _away = ValueNotifier(false);
  late AssistantChatSession _session;
  AssistantChatSession? _localSession;
  AiModelProfile? _profile;
  List<AiModelProfile> _profiles = const [];
  String? _profileError;
  UiError? _profileUiError;
  bool _loading = true;
  CloudSyncService? _cloudSync;

  List<AiChatTurn> get _turns => _session.turns;
  AiChatTurn? get _active => _session.active;
  bool get _replacing => _session.replacing;
  bool get _busy => _session.busy;
  bool get _blockExit => _session.blockExit;
  ValueNotifier<int> get _chunks => _session.chunks;
  String? get _conversationId => _session.conversationId;
  String? get _title => _session.title;
  AiPreview? get _preview => _session.preview;
  int get _sessionKey => _session.sessionKey;
  Map<int, int> get _indices => _session.indices;
  List<AiMessage> get _restored => _session.restored;

  @override
  bool get hasDevice => widget.device != null;

  void _onSessionChanged() {
    if (mounted) setState(() {});
  }

  void _syncDraft() {
    _session.draft = _input.text;
  }

  @override
  void initState() {
    super.initState();
    _session =
        widget.pages?.session ??
        (_localSession = AssistantChatSession(widget.service));
    _session
      ..attach(this)
      ..addListener(_onSessionChanged);
    _input.text = widget.initialDraft.isNotEmpty
        ? widget.initialDraft
        : _session.draft;
    _input.addListener(_syncDraft);
    _loadProfiles(entering: true);
  }

  @override
  void didUpdateWidget(AiChatPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.pages, widget.pages)) {
      _session
        ..removeListener(_onSessionChanged)
        ..detach(this);
      _localSession?.dispose();
      _localSession = null;
      _session =
          widget.pages?.session ??
          (_localSession = AssistantChatSession(widget.service));
      _session
        ..attach(this)
        ..addListener(_onSessionChanged);
    }
    if (identical(oldWidget.service, widget.service)) return;
    _images.clear();
    _files.clearAndRelease();
    _scope.value++;
    if (widget.pages != null && identical(widget.pages, oldWidget.pages)) {
      _session.rebind(widget.service);
    } else {
      _session.replaceService(widget.service);
      _input.clear();
      _away.value = false;
      _profile = null;
      _profiles = const [];
    }
    _loadProfiles();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _cloudSync = CloudSyncScope.maybeOf(context);
  }

  @override
  void dispose() {
    unawaited(_cloudSync?.flushAiHistoryPush());
    _input.removeListener(_syncDraft);
    _session
      ..removeListener(_onSessionChanged)
      ..detach(this);
    _localSession?.dispose();
    _scope.value++;
    _scope.dispose();
    _input.dispose();
    _images.dispose();
    _files.dispose();
    _scroll.dispose();
    _away.dispose();
    super.dispose();
  }

  void _reset({String draft = ''}) {
    _images.clear();
    _files.clearAndRelease();
    _away.value = false;
    _session.reset(draft: draft);
    _input.text = draft;
  }

  void _setLoading(bool loading) => setState(() => _loading = loading);

  Future<void> _loadProfiles({bool entering = false}) async {
    final service = widget.service;
    setState(() {
      _loading = true;
      _profileError = null;
      _profileUiError = null;
    });
    try {
      final profiles = await service.profiles();
      if (!mounted || !identical(service, widget.service)) return;
      _profiles = profiles;
      final next = profiles.firstOrNull;
      _profile = next;
      if (entering && next != null && !next.consentConfirmed) {
        _setLoading(false);
        await _upgrade(next);
      }
    } on Object catch (error) {
      if (!mounted || !identical(service, widget.service)) return;
      if (error is UiError) {
        _profileUiError = error;
        _profileError = error.message;
      } else {
        _profileUiError = null;
        _profileError = error is AiException ? error.message : '无法读取模型服务';
      }
    } finally {
      if (mounted && identical(service, widget.service)) {
        _setLoading(false);
      }
    }
  }

  void _prepareOpen() {
    FocusScope.of(context).unfocus();
    _stop();
    setState(() {});
  }

  Future<void> _settings() async {
    final chatRoute = ModalRoute.of(context);
    final openedWith = widget.service;
    Widget settings(AiService service) => AiSettingsPage(service: service);
    final pages = widget.pages;
    if (pages == null) {
      await _open<void>(settings(widget.service));
    } else {
      _prepareOpen();
      await Navigator.of(
        context,
      ).push<void>(MaterialPageRoute(builder: (_) => pages.page(settings)));
    }
    if (mounted &&
        chatRoute?.isCurrent == true &&
        (pages == null
            ? identical(openedWith, widget.service)
            : identical(pages, widget.pages))) {
      await _loadProfiles();
    }
  }

  Future<void> _memories() async {
    final pages = widget.pages;
    if (pages == null) {
      await _open<void>(
        AiMemoriesPage(service: widget.service.memories, generation: _scope),
      );
      return;
    }
    _prepareOpen();
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => pages.page(
          (service) => AiMemoriesPage(
            service: service.memories,
            generation: pages.lifetime,
          ),
        ),
      ),
    );
  }

  Future<void> _history() async {
    final service = widget.service;
    final route = ModalRoute.of(context);
    final result = await _open<AiHistorySelection>(
      AiHistoryPage(
        generation: _scope,
        service: service,
        services: {for (final profile in _profiles) profile.id: profile.name},
        currentId: _conversationId,
        onCurrentChanged: (item) {
          if (!mounted || !identical(service, widget.service)) return;
          if (item == null) {
            _reset();
          } else {
            _session.applyHistoryUpdate(item);
          }
        },
      ),
    );
    if (!mounted ||
        result == null ||
        route?.isCurrent != true ||
        !identical(service, widget.service)) {
      return;
    }
    _images.clear();
    _files.clearAndRelease();
    _input.clear();
    _away.value = false;
    _session.restoreHistory(result.conversation, result.preview);
  }

  @override
  AiBusinessInteraction? buildBusinessInteraction(
    AiChatTurn turn,
    AiService service,
  ) {
    if (!mounted ||
        _active != turn ||
        !identical(widget.service, service) ||
        ModalRoute.isCurrentOf(context) != true) {
      return null;
    }
    bool active() =>
        mounted && _active == turn && identical(widget.service, service);
    return businessInteraction(
      context,
      _scope,
      active,
      scan: widget.scan,
      loadCgyyDefaults: widget.loadCgyyDefaults,
      saveCgyyDefaults: widget.saveCgyyDefaults,
      pickSportPhoto: widget.pickSportPhoto,
      captureSportPhoto: widget.captureSportPhoto,
    );
  }

  @override
  AssistantHostActions? buildHostActions(
    AiChatTurn turn,
    AiService service,
    bool Function() active,
    AiEventSink event,
  ) {
    if (!mounted ||
        !identical(widget.service, service) ||
        ModalRoute.isCurrentOf(context) != true) {
      return null;
    }
    final route = ModalRoute.of(context);
    return _hostActions(
      turn,
      service,
      () => mounted && active() && route?.isCurrent == true,
      event,
    );
  }

  @override
  void onTurnNavigation(AiChatTurn turn, VoidCallback destination) {
    if (!mounted) return;
    unawaited(
      _finishNavigation(
        context,
        widget.service,
        turn.profile,
        () => mounted && _active == null && _turns.lastOrNull == turn,
        destination,
      ),
    );
  }

  @override
  void onSupersedeFailed() {
    if (!mounted) return;
    UbaaFeedback.showError(_feedbackContext, '未能停止上一轮，请先核对状态。', null);
  }

  Future<void> _askAgain(String prompt) async {
    final service = widget.service;
    if (_input.text.isNotEmpty &&
        _input.text != prompt &&
        !await uiConfirmIrreversible(
          context,
          generation: _scope,
          title: '替换当前草稿？',
          message: '仅把原问题放入输入框，不会自动发送。',
          action: '替换',
        )) {
      return;
    }
    if (!mounted ||
        widget.service != service ||
        _active != null ||
        ModalRoute.isCurrentOf(context) != true) {
      return;
    }
    setState(() {
      _input.value = TextEditingValue(
        text: prompt,
        selection: TextSelection.collapsed(offset: prompt.length),
      );
    });
  }

  Widget _prompt(
    String text, {
    List<AiImageAttachment> images = const [],
    List<String> files = const [],
  }) => AiChatPrompt(
    text,
    images: images,
    files: files,
    onAskAgain:
        !_busy && _profile != null && _profileError == null && text.isNotEmpty
        ? () => _askAgain(text)
        : null,
  );

  bool _consume(AiChatTurn turn, AiTaskEvent step, VoidCallback respond) {
    if (!mounted || ModalRoute.isCurrentOf(context) != true) return false;
    return _session.consumePending(turn, step, respond);
  }

  void _login(AiChatTurn turn, AiTaskAuthentication event) {
    final task = turn.task!;
    task.login = event;
    task.phase = AiTaskPhase.authentication;
    widget.onTaskLogin!(context, event);
  }

  Future<void> _send(AiModelProfile profile) async {
    final prompt = _input.text.trim();
    final route = ModalRoute.of(context);
    final images = _images.items;
    final files = _files.items;
    if (_replacing ||
        _loading ||
        _images.picking ||
        _files.picking ||
        (prompt.isEmpty && images.isEmpty && files.isEmpty) ||
        (images.isNotEmpty && profile.probe?.vision == AiSupport.unsupported) ||
        route?.isCurrent != true ||
        _profile != profile ||
        (_active != null && _active?.task?.pending == null)) {
      return;
    }
    final activeTurn = _active;
    if (activeTurn != null) {
      final pending = activeTurn.task?.pending;
      if (pending is AiTaskQuestion &&
          images.isEmpty &&
          files.isEmpty &&
          prompt.isNotEmpty &&
          (pending.allowCustom || pending.options.contains(prompt))) {
        if (uiIsTouchPlatform(context)) FocusScope.of(context).unfocus();
        _input.clear();
        _toBottom();
        _consume(activeTurn, pending, () => pending.respond(prompt));
        return;
      }
      final service = widget.service;
      if (!await _session.supersedeActive()) return;
      if (!mounted ||
          !identical(service, widget.service) ||
          route?.isCurrent != true ||
          _input.text.trim() != prompt) {
        return;
      }
    }
    if (!profile.consentConfirmed) {
      final upgraded = await _upgrade(profile);
      if (!mounted || upgraded == null) return;
      profile = upgraded;
    }
    if (uiIsTouchPlatform(context)) FocusScope.of(context).unfocus();
    if (!identical(images, _images.items) || !identical(files, _files.items)) {
      return;
    }
    _input.clear();
    if (images.isNotEmpty) _images.clear();
    final attachedFiles = files.isNotEmpty
        ? _files.take()
        : const <BhpanLocalFile>[];
    _toBottom();
    await _session.startTurn(
      profile,
      prompt,
      images,
      files: attachedFiles,
      webSearch: profile.supportsWebSearch,
      hasTaskLogin: widget.onTaskLogin != null,
    );
  }

  Future<void> _stop() => _session.stop();

  void _showExitBlockedHint() {
    if (!mounted) return;
    final message = _active?.task?.inFlight == true
        ? '正在提交操作，请稍候'
        : '请先处理当前确认步骤';
    UbaaFeedback.show(_feedbackContext, message);
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !_blockExit,
    onPopInvokedWithResult: (didPop, _) {
      if (!didPop && _blockExit) _showExitBlockedHint();
    },
    child: _page(),
  );

  void _toBottom() {
    if (_scroll.hasClients) {
      _scroll.animateTo(
        0,
        duration: const Duration(milliseconds: 220),
        curve: Curves.easeOut,
      );
    }
  }

  void _newChat() => setState(_reset);

  Widget _page() {
    final touch = uiIsTouchPlatform(context);
    final width = MediaQuery.sizeOf(context).width;
    final wide = width >= 600;
    final hasLeading = ModalRoute.of(context)?.impliesAppBarDismissal ?? false;
    final bar = AppBar(
      toolbarHeight: UbaaTheme.appBarHeight(wide),
      title: AiChatTitle(_title ?? 'UBAA 助手'),
      centerTitle: false,
      titleSpacing: hasLeading ? 4 : UbaaTheme.pagePadding(width),
      actions: [
        if (!_loading) ...[
          IconButton(
            tooltip: '新会话',
            icon: const Icon(Icons.add_comment_outlined),
            onPressed: _busy ? null : _newChat,
          ),
          IconButton(
            tooltip: '历史对话',
            icon: const Icon(Icons.history),
            onPressed: _busy ? null : _history,
          ),
        ],
        _more(),
      ],
    );
    final bottomBar = _bottomBar();
    return GestureDetector(
      excludeFromSemantics: true,
      onTap: touch ? () => FocusScope.of(context).unfocus() : null,
      child: UiSubPageScaffold(
        appBar: bar,
        maxWidth: UbaaTheme.narrowPageMaxWidth,
        safeBottom: bottomBar == null,
        topFeedbackHost: true,
        body: Builder(key: _feedbackKey, builder: (_) => _body()),
        bottomNavigationBar: bottomBar == null
            ? null
            : AnimatedPadding(
                duration: const Duration(milliseconds: 80),
                curve: Curves.easeOut,
                padding: EdgeInsets.only(
                  bottom: MediaQuery.viewInsetsOf(context).bottom,
                ),
                child: SafeArea(
                  top: false,
                  child: Center(
                    heightFactor: 1,
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(
                        maxWidth: UbaaTheme.narrowPageMaxWidth,
                      ),
                      child: bottomBar,
                    ),
                  ),
                ),
              ),
      ),
    );
  }

  ScrollViewKeyboardDismissBehavior? get _dismissKeyboard =>
      uiIsTouchPlatform(context)
      ? ScrollViewKeyboardDismissBehavior.onDrag
      : null;

  Widget _composer(AiModelProfile profile) => AiChatComposer(
    images: _images,
    files: _files,
    pickImage: widget.pickImage,
    pickFile: widget.pickFile,
    controller: _input,
    waiting: _active?.task?.pending != null,
    // 在 Scaffold 外读取键盘高度，正文内的 MediaQuery 已扣除键盘区域。
    compact:
        MediaQuery.sizeOf(context).height -
            MediaQuery.viewInsetsOf(context).bottom <
        420,
    visionUnsupported: profile.probe?.vision == AiSupport.unsupported,
    onSend: () => _send(profile),
    onStop: _active == null ? null : _stop,
  );
}
