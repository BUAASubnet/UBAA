import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:ubaa_app/domain.dart';

import 'chat_message.dart';
import 'chat_tools.dart';

/// 聊天页挂载时向常驻会话提供当前路由相关的宿主交互能力。
abstract interface class AssistantChatHost {
  bool get hasDevice;
  AiBusinessInteraction? buildBusinessInteraction(
    AiChatTurn turn,
    AiService service,
  );
  AssistantHostActions? buildHostActions(
    AiChatTurn turn,
    AiService service,
    bool Function() active,
    AiEventSink event,
  );
  void onTurnNavigation(AiChatTurn turn, VoidCallback destination);
  void onSupersedeFailed();
}

/// 助手单轮回答结束回调（仅传递低基数状态与耗时，绝不携带对话或模型内容）。
typedef AssistantTurnObserver =
    void Function({
      required Duration elapsed,
      required bool empty,
      Object? error,
    });

/// 常驻于账号作用域内的对话会话状态，支持退回应用内其他页面时继续在后台生成与落库。
final class AssistantChatSession extends ChangeNotifier {
  AssistantChatSession(this._service, {this.onTurnFinished});

  final AssistantTurnObserver? onTurnFinished;
  AiService _service;
  AiService get service => _service;

  final List<AiChatTurn> turns = <AiChatTurn>[];
  final ValueNotifier<int> chunks = ValueNotifier(0);
  final Map<int, int> indices = <int, int>{};
  final List<BhpanLocalFile> _ownedFiles = <BhpanLocalFile>[];

  void retainLocalFiles(Iterable<BhpanLocalFile> files) {
    _ownedFiles.addAll(files);
  }

  void _releaseOwnedFiles() {
    if (_ownedFiles.isEmpty) return;
    final list = List<BhpanLocalFile>.of(_ownedFiles);
    _ownedFiles.clear();
    for (final file in list) {
      unawaited(_safeRelease(file));
    }
  }

  static Future<void> _safeRelease(BhpanLocalFile file) async {
    try {
      await file.release();
    } on Object {
      // 临时文件句柄释放失败不阻断会话清理。
    }
  }

  StreamSubscription<String>? _subscription;
  AiChatTurn? active;
  Stopwatch? _turnWatch;
  bool replacing = false;
  Object agendaSession = Object();
  int _number = 0;
  String? conversationId;
  String? title;
  AiPreview? preview;
  int sessionKey = 0;
  String draft = '';
  bool _unreadBackgroundResult = false;
  bool _disposed = false;
  AssistantChatHost? _host;

  List<AiMessage> get restored => preview?.messages ?? const [];
  bool get busy => active != null || replacing;
  bool get waitingForUser => active?.task?.pending != null;
  bool get shouldResume =>
      busy ||
      waitingForUser ||
      _unreadBackgroundResult ||
      draft.trim().isNotEmpty;
  bool get blockExit =>
      replacing ||
      active?.task?.pending != null ||
      active?.task?.inFlight == true;

  void attach(AssistantChatHost host) {
    _host = host;
    _unreadBackgroundResult = false;
  }

  /// 从首页等外部入口重新进入聊天页前，仅保留进行中、待确认、未读后台结果或未发草稿的会话。
  void prepareEntry() {
    if (_disposed || _host != null || shouldResume) return;
    if (turns.isEmpty &&
        restored.isEmpty &&
        conversationId == null &&
        title == null &&
        draft.isEmpty) {
      return;
    }
    reset();
  }

  void detach(AssistantChatHost host) {
    if (identical(_host, host)) _host = null;
  }

  /// 同号重认证热切服务：若正在等待本次重认证续接，则保留会话；否则终止旧流。
  void rebind(AiService next) {
    if (_disposed || identical(_service, next)) return;
    _service = next;
    turns.lastOrNull?.task?.clearReasoning();
    replacing = false;
    final task = active?.task;
    final login = task?.login;
    if (task != null && login != null && login.continuesWith(next)) {
      task.login = null;
    } else {
      unawaited(stop());
      agendaSession = Object();
    }
    notifyListeners();
  }

  /// 独立挂载页面切换服务实例时彻底重置状态。
  void replaceService(AiService next) {
    if (_disposed || identical(_service, next)) return;
    _service = next;
    reset();
  }

  void reset({String draft = ''}) {
    if (_disposed) return;
    cancel();
    _releaseOwnedFiles();
    sessionKey++;
    conversationId = null;
    title = null;
    preview = null;
    indices.clear();
    agendaSession = Object();
    turns.clear();
    this.draft = draft;
    _unreadBackgroundResult = false;
    notifyListeners();
  }

  void restoreHistory(AiConversation item, AiPreview nextPreview) {
    if (_disposed) return;
    cancel();
    _releaseOwnedFiles();
    sessionKey++;
    turns.clear();
    indices.clear();
    agendaSession = Object();
    conversationId = item.id;
    title = item.title;
    preview = nextPreview;
    for (final (index, message) in restored.indexed) {
      if (!message.fromUser) indices[index] = indices.length;
    }
    draft = '';
    _unreadBackgroundResult = false;
    notifyListeners();
  }

