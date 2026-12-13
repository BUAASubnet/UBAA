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
import 'chat_business.dart';
import 'chat_campus.dart';
import 'chat_composer.dart';
import 'chat_consent.dart';
import 'chat_memory.dart';
import 'chat_message.dart';
import 'chat_task.dart';
import 'chat_toolbar.dart';
import 'chat_tools.dart';
import 'files.dart';
import 'guide.dart';
import 'guide_shell.dart';
import 'guide_actions.dart';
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
    this.courseHub,
    this.initialDraft = '',
    this.allowHalfScreen = false,
    this.links = const [],
    this.files,
    this.device,
    this.scan,
    this.onTaskLogin,
    this.cgyy = const CgyyDetailAccess(),
    this.sport = const YgdkDetailAccess(),
    super.key,
  });
  final String initialDraft;
  final bool allowHalfScreen;
  final List<AssistantLink> links;
  final AiBusinessScan? scan;
  final void Function(BuildContext, AiTaskAuthentication)? onTaskLogin;
  final CgyyDetailAccess cgyy;
  final YgdkDetailAccess sport;
  final AiFileAccess? files;
  final AiService service;
  final AssistantPageScope? pages;
  final GuideShell? Function()? device;
  final CourseHubSnapshot Function()? courseHub;

  @override
  State<AiChatPage> createState() => _AiChatPageState();
}

class _AiChatPageState extends State<AiChatPage> {
  final _input = TextEditingController();
  String? _exampleDraft;
  final _task = TextEditingController();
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
  CampusGrant? _campus;
  AiRecall? _recall;
  AiModelProfile? _profile;
  List<AiModelProfile> _profiles = const [];
  String? _profileError;
  bool _loading = true;
  final _chunks = ValueNotifier(0);
  final _away = ValueNotifier(false);
  bool _temporary = false;
  bool _expanded = false;
  bool _business = false;
  String? _conversationId;
  String? _recipient;
  AiModelProfile? get _original => _profiles
      .where((profile) => profile.id.isNotEmpty && profile.id == _recipient)
      .firstOrNull;
  String? _title;
  AiPreview? _preview;
  final _indices = <int, int>{};
  List<AiMessage> get _restored => _preview?.messages ?? const [];

  @override
  void initState() {
    super.initState();
    _input.text = widget.initialDraft;
    _loadProfiles();
  }

  @override
  void didUpdateWidget(AiChatPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (identical(oldWidget.service, widget.service)) return;
    _scope.value++;
    _replacing = false;
    if (widget.pages != null && identical(widget.pages, oldWidget.pages)) {
      final task = _active?.task;
      final login = task?.login;
      if (task != null &&
          login != null &&
          login.request.continuesWith(widget.service)) {
        // 新服务可能先于页面换绑交付查询卡，只作废登录前的快照。
        if (identical(task.delivery, login.previous)) task.delivery = null;
        task.login = null;
      } else {
        _stop();
      }
      _agendaSession = Object();
      _availablePlan = null;
      _campus = null;
      _recall = null;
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
    _task.dispose();
    _scroll.dispose();
    _chunks.dispose();
    _away.dispose();
    super.dispose();
  }

  void _reset({AiService? owner, bool temporary = false, String draft = ''}) {
    _cancel();
    if (_temporary || temporary) (owner ?? widget.service).resetTemporary();
    _temporary = temporary;
    _conversationId = null;
    _recipient = null;
    _title = null;
    _preview = null;
    _indices.clear();
    _agendaSession = Object();
    _availablePlan = null;
    _turns.clear();
    _exampleDraft = null;
    _exitBusiness();
    _campus = null;
    _recall = null;
    _input.text = draft;
    _away.value = false;
  }

  Future<void> _switchProfile(String id) async {
    final service = widget.service;
    if (_busy ||
        _loading ||
        _profile?.id == id ||
        !_profiles.any((p) => p.id == id)) {
      return;
    }
    setState(() => _loading = true);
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

  Future<void> _loadProfiles() async {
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
        _campus = null;
        _recall = null;
        _exitBusiness();
        if (_temporary) _reset(temporary: true, draft: _input.text);
      }
      _profile = next;
    } on Object catch (error) {
      if (!mounted || !identical(service, widget.service)) return;
      _profileError = error is AiException ? error.message : '无法读取模型服务';
    } finally {
      if (mounted && identical(service, widget.service)) {
        setState(() => _loading = false);
      }
    }
  }

