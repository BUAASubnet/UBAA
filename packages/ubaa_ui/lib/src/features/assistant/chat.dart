import 'dart:async';

import 'package:flutter/material.dart';
import 'package:ubaa_domain/ubaa_domain.dart';

import '../../app/app_service/privacy.dart' show PrivacyPolicyPage;
import '../../shared/dialogs/confirmation.dart';
import '../../shared/dialogs/scope_boundary.dart';
import '../../shared/loading.dart';
import '../../shared/sync_status.dart' show uiIsTouchPlatform;
import '../../theme.dart';
import '../cgyy/access.dart';
import '../ygdk/access.dart';
import 'chat_agenda.dart';
import 'recording_link.dart';
import 'chat_business.dart';
import 'chat_composer.dart';
import 'chat_images.dart';
import 'chat_message.dart';
import 'chat_task.dart';
import 'chat_toolbar.dart';
import 'chat_tools.dart';
import 'consent.dart';
import 'assistant_shell.dart';
import 'host_actions.dart';
import 'history.dart';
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
    this.allowHalfScreen = false,
    this.device,
    this.pickImage,
    this.scan,
    this.onTaskLogin,
    this.cgyy = const CgyyDetailAccess(),
    this.sport = const YgdkDetailAccess(),
    super.key,
  });
  final String initialDraft;
  final AiImagePicker? pickImage;
  final bool allowHalfScreen;
  final AiBusinessScan? scan;
  final void Function(BuildContext, AiTaskAuthentication)? onTaskLogin;
  final CgyyDetailAccess cgyy;
  final YgdkDetailAccess sport;
  final AiService service;
  final AssistantPageScope? pages;
  final AssistantShell? Function()? device;

  @override
  State<AiChatPage> createState() => _AiChatPageState();
}

class _AiChatPageState extends State<AiChatPage> {
  final _input = TextEditingController();
  final _images = ChatImages();
  String? _exampleDraft;
  final _scroll = ScrollController();
  final _turns = <AiChatTurn>[];
  final _scope = ValueNotifier(0);
  StreamSubscription<String>? _subscription;
  AiChatTurn? _active;
  bool _replacing = false;
  bool get _busy => _active != null || _replacing;
  Object _agendaSession = Object();
  AiToolCard? _availablePlan;
  int _number = 0;
  AiModelProfile? _profile;
  List<AiModelProfile> _profiles = const [];
  String? _profileError;
  bool _loading = true;
  final _chunks = ValueNotifier(0);
  final _away = ValueNotifier(false);
  bool _temporary = false;
  bool _expanded = false;
  String? _conversationId;
  String? _title;
  AiPreview? _preview;
  final _indices = <int, int>{};
  List<AiMessage> get _restored => _preview?.messages ?? const [];

  @override
  void initState() {
    super.initState();
    _input.text = widget.initialDraft;
    _loadProfiles(entering: true);
  }

  @override
  void didUpdateWidget(AiChatPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (identical(oldWidget.service, widget.service)) return;
    _images.clear();
    _turns.lastOrNull?.task?.reasoning.clear();
    _scope.value++;
    _replacing = false;
    if (widget.pages != null && identical(widget.pages, oldWidget.pages)) {
      final task = _active?.task;
      final login = task?.login;
      if (task != null &&
          login != null &&
          login.continuesWith(widget.service)) {
        task.login = null;
      } else {
        _stop();
        _agendaSession = Object();
      }
      _availablePlan = null;
    } else {
      _reset(owner: oldWidget.service);
      _profile = null;
      _profiles = const [];
    }
    _loadProfiles();
  }

  @override
  void dispose() {
    _cancel();
    if (_temporary) widget.service.resetTemporary();
    _scope.value++;
    _scope.dispose();
    _input.dispose();
    _images.dispose();
    _scroll.dispose();
    _chunks.dispose();
    _away.dispose();
    super.dispose();
  }

  void _reset({AiService? owner, bool temporary = false, String draft = ''}) {
    _images.clear();
    _cancel();
    if (_temporary || temporary) (owner ?? widget.service).resetTemporary();
    _temporary = temporary;
    _conversationId = null;
    _title = null;
    _preview = null;
    _indices.clear();
    _agendaSession = Object();
    _availablePlan = null;
    _turns.clear();
    _exampleDraft = null;
    _input.text = draft;
    _away.value = false;
  }

  void _setLoading(bool loading) => setState(() => _loading = loading);