  void applyHistoryUpdate(AiConversation? item) {
    if (_disposed) return;
    if (item == null) {
      reset();
    } else {
      title = item.title;
      notifyListeners();
    }
  }

  Future<bool> supersedeActive() async {
    final activeTurn = active;
    if (activeTurn == null || _disposed) return true;
    final currentService = _service;
    replacing = true;
    notifyListeners();
    try {
      final preserved = activeTurn.control.supersede();
      if (preserved) {
        title ??= aiConversationTitle(
          activeTurn.prompt,
          imageCount: activeTurn.images.length,
          fileCount: activeTurn.files.length,
        );
      }
      await stop();
      return !_disposed && identical(currentService, _service);
    } on Object {
      if (!_disposed && identical(currentService, _service)) {
        _host?.onSupersedeFailed();
      }
      return false;
    } finally {
      if (!_disposed && identical(currentService, _service)) {
        replacing = false;
        notifyListeners();
      }
    }
  }

  Future<void> startTurn(
    AiModelProfile profile,
    String prompt,
    List<AiImageAttachment> images, {
    List<BhpanLocalFile> files = const [],
    bool webSearch = true,
    required bool hasTaskLogin,
  }) async {
    if (_disposed) return;
    final currentService = _service;
    retainLocalFiles(files);
    final turn = AiChatTurn(
      prompt,
      profile,
      AiToolProgress(),
      images: List.unmodifiable(images),
      files: List.unmodifiable([for (final file in files) file.name]),
      dedicated: images.isNotEmpty || files.isNotEmpty,
    );
    final tools = _turnTools(turn, currentService, hasTaskLogin: hasTaskLogin);
    draft = '';
    turns.lastOrNull?.task?.clearReasoning();
    active = turn;
    _turnWatch = null;
    turns.add(turn);
    notifyListeners();
    try {
      if (conversationId == null) {
        final nextTitle = aiConversationTitle(
          turn.prompt,
          imageCount: turn.images.length,
          fileCount: turn.files.length,
        );
        final id = await currentService.createConversation(
          nextTitle,
          serviceId: profile.id,
        );
        if (_disposed ||
            active != turn ||
            !identical(_service, currentService)) {
          return;
        }
        conversationId = id;
      }
      _turnWatch = Stopwatch()..start();
      _subscription = currentService
          .chat(
            prompt,
            images: images,
            files: files,
            webSearch: webSearch,
            expectedProfile: profile,
            conversationId: conversationId!,
            tools: tools,
          )
          .listen(
            (chunk) {
              if (_disposed || active != turn) return;
              turn.explanation.write(chunk);
              chunks.value++;
            },
            onError: (Object error) => _finish(turn, error),
            onDone: () => _finish(turn),
            cancelOnError: true,
          );
    } on Object catch (error) {
      _finish(turn, error);
    }
  }

  bool consumePending(AiChatTurn turn, AiTaskEvent step, VoidCallback respond) {
    final task = turn.task;
    if (_disposed ||
        active != turn ||
        task == null ||
        !identical(task.pending, step)) {
      return false;
    }
    task.pending = null;
    task.phase = AiTaskPhase.running;
    notifyListeners();
    respond();
    return true;
  }

  void _onTask(
    AiChatTurn turn,
    AiTaskEvent event, {
    required bool hasTaskLogin,
  }) {
    if (_disposed || active != turn) return;
    final task = turn.task ??= ChatTaskView();
    if (task.finish != null) return;
    if (event is AiTextReset) {
      turn.explanation.clear();
      chunks.value++;
    }
    task.receive(event);
    if (event is AiTaskAuthentication && !hasTaskLogin) {
      task.pending = null;
      task.loginError = '请返回账号页重新登录，再核对已有结果。';
    }
    notifyListeners();
    if (event is AiTaskAuthentication && !hasTaskLogin) {
      event.cancel();
    }
  }

  void _activity(AiChatTurn turn, AiActivity activity, AiPhase phase) {
    if (_disposed || active != turn) return;
    if (activity == AiActivity.assistant) {
      if (phase == AiPhase.cancelled) {
        turn.task?.clearReasoning();
        notifyListeners();
      }
      return;
    }
    turn.tools.record(activity, phase);
    if (phase == AiPhase.submitting ||
        phase == AiPhase.applied ||
        phase == AiPhase.unknown ||
        phase == AiPhase.saved ||
        phase == AiPhase.forgotten) {
      turn.effectStarted = true;
    }
    notifyListeners();
  }

