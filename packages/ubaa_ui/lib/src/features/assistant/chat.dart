import 'dart:async';

import 'package:flutter/material.dart';
import 'package:ubaa_domain/ubaa_domain.dart';

import '../../app/app_service/privacy.dart' show PrivacyPolicyPage;
import '../../shared/dialogs/confirmation.dart';
import '../../shared/dialogs/scope_boundary.dart';
import '../../shared/loading.dart';
import '../../shared/sync_status.dart' show uiIsTouchPlatform;
import '../../theme.dart';
import '../ygdk/access.dart';
import 'chat_agenda.dart';
import 'chat_business.dart';
import 'chat_campus.dart';
import 'chat_composer.dart';
import 'chat_consent.dart';
import 'chat_memory.dart';
import 'chat_message.dart';
import 'chat_toolbar.dart';
import 'chat_tools.dart';
import 'files.dart';
import 'guide.dart';
import 'guide_shell.dart';
import 'guide_actions.dart';
import 'history.dart';
import 'settings.dart';

part 'chat_actions.dart';

class AiChatPage extends StatefulWidget {
  const AiChatPage({
    required this.service,
    this.courseHub,
    this.initialDraft = '',
    this.allowHalfScreen = false,
    this.links = const [],
    this.files,
    this.device,
    this.location,
    this.scan,
    this.sport = const YgdkDetailAccess(),
    super.key,
  });
  final String initialDraft;
  final bool allowHalfScreen;
  final List<AssistantLink> links;
  final Future<AiBusinessLocation?> Function()? location;
  final AiBusinessScan? scan;
  final YgdkDetailAccess sport;
  final AiFileAccess? files;
  final AiService service;
  final GuideShell? Function()? device;
  final CourseHubSnapshot Function()? courseHub;

  @override
  State<AiChatPage> createState() => _AiChatPageState();
}

