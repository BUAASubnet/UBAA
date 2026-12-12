import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:ubaa_domain/ubaa_domain.dart';

import '../../shared/dialogs/scope_boundary.dart';
import '../../shared/loading.dart';
import '../../theme.dart';
import 'chat_agenda.dart';
import 'chat_consent.dart';
import 'chat_campus.dart';
import 'chat_memory.dart';
import 'chat_message.dart';
import 'chat_tools.dart';
import '../../shared/dialogs/confirmation.dart';
import 'guide.dart';
import 'history.dart';
import 'settings.dart';

class AiChatPage extends StatefulWidget {
  const AiChatPage({
    required this.service,
    this.courseHub,
    this.initialDraft = '',
    this.allowHalfScreen = false,
    this.links = const [],
    super.key,
  });
  final String initialDraft;
  final bool allowHalfScreen;
  final List<AssistantLink> links;
  final AiService service;
  final CourseHubSnapshot Function()? courseHub;

  @override
  State<AiChatPage> createState() => _AiChatPageState();
}

class _Turn {
  _Turn(this.prompt, this.profile, this.tools);
  final String prompt;
  final AiModelProfile profile;
  final AiToolProgress tools;
  String get model => profile.model;
  final answer = StringBuffer();
  final cards = <AiToolCard>[];
  String? error;
  bool stopped = false;
  AiAgendaStatus? receipt;
  bool historyUnsaved = false;
}

class _AiChatPageState extends State<AiChatPage> {
  final _input = TextEditingController();
  final _scroll = ScrollController();
  final _turns = <_Turn>[];
  final _scope = ValueNotifier(0);
  StreamSubscription<String>? _subscription;
  _Turn? _active;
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