  AiTurnTools _turnTools(
    AiChatTurn turn,
    AiService currentService, {
    required bool hasTaskLogin,
  }) {
    bool isActive() =>
        !_disposed && active == turn && identical(_service, currentService);
    void event(AiActivity activity, AiPhase phase) =>
        _activity(turn, activity, phase);
    AiBusinessInteraction? resolveBusiness() => isActive()
        ? _host?.buildBusinessInteraction(turn, currentService)
        : null;
    final hostActions = _host?.hasDevice == true
        ? _AttachedHostActions(
            () => isActive()
                ? _host?.buildHostActions(turn, currentService, isActive, event)
                : null,
          )
        : null;

    return AiTurnTools(
      onEvent: event,
      onBusiness: () => _attachedBusinessInteraction(resolveBusiness),
      onTask: (e) => _onTask(turn, e, hasTaskLogin: hasTaskLogin),
      control: turn.control,
      agenda: AiAgendaTurn(session: agendaSession, number: ++_number),
      hostActions: hostActions,
      onCard: (card) {
        if (!_disposed && active == turn) {
          turn.tools.receivedCard = true;
          turn.cards.add(card);
          notifyListeners();
        }
      },
    );
  }

  void _finish(AiChatTurn turn, [Object? error]) {
    if (_disposed || active != turn) return;
    final watch = _turnWatch;
    _turnWatch = null;
    final task = turn.task;
    turn.close();
    active = null;
    _subscription = null;
    if (error != null) {
      turn.error = turn.blocksReplay
          ? '连接中断，请核对业务结果，不要重复提交。'
          : error is AiException
          ? error.message
          : '回答中断。';
      turn.errorIssueId = error is AiException ? error.issueId : null;
    } else if (!turn.delivered) {
      turn.error = turn.blocksReplay ? '请先核对业务结果，不要重复提交。' : '没有收到回答，请重新提问';
      turn.errorIssueId = null;
    } else if (task == null || task.finish?.historySaved == true) {
      title ??= aiConversationTitle(
        turn.prompt,
        imageCount: turn.images.length,
        fileCount: turn.files.length,
      );
    }
    if (turn.blocksReplay && task?.finish?.historySaved != false) {
      title ??= aiConversationTitle(
        turn.prompt,
        imageCount: turn.images.length,
        fileCount: turn.files.length,
      );
    }
    if (title == null) conversationId = null;
    if (_host == null) _unreadBackgroundResult = true;
    if (watch != null) {
      onTurnFinished?.call(
        elapsed: watch.elapsed,
        empty: error == null && !turn.delivered,
        error: error,
      );
    }
    notifyListeners();
    final destination = turn.destination;
    turn.destination = null;
    if (destination != null && turn.error == null) {
      _host?.onTurnNavigation(turn, destination);
    }
  }

  Future<void>? cancel() {
    if (title == null) conversationId = null;
    final subscription = _subscription;
    active?.task?.clearReasoning();
    active?.close();
    active = null;
    _turnWatch = null;
    _subscription = null;
    return subscription?.cancel();
  }

  Future<void> stop() async {
    final turn = active;
    if (turn == null) return;
    if (turn.blocksReplay) {
      title ??= aiConversationTitle(
        turn.prompt,
        imageCount: turn.images.length,
        fileCount: turn.files.length,
      );
    }
    final cancelled = cancel();
    turn.stopped = true;
    notifyListeners();
    await cancelled;
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _host = null;
    cancel();
    _releaseOwnedFiles();
    chunks.dispose();
    super.dispose();
  }
}

AiBusinessInteraction _attachedBusinessInteraction(
  AiBusinessInteraction? Function() resolve,
) => AiBusinessInteraction(
  choose: (request) async => (await resolve()?.choose(request)),
  confirm: (operation, target) async =>
      await resolve()?.confirm(operation, target) ?? false,
  dismiss: () => resolve()?.dismiss?.call(),
  reason: (target) async => await resolve()?.reason?.call(target),
  scan: (target, check) async => await resolve()?.scan?.call(target, check),
  sport: (items) async => await resolve()?.sport?.call(items),
  venue: (form) async => await resolve()?.venue?.call(form),
  hangzhou: (form) async => await resolve()?.hangzhou?.call(form),
);

final class _AttachedHostActions implements AssistantHostActions {
  _AttachedHostActions(this._resolve);

  final AssistantHostActions? Function() _resolve;

  @override
  Future<AssistantAction?> openPage(String page) async =>
      _resolve()?.openPage(page);

  @override
  Future<AssistantAction?> updateSetting(String setting, String value) async =>
      _resolve()?.updateSetting(setting, value);

  @override
  Future<AssistantAction?> exportIcs(
    String? from,
    String? through,
    bool? includeCompleted,
  ) async => _resolve()?.exportIcs(from, through, includeCompleted);

  @override
  Future<AssistantAction?> openLiveOrReplay(
    String course,
    String? session, {
    required bool replay,
  }) async => _resolve()?.openLiveOrReplay(course, session, replay: replay);
}