  Future<void> _switchProfile(String id) async {
    final service = widget.service;
    if (_busy ||
        _loading ||
        _profile?.id == id ||
        !_profiles.any((p) => p.id == id)) {
      return;
    }
    _setLoading(true);
    try {
      await service.select(id);
    } on Object catch (error) {
      if (!mounted || !identical(service, widget.service)) return;
      final message = error is AiException ? error.message : '无法切换模型服务';
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(message)));
    }
    if (mounted && identical(service, widget.service)) await _loadProfiles();
  }

  Future<void> _loadProfiles({bool entering = false}) async {
    final service = widget.service;
    setState(() {
      _loading = true;
      _profileError = null;
    });
    try {
      final profiles = await service.profiles();
      if (!mounted || !identical(service, widget.service)) return;
      _profiles = profiles;
      final next = profiles.firstOrNull;
      final old = _profile;
      _availablePlan = null;
      if (old != null &&
          (old.id != next?.id ||
              old.baseUrl != next?.baseUrl ||
              old.model != next?.model)) {
        if (_temporary) _reset(temporary: true, draft: _input.text);
      }
      _profile = next;
      if (entering && next != null && !next.consentConfirmed) {
        _setLoading(false);
        await _upgrade(next);
      }
    } on Object catch (error) {
      if (!mounted || !identical(service, widget.service)) return;
      _profileError = error is AiException ? error.message : '无法读取模型服务';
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

  Future<void> _settings([bool memories = false]) async {
    final chatRoute = ModalRoute.of(context);
    final openedWith = widget.service;
    Widget settings(AiService service) => AiSettingsPage(
      showMemories: memories,
      service: service,
      onClearing: () {
        if (mounted && identical(service, widget.service)) {
          setState(() => _reset());
        }
      },
    );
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
          setState(() {
            if (item == null) {
              _reset();
            } else {
              _title = item.title;
            }
          });
        },
      ),
    );
    if (!mounted ||
        result == null ||
        route?.isCurrent != true ||
        !identical(service, widget.service)) {
      return;
    }
    setState(() {
      final item = result.conversation;
      _reset(temporary: item == null);
      _conversationId = item?.id;
      _title = item?.title;
      _preview = result.preview;
      for (final (index, message) in _restored.indexed) {
        if (!message.fromUser) _indices[index] = _indices.length;
      }
    });
  }

  AiBusinessInteraction _interaction(AiChatTurn turn, AiService service) {
    bool active() =>
        mounted && _active == turn && identical(widget.service, service);
    return businessInteraction(
      context,
      _scope,
      active,
      scan: widget.scan,
      cgyy: widget.cgyy,
      sport: widget.sport,
    );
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

  Widget _prompt(String text) => AiChatPrompt(
    text,
    onAskAgain: !_busy && _profile != null && _profileError == null
        ? () => _askAgain(text)
        : null,
  );

  Future<void> _import(AiModelProfile profile) async {
    final route = ModalRoute.of(context);
    final text = await importNotice(context, _scope, profile, _input.text);
    if (!mounted ||
        text == null ||
        route?.isCurrent != true ||
        _profile != profile) {
      return;
    }
    _input.text = '把这条通知加入日程：$text';
    await _send(profile, notice: text);
  }

  void _onTask(AiChatTurn turn, AiTaskEvent event) {
    if (!mounted || _active != turn) return;
    final task = turn.task ??= ChatTaskView();
    if (task.finish != null) return;
    setState(() {
      if (event is AiTextReset) {
        turn.explanation.clear();
        _chunks.value++;
      }
      task.receive(event);
      if (event is AiTaskAuthentication && widget.onTaskLogin == null) {
        task.pending = null;
        task.loginError = '请返回账号页重新登录，再核对已有结果。';
      }
    });
    if (event is AiTaskAuthentication && widget.onTaskLogin == null) {
      event.cancel();
    }
  }

  void _consume(AiChatTurn turn, AiTaskEvent step, VoidCallback respond) {
    final task = turn.task;
    if (!mounted ||
        _active != turn ||
        task == null ||
        !identical(task.pending, step) ||
        ModalRoute.isCurrentOf(context) != true) {
      return;
    }
    setState(() {
      task.pending = null;
      task.phase = AiTaskPhase.running;
    });
    respond();
  }

  void _login(AiChatTurn turn, AiTaskAuthentication event) {
    final task = turn.task!;
    task.login = event;
    task.phase = AiTaskPhase.authentication;
    widget.onTaskLogin!(context, event);
  }

  void _activity(AiChatTurn turn, AiActivity activity, AiPhase phase) {
    if (!mounted || _active != turn) return;
    if (activity == AiActivity.assistant) {
      if (phase == AiPhase.cancelled) turn.task?.reasoning.clear();
      return;
    }
    setState(() {
      turn.tools.record(activity, phase);
      if (phase == AiPhase.submitting ||
          phase == AiPhase.applied ||
          phase == AiPhase.unknown ||
          phase == AiPhase.saved ||
          phase == AiPhase.forgotten) {
        turn.effectStarted = true;
      }
    });
  }

  AiTurnTools _turnTools(
    AiChatTurn turn,
    ModalRoute<dynamic>? route,
    AiService service,
    AiDraftSelection? selection,
    String? notice,
  ) {
    bool active() => mounted && _active == turn && route?.isCurrent == true;
    void event(AiActivity activity, AiPhase phase) =>
        _activity(turn, activity, phase);

    final example = turn.prompt == _exampleDraft;
    final general = !example && notice == null && selection == null;
    return AiTurnTools(
      onEvent: event,
      readOnly: example,
      notice: notice,
      onBusiness: general ? () => _interaction(turn, service) : null,
      onTask: (event) => _onTask(turn, event),
      control: turn.control,
      agenda: AiAgendaTurn(
        session: _agendaSession,
        number: ++_number,
        selection: selection,
      ),
      hostActions: general ? _hostActions(turn, service, active, event) : null,
      onCard: (card) {
        if (mounted && _active == turn) {
          setState(() {
            turn.tools.receivedCard = true;
            turn.cards.add(card);
          });
        }
      },
    );
  }

  Future<void> _send(
    AiModelProfile profile, {
    AiDraftSelection? selection,
    String? notice,
  }) async {
    final prompt = selection == null
        ? _input.text.trim()
        : '把日程草稿第 ${selection.numbers.join('、')} 项加入日程';
    final route = ModalRoute.of(context);
    final images = selection == null && notice == null
        ? _images.items
        : const <AiImageAttachment>[];
    if (_replacing ||
        _loading ||
        _images.picking ||
        (prompt.isEmpty && images.isEmpty) ||
        (images.isNotEmpty && profile.probe?.vision == AiSupport.unsupported) ||
        route?.isCurrent != true ||
        _profile != profile ||
        (_active != null && _active?.task?.pending == null)) {
      return;
    }
    final service = widget.service;
    if (service.sensitiveInput(prompt) ||
        (notice != null && service.sensitiveInput(notice))) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('内容可能含凭据，请移除密钥、密码或令牌后再试')));
      return;
    }
    if (_active case final activeTurn?) {
      if (selection != null || notice != null) return;
      _replacing = true;
      try {
        final preserved = activeTurn.control.supersede();
        if (preserved && !_temporary) {
          _title ??= aiConversationTitle(activeTurn.prompt);
        }
        await _stop();
      } on Object {
        if (mounted && identical(service, widget.service)) {
          ScaffoldMessenger.of(
            context,
          ).showSnackBar(const SnackBar(content: Text('未能停止上一轮，请先核对状态。')));
        }
        return;
      } finally {
        if (mounted && identical(service, widget.service)) {
          setState(() => _replacing = false);
        }
      }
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
    if (selection == null &&
        notice == null &&
        !identical(images, _images.items)) {
      return;
    }
    await _startTurn(profile, prompt, selection, notice, images);
  }

  Future<void> _startTurn(
    AiModelProfile profile,
    String prompt,
    AiDraftSelection? selection,
    String? notice,
    List<AiImageAttachment> images,
  ) async {
    final service = widget.service;
    final route = ModalRoute.of(context);
    final turn = AiChatTurn(
      AiImageAttachment.history(prompt, images.length),
      profile,
      AiToolProgress(),
      dedicated: notice != null || selection != null || images.isNotEmpty,
    );
    final tools = _turnTools(turn, route, service, selection, notice);
    _exampleDraft = null;
    _availablePlan = null;
    if (selection == null) _input.clear();
    if (images.isNotEmpty) _images.clear();
    setState(() {
      _turns.lastOrNull?.task?.reasoning.clear();
      _active = turn;
      _turns.add(turn);
      if (_scroll.hasClients) _scroll.jumpTo(0);
    });
    try {
      if (!_temporary && _conversationId == null) {
        final title = aiConversationTitle(turn.prompt);
        final id = await service.createConversation(
          title,
          serviceId: profile.id,
        );
        if (!mounted || _active != turn || route?.isCurrent != true) return;
        _conversationId = id;
      }
      _subscription = service
          .chat(
            prompt,
            images: images,
            expectedProfile: profile,
            conversationId: _conversationId,
            tools: tools,
          )
          .listen(
            (chunk) {
              if (!mounted || _active != turn) return;
              turn.explanation.write(chunk);
              _chunks.value++;
            },
            onError: (Object error) => _finish(turn, error),
            onDone: () => _finish(turn),
            cancelOnError: true,
          );
    } on Object catch (error) {
      _finish(turn, error);
    }
  }

  void _finish(AiChatTurn turn, [Object? error]) {
    if (!mounted || _active != turn) return;
    final task = turn.task;
    turn.close();
    setState(() {
      _active = null;
      _subscription = null;
      if (error != null) {
        turn.error = turn.blocksReplay
            ? '连接中断，请核对业务结果，不要重复提交。'
            : error is AiException
            ? error.message
            : '回答中断。';
        if (error is AiException &&
            error.clarifyAgenda &&
            turn.replayable &&
            _input.text.isEmpty) {
          _input.text = turn.prompt;
        }
      } else if (!turn.delivered) {
        turn.error = turn.blocksReplay ? '请先核对业务结果，不要重复提交。' : '没有收到回答，请重新提问';
      } else if (!_temporary &&
          (task == null || task.finish?.historySaved == true)) {
        _title ??= aiConversationTitle(turn.prompt);
      }
      if (turn.error == null) {
        _availablePlan = turn.cards
            .where((card) => card.draftId != null)
            .lastOrNull;
      }
      if (_title == null) _conversationId = null;
    });
    final destination = turn.destination;
    turn.destination = null;
    if (destination != null && turn.error == null) {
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
  }

  Future<void>? _cancel() {
    if (_title == null) _conversationId = null;
    final subscription = _subscription;
    _active?.task?.reasoning.clear();
    _active?.close();
    _active = null;
    _subscription = null;
    return subscription?.cancel();
  }

  Future<void> _stop() async {
    final turn = _active;
    if (turn == null) return;
    final cancelled = _cancel();
    setState(() {
      turn.stopped = true;
    });
    await cancelled;
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.allowHalfScreen) {
      return PopScope(canPop: !_busy, child: _page());
    }
    final size = MediaQuery.sizeOf(context);
    final keyboard = MediaQuery.viewInsetsOf(context).bottom;
    final canShrink = size.height >= 640 && keyboard == 0;
    final half = canShrink && !_expanded;
    return PopScope(
      canPop: !_busy,
      child: Stack(
        alignment: Alignment.bottomCenter,
        children: [
          if (half && !_busy && uiIsTouchPlatform(context))
            Positioned.fill(
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () {
                  if (!_busy) Navigator.maybePop(context);
                },
              ),
            ),
          AnimatedPositioned(
            duration: const Duration(milliseconds: 180),
            curve: Curves.easeOut,
            top: half ? size.height * .42 : 0,
            left: 0,
            right: 0,
            bottom: keyboard,
            child: ClipRRect(
              borderRadius: BorderRadius.vertical(
                top: Radius.circular(half ? 24 : 0),
              ),
              child: _page(canShrink: canShrink),
            ),
          ),
        ],
      ),
    );
  }

  bool get _narrow => MediaQuery.sizeOf(context).width < 520;

  void _newChat() => setState(() => _reset(temporary: _temporary));

  Widget _page({bool canShrink = false}) {
    final touch = uiIsTouchPlatform(context);
    final bar = AppBar(
      automaticallyImplyLeading: !_busy,
      title: const Text('UBAA 助手', maxLines: 1),
      titleSpacing: 8,
      actions: [
        if (canShrink)
          IconButton(
            tooltip: _expanded ? '切换半屏' : '展开全屏',
            icon: Icon(_expanded ? Icons.fullscreen_exit : Icons.fullscreen),
            onPressed: () => setState(() => _expanded = !_expanded),
          ),
        if (!_loading) ...[
          if (!_narrow)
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
    return GestureDetector(
      excludeFromSemantics: true,
      onTap: touch ? () => FocusScope.of(context).unfocus() : null,
      child: Scaffold(
        resizeToAvoidBottomInset: !widget.allowHalfScreen,
        appBar: touch && canShrink && !_expanded ? AiHalfScreenBar(bar) : bar,
        body: SafeArea(
          top: false,
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 840),
              child: _body(),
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

  void _toggleTemporary() => setState(
    () => _reset(temporary: !_temporary, draft: _temporary ? '' : _input.text),
  );

  void _temporaryDraft(AiChatTurn turn) => setState(
    () => _reset(
      temporary: true,
      draft: _input.text.isEmpty ? turn.prompt : _input.text,
    ),
  );

  void _showTools(AiModelProfile profile) {
    final turns = _turns.where((turn) => turn.profile.matchesTask(profile));
    showToolEvidence(
      context,
      _scope,
      temporary: _temporary,
      observed: turns.any((turn) => turn.hasToolActivity),
    );
  }

  Widget _composer(AiModelProfile profile) => AiChatComposer(
    images: _images,
    pickImage: widget.pickImage,
    controller: _input,
    waiting: _active?.task?.pending != null,
    // 在 Scaffold 外读取键盘高度，正文内的 MediaQuery 已扣除键盘区域。
    compact:
        (widget.allowHalfScreen && !_expanded) ||
        MediaQuery.sizeOf(context).height -
                MediaQuery.viewInsetsOf(context).bottom <
            420,
    modelLabel: '${profile.name} · ${profile.model}',
    profiles: _profiles,
    generation: _scope,
    onSelect: _switchProfile,
    onSend: () => _send(profile),
    onStop: _active == null ? null : _stop,
  );
}