  Future<void> _settings() async {
    final service = widget.service;
    final chatRoute = ModalRoute.of(context);
    await _open<void>(
      AiSettingsPage(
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

  String _firstSentence(String prompt) {
    final first = prompt.split(RegExp(r'[。！？!?；;\r\n]')).first.trim();
    final title = (first.isEmpty ? prompt : first).replaceAll(
      RegExp(r'\s+'),
      ' ',
    );
    return title.characters.length > 24
        ? '${title.characters.take(24)}…'
        : title;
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
    _input.text = '把这条通知加入日程：$text';
    await _send(profile);
  }

  AiTurnTools _turnTools(
    _Turn turn,
    ModalRoute<dynamic>? route,
    AiService service,
    AiStudySelection? selection,
  ) {
    bool active() => mounted && _active == turn && route?.isCurrent == true;
    return AiTurnTools(
      agenda: AiAgendaTurn(
        session: _agendaSession,
        selection: selection,
        number: ++_number,
        confirm: (before, after) async {
          if (!active()) return false;
          final ok = await confirmAgenda(context, _scope, before, after);
          return ok && active();
        },
        onReceipt: (status, unsaved) {
          if (!mounted || _active != turn) return;
          turn.receipt = status;
          turn.historyUnsaved = unsaved;
        },
      ),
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
              setState(() {
                turn.tools.memoryRequested = true;
                turn.tools.waiting = true;
              });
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
              setState(() {
                turn.tools.waiting = false;
                turn.tools.declined = result < 0;
              });
              return result;
            },
    );
  }

  Future<void> _send(
    AiModelProfile profile, {
    AiStudySelection? selection,
  }) async {
    final prompt = selection == null
        ? _input.text.trim()
        : '把复习计划第 ${selection.numbers.join('、')} 项加入日程';
    final route = ModalRoute.of(context);
    if (_active != null || prompt.isEmpty || route?.isCurrent != true) return;
    final service = widget.service;
    final id = _conversationId;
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
    final turn = _Turn(
      prompt,
      profile,
      AiToolProgress(campus: _campus != null, recall: _recall != null),
    );
    final tools = _turnTools(turn, route, service, selection);
    _availablePlan = null;
    _campus = null;
    _recall = null;
    _askingAgain = false;
    if (selection == null) _input.clear();
    setState(() {
      _active = turn;
      _turns.add(turn);
      _follow = true;
    });
    try {
      if (!_temporary && _conversationId == null) {
        final title = _firstSentence(prompt);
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
            conversationId: _conversationId,
            authorizedRevision: authorizedRevision,
            tools: tools,
          )
          .listen(
            (chunk) => setState(() => turn.answer.write(chunk)),
            onError: (Object error) => _finish(turn, error),
            onDone: () => _finish(turn),
            cancelOnError: true,
          );
    } on Object catch (error) {
      _finish(turn, error);
    }
  }

  void _finish(_Turn turn, [Object? error]) {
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
      } else if (!_temporary && !turn.historyUnsaved) {
        _title ??= _firstSentence(turn.prompt);
        _recipient = _profile!.id;
      }
      if (turn.error == null) {
        _availablePlan = turn.cards
            .where((card) => card.studyId != null)
            .lastOrNull;
      }
      if (_title == null) _conversationId = null;
    });
  }

  void _cancel() {
    if (_title == null) _conversationId = null;
    _active = null;
    unawaited(_subscription?.cancel());
    _subscription = null;
  }

  void _stop() {
    final turn = _active;
    if (turn == null) return;
    _cancel();
    setState(() => turn.stopped = true);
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

  Widget _page({bool canShrink = false}) => Scaffold(
    appBar: AppBar(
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
          IconButton(
            tooltip: '新会话',
            icon: const Icon(Icons.add_comment_outlined),
            onPressed: () => setState(() => _reset(temporary: _temporary)),
          ),
          IconButton(
            tooltip: '历史对话',
            icon: const Icon(Icons.history),
            onPressed: _history,
          ),
        ],
        IconButton(
          tooltip: '模型服务',
          onPressed: _loading ? null : _settings,
          icon: const Icon(Icons.tune_outlined),
        ),
      ],
    ),
    body: SafeArea(
      top: false,
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 840),
          child: _body(),
        ),
      ),
    ),
  );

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
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        child: Row(
          children: [
            Expanded(
              child: Text(
                _temporary ? '不保存到历史记录' : _title ?? '新会话',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.titleSmall,
              ),
            ),
            IconButton(
              tooltip: '校园资料与导航',
              onPressed: _active == null ? _guide : null,
              icon: const Icon(Icons.explore_outlined),
            ),
            if (profile != null)
              IconButton(
                tooltip: '从通知导入',
                onPressed: _active == null ? () => _import(profile) : null,
                icon: const Icon(Icons.event_note_outlined),
              ),
            if (profile != null)
              TextButton.icon(
                onPressed: () => setState(
                  () => _reset(
                    temporary: !_temporary,
                    draft: _temporary ? '' : _input.text,
                  ),
                ),
                icon: Icon(
                  _temporary
                      ? Icons.visibility_outlined
                      : Icons.visibility_off_outlined,
                  size: 18,
                ),
                label: Text(_temporary ? '退出临时对话' : '临时对话'),
              ),
          ],
        ),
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
                    : '普通对话按账号以明文保存在本机。提问时，所选服务会收到你的输入和本次对话最近最多 10 轮完整问答。可直接问“这个学期有多少学分”，成绩详情只在本机显示。',
              )
            : _messages(),
      ),
      if (profile?.campusAccess == true &&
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
              for (final turn in _turns) ...[
                _prompt(turn.prompt),
                ?turn.tools.status(context, turn == _active),
                for (final card in turn.cards)
                  AiResultCard(
                    card,
                    onSelect: card == _availablePlan && _profile != null
                        ? (selection) => _send(_profile!, selection: selection)
                        : null,
                  ),
                AiChatMessage(
                  model: turn.receipt == null
                      ? turn.model
                      : agendaReceiptLabel(turn.receipt!),
                  plain: turn.receipt != null,
                  answer: turn.answer.toString(),
                  generating: turn == _active,
                  stopped: turn.stopped,
                  error: turn.error,
                ),
              ],
              if (!_temporary && _turns.lastOrNull?.error != null)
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

  List<Widget> _toolButtons(AiModelProfile profile) => [
    IconButton(
      tooltip: '校园查询',
      icon: const Icon(Icons.school_outlined),
      onPressed: _active != null
          ? null
          : () async {
              final grant = await allowCampus(context, _scope, profile);
              if (mounted && grant != null && _profile == profile) {
                setState(() {
                  _campus = grant;
                  if (grant.record != null) _recall = null;
                });
              }
            },
    ),
    if (!_temporary && _campus?.record == null)
      IconButton(
        tooltip: '本轮参考记忆',
        icon: const Icon(Icons.bookmark_outline),
        onPressed: _active != null
            ? null
            : () async {
                final item = await chooseRecall(
                  context,
                  _scope,
                  widget.service.memories,
                  profile,
                );
                if (mounted && item != null && _profile == profile) {
                  setState(() => _recall = item);
                }
              },
      ),
  ];

  Widget _modelInfo(AiModelProfile profile) {
    final theme = Theme.of(context);
    return Tooltip(
      message: '工具能力',
      child: TextButton.icon(
        onPressed: _active != null
            ? null
            : () {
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
              },
        icon: const Icon(Icons.info_outline, size: 15),
        label: Text(
          '${profile.name} · ${profile.model}',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: theme.textTheme.bodySmall?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
      ),
    );
  }

  Widget _composer(AiModelProfile profile) {
    final theme = Theme.of(context);
    final generating = _active != null;
    final compact =
        MediaQuery.sizeOf(context).height -
            MediaQuery.viewInsetsOf(context).bottom <
        420;
    final hint = switch (theme.platform) {
      TargetPlatform.macOS => '输入消息，⌘ + Enter 发送',
      TargetPlatform.linux || TargetPlatform.windows => '输入消息，Ctrl + Enter 发送',
      _ => '输入消息',
    };
    void send() => _send(profile);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (_campus != null || _recall != null)
            Wrap(
              spacing: 8,
              children: [
                if (_campus case final grant?)
                  InputChip(
                    label: Text(
                      grant.record?.topic.label ??
                          grant.campus?.label ??
                          '本轮校园查询',
                    ),
                    onDeleted: () => setState(() => _campus = null),
                  ),
                if (_recall case final item?)
                  InputChip(
                    label: Text(item.topic, overflow: TextOverflow.ellipsis),
                    onDeleted: () => setState(() => _recall = null),
                  ),
              ],
            ),
          Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              ..._toolButtons(profile),
              Expanded(
                child: CallbackShortcuts(
                  bindings: {
                    const SingleActivator(
                      LogicalKeyboardKey.enter,
                      control: true,
                    ): send,
                    const SingleActivator(LogicalKeyboardKey.enter, meta: true):
                        send,
                  },
                  child: TextField(
                    controller: _input,
                    keyboardType: TextInputType.multiline,
                    textInputAction: TextInputAction.newline,
                    minLines: 1,
                    maxLines: compact ? 1 : 4,
                    decoration: InputDecoration(hintText: hint),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              if (generating)
                IconButton.filledTonal(
                  tooltip: '停止生成',
                  onPressed: _stop,
                  icon: const Icon(Icons.stop_rounded),
                )
              else
                ValueListenableBuilder(
                  valueListenable: _input,
                  builder: (context, value, _) => IconButton.filled(
                    tooltip: '发送',
                    onPressed: value.text.trim().isEmpty ? null : send,
                    icon: const Icon(Icons.arrow_upward_rounded),
                  ),
                ),
            ],
          ),
          if (compact)
            Text(
              '${profile.name} · ${profile.model}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodySmall,
            )
          else
            _modelInfo(profile),
        ],
      ),
    );
  }
}