  void _prepareOpen() {
    FocusScope.of(context).unfocus();
    _stop();
    setState(() {
      _exitBusiness();
      _campus = null;
      _recall = null;
    });
  }

  Future<void> _settings([AiGuideCommand? section]) async {
    final chatRoute = ModalRoute.of(context);
    final openedWith = widget.service;
    Widget settings(AiService service) => AiSettingsPage(
      initialSection: section,
      service: service,
      courseHub: widget.courseHub,
      onSync: () {
        if (mounted &&
            identical(service, widget.service) &&
            _conversationId != null) {
          setState(() => _reset(draft: _input.text));
        }
      },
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
      _recipient = item?.serviceId;
      _title = item?.title;
      _preview = result.preview;
      for (final (index, message) in _restored.indexed) {
        if (!message.fromUser) _indices[index] = _indices.length;
      }
    });
  }

  AiBusinessInteraction _interaction(
    AiChatTurn turn,
    AiService service,
    AiModelProfile profile,
  ) {
    bool active() =>
        mounted && _active == turn && identical(widget.service, service);
    final access = widget.files;
    return businessInteraction(
      context,
      _scope,
      active,
      scan: widget.scan,
      cgyy: widget.cgyy,
      sport: widget.sport,
      files: access == null
          ? null
          : fileHandoff(
              (step) => setState(() => turn.fileStep = step),
              access,
              service,
              profile,
              _scope,
              active,
            ),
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
          message: '仅把原问题放入输入框，不沿用工具授权，也不会自动发送。',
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
      _campus = null;
      _recall = null;
      _exitBusiness();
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
    _exitBusiness();
    _input.text = '把这条通知加入日程：$text';
    await _send(profile, notice: text);
  }

  void _onTask(AiChatTurn turn, AiTaskEvent event) {
    if (!mounted || _active != turn) return;
    final task = turn.task ??= ChatTaskView();
    if (task.finish != null) return;
    setState(() {
      task.receive(event);
      if (event is AiTaskPermissionSaved) {
        final current = _profile;
        if (current != null && current.id == turn.profile.id) {
          final next = current.copyWith(
            permissions: AiProfilePermissions(
              categories: {...?current.permissions?.categories, event.category},
              automatic: current.automatic,
            ),
          );
          _profile = next;
          _profiles = [next, ..._profiles.skip(1)];
        }
      }
      if (event is AiTaskAuthentication && widget.onTaskLogin == null) {
        task.pending = null;
        task.loginError = '请返回账号页重新登录，再核对已有结果。';
      }
      if (event is AiTaskFinished) {
        turn.historyUnsaved = event.historySaved == false;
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
    task.login = (request: event, previous: task.delivery);
    task.phase = AiTaskPhase.authentication;
    widget.onTaskLogin!(context, event);
  }

  void _legacyEvent(AiChatTurn turn, AiActivity activity, AiPhase phase) {
    if (activity == AiActivity.assistant || !mounted || _active != turn) return;
    setState(() {
      turn.tools.record(activity, phase);
      if (phase == AiPhase.submitting ||
          phase == AiPhase.applied ||
          phase == AiPhase.unknown ||
          phase == AiPhase.saved ||
          phase == AiPhase.forgotten) {
        turn.legacyWrite = true;
      }
    });
  }

  AiTurnTools _turnTools(
    AiChatTurn turn,
    ModalRoute<dynamic>? route,
    AiService service,
    AiStudySelection? selection,
    String? notice,
  ) {
    bool active() => mounted && _active == turn && route?.isCurrent == true;
    void event(AiActivity activity, AiPhase phase) =>
        _legacyEvent(turn, activity, phase);

    if (turn.business) {
      return AiTurnTools(
        onEvent: event,
        business: _interaction(turn, service, turn.profile),
        onCard: (_) {},
      );
    }
    final example =
        turn.prompt == _exampleDraft && _campus == null && _recall == null;
    return AiTurnTools(
      onEvent: event,
      readOnly: example,
      notice: notice,
      onBusiness:
          example ||
              notice != null ||
              selection != null ||
              _campus != null ||
              _recall != null
          ? null
          : () {
              if (turn.task == null) turn.business = true;
              return _interaction(turn, widget.service, turn.profile);
            },
      feedback: AiTurnFeedback(
        filesAvailable: widget.files != null,
        onTask: (event) => _onTask(turn, event),
        onBusinessHistory: (saved) {
          if (!mounted || _active != turn) return;
          turn.businessRecorded = saved;
          turn.historyUnsaved = !saved;
        },
      ),
      agenda: _agendaTurn(turn, selection, active),
      requestCampus: (chooseCampus) async {
        if (!active()) return null;
        final grant = await allowCampus(
          context,
          _scope,
          turn.profile,
          campusOnly: true,
          chooseCampus: chooseCampus,
        );
        if (!active() || grant == null) return null;
        return (campus: grant.campus);
      },
      guide: !example && notice == null && selection == null
          ? _guideRun(turn, service, active, event)
          : null,
      campusQuery: _campus != null && _campus?.record == null,
      record: _campus?.record,
      campus: _campus?.campus,
      recall: _recall,
      onCard: (card) {
        if (mounted && _active == turn) {
          setState(() {
            turn.tools.receivedCard = true;
            turn.cards.add(card);
          });
        }
      },
      decide: _temporary
          ? null
          : (request) async {
              if (!active()) {
                return -1;
              }
              setState(() => turn.tools.memoryRequested = true);
              final result = await decideMemory(
                context,
                _scope,
                service,
                request,
                courseHub: widget.courseHub,
              );
              if (!active()) {
                return -1;
              }

              return result;
            },
    );
  }

  Future<void> _send(
    AiModelProfile profile, {
    AiStudySelection? selection,
    String? notice,
  }) async {
    final business = _business && selection == null;
    final prompt = selection == null
        ? (business ? _task : _input).text.trim()
        : '把复习计划第 ${selection.numbers.join('、')} 项加入日程';
    final route = ModalRoute.of(context);
    if (_replacing ||
        _loading ||
        prompt.isEmpty ||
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
    if (_active != null) {
      if (selection != null || notice != null || business) return;
      _replacing = true;
      try {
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
    final id = business ? null : _conversationId;
    int? authorizedRevision;
    if (id != null && _recipient != profile.id) {
      final choice = await confirmHistoryRecipient(
        context,
        generation: _scope,
        profile: profile,
        original: _original,
        messages: () => service.messages(id),
      );
      if (!mounted ||
          choice == null ||
          route?.isCurrent != true ||
          !identical(service, widget.service) ||
          _conversationId != id) {
        return;
      }
      if (choice.switchTo case final original?) {
        await _switchProfile(original);
        return;
      }
      authorizedRevision = choice.revision;
      if (authorizedRevision == null) return;
      // 授权可能在回复前已写入。中途停止时不能继续假定原服务已获授权。
      _recipient = null;
    }
    if (uiIsTouchPlatform(context)) FocusScope.of(context).unfocus();
    await _startTurn(
      profile,
      prompt,
      selection,
      notice,
      business,
      authorizedRevision,
    );
  }

  Future<void> _startTurn(
    AiModelProfile profile,
    String prompt,
    AiStudySelection? selection,
    String? notice,
    bool business,
    int? authorizedRevision,
  ) async {
    final service = widget.service;
    final route = ModalRoute.of(context);
    final turn = AiChatTurn(
      prompt,
      profile,
      AiToolProgress(campus: _campus != null, recall: _recall != null),
      dedicated: notice != null || selection != null,
      business: business,
    );
    final tools = _turnTools(turn, route, service, selection, notice);
    _exampleDraft = null;
    _availablePlan = null;
    _exitBusiness();
    _campus = null;
    _recall = null;
    if (selection == null && !business) _input.clear();
    setState(() {
      _active = turn;
      _turns.add(turn);
      if (_scroll.hasClients) _scroll.jumpTo(0);
    });
    try {
      if (!business && !_temporary && _conversationId == null) {
        final title = aiConversationTitle(prompt);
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
            expectedProfile: profile,
            conversationId: business ? null : _conversationId,
            authorizedRevision: authorizedRevision,
            tools: tools,
          )
          .listen(
            (chunk) {
              if (!mounted || _active != turn) return;
              turn.answer.write(chunk);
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
          (task == null || task.finish?.historySaved == true) &&
          (!turn.business || turn.businessRecorded) &&
          !turn.historyUnsaved) {
        _title ??= aiConversationTitle(turn.prompt);
        _recipient = turn.profile.id;
      }
      if (turn.error == null) {
        _availablePlan = turn.cards
            .where((card) => card.studyId != null)
            .lastOrNull;
      }
      if (_title == null) _conversationId = null;
    });
    final destination = turn.destination;
    turn.destination = null;
    if (destination != null && turn.error == null) {
      unawaited(
        finishGuideNavigation(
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
      if (turn.business && turn.answer.isEmpty) {
        turn.answer.write('已停止等待。如果已经提交，请先核对业务结果，不要重复提交。');
      }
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

  bool get _canRecall => !_temporary && !_business && _campus?.record == null;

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

  Future<void> _chooseMemory(AiModelProfile profile) async {
    final item = await chooseRecall(
      context,
      _scope,
      widget.service.memories,
      profile,
    );
    if (mounted && item != null && _profile == profile) {
      setState(() => _recall = item);
    }
  }

  void _exitBusiness() {
    _business = false;
    _task.clear();
  }

  void _toggleBusiness() => setState(() {
    _business = !_business;
    _task.clear();
    _campus = null;
    _recall = null;
  });

  Future<void> _chooseCampus(AiModelProfile profile) async {
    final grant = await allowCampus(context, _scope, profile);
    if (!mounted || grant == null || _profile != profile) return;
    setState(() {
      _campus = grant;
      if (grant.record != null) _recall = null;
    });
  }

  void _showTools(AiModelProfile profile) {
    final turns = _turns.where(
      (t) =>
          t.profile.id == profile.id &&
          t.profile.baseUrl == profile.baseUrl &&
          t.model == profile.model,
    );
    showToolEvidence(
      context,
      _scope,
      campus: turns.any((t) => t.tools.receivedCard),
      memory: turns.any((t) => t.tools.memoryRequested),
    );
  }

  Widget _composer(AiModelProfile profile) => AiChatComposer(
    controller: _business ? _task : _input,
    business: _business,
    waiting: _active?.task?.pending != null,
    // 在 Scaffold 外读取键盘高度，正文内的 MediaQuery 已扣除键盘区域。
    compact:
        (widget.allowHalfScreen && !_expanded) ||
        MediaQuery.sizeOf(context).height -
                MediaQuery.viewInsetsOf(context).bottom <
            420,
    modelLabel: '${profile.name} · ${profile.model}',
    automatic: profile.automaticRenewal,
    selections: [
      if (_campus case final grant?)
        (
          label: grant.record?.topic.label ?? grant.campus?.label ?? '本轮校园查询',
          remove: () => setState(() => _campus = null),
        ),
      if (_recall case final item?)
        (label: item.topic, remove: () => setState(() => _recall = null)),
    ],
    onToggleBusiness: _toggleBusiness,
    profiles: _profiles,
    generation: _scope,
    onSelect: _switchProfile,
    onSend: () => _send(profile),
    onStop: _active == null ? null : _stop,
  );
}