class _AiChatPageState extends State<AiChatPage> {
  final _input = TextEditingController();
  final _task = TextEditingController();
  final _scroll = ScrollController();
  final _turns = <AiChatTurn>[];
  final _scope = ValueNotifier(0);
  StreamSubscription<String>? _subscription;
  AiChatTurn? _active;
  Object _agendaSession = Object();
  AiToolCard? _availablePlan;
  int _number = 0;
  CampusGrant? _campus;
  AiRecall? _recall;
  AiModelProfile? _profile;
  String? _profileError;
  bool _loading = true;
  bool _follow = true;
  bool _temporary = false;
  bool _expanded = false;
  bool _askingAgain = false;
  bool _business = false;
  String? _conversationId;
  String? _recipient;
  String? _title;
  List<AiMessage> _restored = const [];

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
    _reset(owner: oldWidget.service);
    _profile = null;
    _loadProfiles();
  }

  @override
  void dispose() {
    _cancel();
    if (_temporary) widget.service.resetTemporary();
    _scope.dispose();
    _input.dispose();
    _task.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _reset({AiService? owner, bool temporary = false, String draft = ''}) {
    _cancel();
    if (_temporary || temporary) (owner ?? widget.service).resetTemporary();
    _temporary = temporary;
    _conversationId = null;
    _recipient = null;
    _title = null;
    _restored = const [];
    _agendaSession = Object();
    _availablePlan = null;
    _turns.clear();
    _exitBusiness();
    _campus = null;
    _recall = null;
    _askingAgain = false;
    _input.text = draft;
    _follow = true;
  }

  Future<void> _loadProfiles() async {
    final service = widget.service;
    setState(() {
      _loading = true;
      _profileError = null;
    });
    try {
      final next = (await service.profiles()).firstOrNull;
      if (!mounted || !identical(service, widget.service)) return;
      final old = _profile;
      _availablePlan = null;
      if (old != null &&
          (old.id != next?.id ||
              old.baseUrl != next?.baseUrl ||
              old.model != next?.model)) {
        if (_conversationId == null) {
          _reset(temporary: _temporary);
        } else {
          _input.clear();
        }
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

  Future<T?> _open<T>(Widget page) async {
    FocusScope.of(context).unfocus();
    _stop();
    setState(() {
      _exitBusiness();
      _campus = null;
      _recall = null;
    });
    if (_temporary) setState(() => _reset(temporary: true));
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
          title: '离开助手？',
          message: '打开「${link.label}」后，未发送的草稿不会保留。',
          action: '离开',
        )) {
      return;
    }
    if (mounted && current()) Navigator.pop(context, link);
  }

  Future<void> _settings([AiGuideCommand? section]) async {
    final service = widget.service;
    final chatRoute = ModalRoute.of(context);
    await _open<void>(
      AiSettingsPage(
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
      ),
    );
    // 注销时设置页和助手一起退栈，退出动画期间助手仍然挂载。
    if (mounted &&
        chatRoute?.isCurrent == true &&
        identical(service, widget.service)) {
      await _loadProfiles();
    }
  }

  Future<void> _history() async {
    final service = widget.service;
    final route = ModalRoute.of(context);
    final result = await _open<AiHistorySelection>(
      AiHistoryPage(
        service: service,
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
      _restored = result.messages;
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
      location: widget.location,
      scan: widget.scan,
      sport: widget.sport,
      files: access == null
          ? null
          : fileHandoff(context, access, service, profile, _scope, active),
    );
  }

  Future<void> _askAgain(String prompt) async {
    final service = widget.service;
    if (_input.text.isNotEmpty &&
        _input.text != prompt &&
        !await uiConfirmIrreversible(
          context,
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
      _askingAgain = true;
      _input.value = TextEditingValue(
        text: prompt,
        selection: TextSelection.collapsed(offset: prompt.length),
      );
    });
  }

  Widget _prompt(String text) => AiChatPrompt(
    text,
    onAskAgain: _active == null && _profile != null && _profileError == null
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

  AiTurnTools _turnTools(
    AiChatTurn turn,
    ModalRoute<dynamic>? route,
    AiService service,
    AiStudySelection? selection,
    String? notice,
  ) {
    bool active() => mounted && _active == turn && route?.isCurrent == true;
    void event(AiActivity activity, AiPhase phase) {
      if (activity == AiActivity.assistant) return;
      if (!mounted || _active != turn || !identical(widget.service, service))
        return;
      setState(() => turn.tools.record(activity, phase));
    }

    if (turn.business) {
      return AiTurnTools(
        onEvent: event,
        business: _interaction(turn, service, turn.profile),
        onCard: (_) {},
      );
    }
    return AiTurnTools(
      onEvent: event,
      readOnly: _askingAgain,
      notice: notice,
      onBusiness:
          _askingAgain ||
              notice != null ||
              selection != null ||
              _campus != null ||
              _recall != null
          ? null
          : () {
              turn.business = true;
              turn.answer.clear();
              return _interaction(turn, service, turn.profile);
            },
      onBusinessHistory: (saved) {
        if (!mounted || _active != turn) return;
        turn.businessRecorded = saved;
        turn.historyUnsaved = !saved;
      },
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
      guide: notice == null && selection == null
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
      decide: _temporary || (_askingAgain && _recall == null)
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
    if (_active != null || prompt.isEmpty || route?.isCurrent != true) return;
    final service = widget.service;
    if (service.sensitiveInput(prompt) ||
        (notice != null && service.sensitiveInput(notice))) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('内容可能含凭据，请移除密钥、密码或令牌后再试')));
      return;
    }
    final id = business ? null : _conversationId;
    int? authorizedRevision;
    if (id != null && _recipient != profile.id) {
      authorizedRevision = await confirmHistoryRecipient(
        context,
        generation: _scope,
        profile: profile,
        messages: () => service.messages(id),
      );
      if (!mounted ||
          authorizedRevision == null ||
          route?.isCurrent != true ||
          !identical(service, widget.service) ||
          _conversationId != id) {
        return;
      }
      // 授权可能在回复前已写入。中途停止时不能继续假定原服务已获授权。
      _recipient = null;
    }
    if (uiIsTouchPlatform(context)) FocusScope.of(context).unfocus();
    final turn = AiChatTurn(
      prompt,
      profile,
      AiToolProgress(campus: _campus != null, recall: _recall != null),
      business: business,
    );
    final tools = _turnTools(turn, route, service, selection, notice);
    _availablePlan = null;
    _exitBusiness();
    _campus = null;
    _recall = null;
    _askingAgain = false;
    if (selection == null && !business) _input.clear();
    setState(() {
      _active = turn;
      _turns.add(turn);
      _follow = true;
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
              if (mounted && _active == turn)
                setState(() => turn.answer.write(chunk));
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
    if (_active != turn) return;
    setState(() {
      _active = null;
      _subscription = null;
      if (error != null) {
        turn.error = error is AiException ? error.message : '回答中断，请重新提问';
        if (error is AiException &&
            error.clarifyAgenda &&
            _input.text.isEmpty) {
          _input.text = turn.prompt;
        }
      } else if (turn.answer.toString().trim().isEmpty) {
        turn.error = '没有收到回答，请重新提问';
      } else if (!_temporary &&
          (!turn.business || turn.businessRecorded) &&
          !turn.historyUnsaved) {
        _title ??= aiConversationTitle(turn.prompt);
        _recipient = _profile!.id;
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

  void _cancel() {
    if (_title == null) _conversationId = null;
    unawaited(_subscription?.cancel());
    _active = null;
    _subscription = null;
  }

  void _stop() {
    final turn = _active;
    if (turn == null) return;
    _cancel();
    setState(() {
      turn.stopped = true;
      if (turn.business && turn.answer.isEmpty) {
        turn.answer.write('已停止等待。如果已经提交，请先核对业务结果，不要重复提交。');
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.allowHalfScreen) return _page();
    final size = MediaQuery.sizeOf(context);
    final canShrink =
        size.height >= 640 && MediaQuery.viewInsetsOf(context).bottom == 0;
    final half = canShrink && !_expanded;
    return Align(
      alignment: Alignment.bottomCenter,
      child: FractionallySizedBox(
        heightFactor: half ? .58 : 1,
        child: ClipRRect(
          borderRadius: BorderRadius.vertical(
            top: Radius.circular(half ? 24 : 0),
          ),
          child: _page(canShrink: canShrink),
        ),
      ),
    );
  }

  bool get _narrow => MediaQuery.sizeOf(context).width < 520;

  void _openFiles() => _open<void>(
    AiFilesPage(
      access: widget.files!,
      service: widget.service,
      profile: _profile!,
      scope: _scope,
    ),
  );

  void _newChat() => setState(() => _reset(temporary: _temporary));

  bool get _canRecall => !_temporary && !_business && _campus?.record == null;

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
            child: Row(
              children: [Icon(icon), const SizedBox(width: 12), Text(label)],
            ),
          ),
      ],
    );
  }

  Widget _page({bool canShrink = false}) {
    final touch = uiIsTouchPlatform(context);
    final bar = AppBar(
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
          if (!_narrow &&
              _profileError == null &&
              widget.files != null &&
              _profile != null)
            IconButton(
              tooltip: '文件办理',
              icon: const Icon(Icons.folder_outlined),
              onPressed: _active == null ? _openFiles : null,
            ),
          if (!_narrow)
            IconButton(
              tooltip: '新会话',
              icon: const Icon(Icons.add_comment_outlined),
              onPressed: _newChat,
            ),
          IconButton(
            tooltip: '历史对话',
            icon: const Icon(Icons.history),
            onPressed: _history,
          ),
        ],
        if (_narrow)
          _more()
        else
          IconButton(
            tooltip: '模型服务',
            onPressed: _loading ? null : _settings,
            icon: const Icon(Icons.tune_outlined),
          ),
      ],
    );
    return GestureDetector(
      excludeFromSemantics: true,
      onTap: touch ? () => FocusScope.of(context).unfocus() : null,
      child: Scaffold(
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

  Widget _body() {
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
          onPressed: _settings,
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

  void _toggleTemporary() => setState(
    () => _reset(temporary: !_temporary, draft: _temporary ? '' : _input.text),
  );

  Widget _conversation(AiModelProfile? profile) => Column(
    children: [
      AiChatToolbar(
        title: _title ?? '新会话',
        temporary: _temporary,
        narrow: _narrow,
        busy: _active != null,
        onGuide: _guide,
        onImport: profile == null ? null : () => _import(profile),
        onToggleTemporary: profile == null ? null : _toggleTemporary,
      ),
      Expanded(
        child: _turns.isEmpty && _restored.isEmpty
            ? _notice(
                icon: _temporary
                    ? Icons.visibility_off_outlined
                    : Icons.auto_awesome_outlined,
                title:
                    widget.initialDraft.isNotEmpty &&
                        _input.text.isNotEmpty &&
                        _campus == null
                    ? '可先修改问题，查校内信息请点「校园查询」'
                    : '有什么想问的？',
                description: _temporary
                    ? '可在本页连续提问。离开后消息和上下文会清空，已写入的日程和待办会保留。可直接问“我还借了哪些书”，借阅详情只在本机显示。'
                    : '普通对话按账号以明文保存在本机。提问时，所选服务会收到你的输入和本次对话最近最多 10 轮问答，过长时只发送较早问答的本机摘录和后续问答。委托办理时只保存提问和本机状态摘要，不保存业务回执详情。请勿输入密码、密钥或验证码。',
              )
            : _messages(),
      ),
      if (!_business &&
          profile?.campusAccess == true &&
          _campus?.record == null &&
          _recall == null)
        Text(
          '已持续允许向 ${profile!.name} 发送校园查询摘要，可在模型服务中关闭',
          style: Theme.of(context).textTheme.bodySmall,
        ),
      if (profile != null)
        _composer(profile)
      else
        TextButton.icon(
          onPressed: _settings,
          icon: const Icon(Icons.tune),
          label: const Text('设置模型服务后可继续提问'),
        ),
    ],
  );

  Widget _messages() => LayoutBuilder(
    builder: (context, constraints) {
      // 用户上翻时保留阅读位置；在底部时也跟随键盘和输入框高度变化。
      if (_follow) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (_follow &&
              _scroll.hasClients &&
              _scroll.position.extentAfter > 0) {
            _scroll.jumpTo(_scroll.position.maxScrollExtent);
          }
        });
      }
      return NotificationListener<ScrollUpdateNotification>(
        onNotification: (event) {
          if (event.depth == 0) _follow = event.metrics.extentAfter < 2;
          return false;
        },
        child: SingleChildScrollView(
          controller: _scroll,
          keyboardDismissBehavior: _dismissKeyboard,
          padding: EdgeInsets.symmetric(
            horizontal: UbaaTheme.pagePadding(constraints.maxWidth),
            vertical: 12,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (final message in _restored)
                if (message.fromUser)
                  _prompt(message.text)
                else
                  AiChatMessage(
                    model: '助手',
                    answer: message.text,
                    generating: false,
                    stopped: false,
                  ),
              for (final turn in _turns)
                ...turn.messages(
                  context,
                  active: turn == _active,
                  question: _prompt,
                  availablePlan: _availablePlan,
                  onSelect: _profile == null
                      ? null
                      : (selection) => _send(_profile!, selection: selection),
                ),
              if (!_temporary &&
                  _turns.lastOrNull?.error != null &&
                  !_turns.last.business)
                Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton(
                    onPressed: () => setState(
                      () => _reset(
                        temporary: true,
                        draft: _input.text.isEmpty
                            ? _turns.last.prompt
                            : _input.text,
                      ),
                    ),
                    child: const Text('改用临时对话'),
                  ),
                ),
            ],
          ),
        ),
      );
    },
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
    narrow: _narrow,
    // 在 Scaffold 外读取键盘高度，正文内的 MediaQuery 已扣除键盘区域。
    compact:
        (widget.allowHalfScreen && !_expanded) ||
        MediaQuery.sizeOf(context).height -
                MediaQuery.viewInsetsOf(context).bottom <
            420,
    modelLabel: '${profile.name} · ${profile.model}',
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
    onCampus: () => _chooseCampus(profile),
    onMemory: _canRecall ? () => _chooseMemory(profile) : null,
    onModelInfo: () => _showTools(profile),
    onSend: () => _send(profile),
    onStop: _active == null ? null : _stop,
  );
}
