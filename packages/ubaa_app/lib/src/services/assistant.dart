import 'dart:async';

import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/shared_accounts.dart';

import '../bridge/agenda/models.dart';
import '../store/resource_store.dart';
import 'assistant_business.dart';
import 'assistant_campus.dart';
import 'assistant_failure.dart';
import 'assistant_memories.dart';
import 'assistant_profiles.dart';
import '../bridge/agenda/live_agenda_backend.dart';
import 'assistant_history.dart';
import 'assistant_chat.dart';
import 'assistant_probe.dart';

/// 对外只交付展示配置，密钥从当前账号安全存储直接交给本轮模型。
final class AccountAssistant implements AssistantChatOwner, AiHistoryActions {
  AccountAssistant(
    this._store, {
    required this.configDir,
    this.campus,
    this.resources,
    this.business,
    this.open = openAssistantTurn,
    this.openAgent = openAgentSession,
    this.models = listAssistantModels,
    this.openHistory = BridgeAiHistory.open,
    this.openMemories = openAccountMemories,
    this.onMemoriesChanged,
    this.onHistoryChanged,
    this.onFlushHistory,
    this.onFetchConversationChunks,
  });
  final String configDir;
  final AssistantCampus? campus;
  @override
  final ResourceStore? resources;
  @override
  final AssistantBusiness? business;
  final void Function()? onMemoriesChanged;
  final void Function()? onHistoryChanged;
  final Future<void> Function()? onFlushHistory;
  final Future<int> Function(String conversationId)? onFetchConversationChunks;
  final Future<BridgeAiMemories> Function({required BridgeAiHistory history})
  openMemories;
  @override
  late final AccountMemories memories = AccountMemories(
    withMemories,
    onChanged: onMemoriesChanged,
  );

  final Future<BridgeAiHistory> Function({
    required String configDir,
    required String accountId,
    required List<int> accountKey,
  })
  openHistory;

  BridgeAiHistory? _history;
  final AiProfileStore _store;
  final AssistantOpen open;
  @override
  final OpenAgent openAgent;
  final AssistantModels models;
  late final _connections = AssistantConnections(
    _store,
    open,
    models,
    _access,
    () => _revision,
  );
  late final _chat = AssistantChat(this, _store, _database, () => _closed);
  int _revision = 0;

  bool waitingForAuthentication(AiTaskAuthentication request) =>
      _chat.waitingFor(request);

  void completeTaskAuthentication(
    AiTaskAuthentication request,
    AccountAssistant next,
  ) => _chat.authenticated(request, next._chat);

  bool _closed = false;
  bool _pendingCancelled = false;
  final _openingHistory = <Future<void>>{};
  final _pendingHistoryOps = <Future<void>>{};
  Future<void>? _closing;

  void _cancel() {
    _revision++;
    _connections.cancel();
    _chat.reset();
  }

  void stopAcceptingRequests() => _closed = true;

  void cancelPending() {
    if (_pendingCancelled) return;
    _pendingCancelled = true;
    stopAcceptingRequests();
    _cancel();
    _history?.revoke();
    memories.dispose();
  }

  Future<void> close() => _closing ??= _close();

  Future<void> _close() async {
    cancelPending();
    while (true) {
      await _chat.close();
      final pending = <Future<void>>[..._openingHistory, ..._pendingHistoryOps];
      if (pending.isEmpty) break;
      await Future.wait(pending);
    }
    _history?.dispose();
    _history = null;
  }

  void dispose() {
    cancelPending();
    _history?.dispose();
    _history = null;
  }

  void _check(int revision) {
    if (_closed || revision != _revision) throw const AiException('账号或模型服务已变更');
  }

  Future<T> _access<T>(Future<T> Function() read) async {
    final revision = _revision;
    _check(revision);
    try {
      final result = await read();
      _check(revision);
      return result;
    } on LocalAccountConflict {
      throw const AiException('账号已变更，请重新打开助手');
    } on SecureMaterialException {
      throw const AiException('无法访问模型配置，请检查系统安全存储');
    }
  }

  @override
  Future<List<AiModelProfile>> profiles() async =>
      (await _access(_store.load)).map(displayProfile).toList();

  @override
  Future<void> save(AiModelProfile profile, String? apiKey) async {
    await _access(() => _store.save(storedProfile(profile, apiKey)));
    _cancel();
  }

  @override
  Future<void> select(String id) async {
    await _access(() => _store.select(id));
    _cancel();
  }

  @override
  Future<void> delete(String id) async {
    await _access(() => _store.delete(id));
    _cancel();
  }

  Future<void> _validateOwner(int revision) async {
    _check(revision);
    await _access(_store.validateOwner);
  }

  /// 供统一云同步服务复用当前账号的 `BridgeAiHistory` 句柄（避免双开 SQLite）。
  Future<BridgeAiHistory?> openHistoryForSync() async {
    if (_closed) return null;
    try {
      return await _database();
    } on Object {
      return null;
    }
  }

  /// 查询指定对话是否存在尚未下载的远端加密分块。
  Future<bool> hasUndownloadedChunks(String conversationId) =>
      _saved((db) => db.hasUndownloadedChunks(conversationId: conversationId));

  /// 离开对话页时立即冲刷挂起的 AI 对话历史防抖同步。
  Future<void> flushHistorySync() async {
    await onFlushHistory?.call();
  }

  Future<BridgeAiHistory> _database() async {
    final revision = _revision;
    await _validateOwner(revision);
    if (_history case final db?) return db;
    final opening = _openAndStoreHistory(revision);
    late final Future<void> tracked;
    tracked = opening
        .then<void>((_) {}, onError: (Object _) {})
        .whenComplete(() => _openingHistory.remove(tracked));
    _openingHistory.add(tracked);
    unawaited(tracked);
    return opening;
  }

  Future<BridgeAiHistory> _openAndStoreHistory(int revision) async {
    final key = await _store.box.key();
    final BridgeAiHistory db;
    try {
      db = await openHistory(
        configDir: configDir,
        accountId: _store.accountId,
        accountKey: key,
      );
    } finally {
      key.fillRange(0, key.length, 0);
    }
    try {
      await _validateOwner(revision);
    } on Object {
      db.dispose();
      rethrow;
    }
    if (_closed || revision != _revision) {
      db.dispose();
      throw const AiException('账号或模型服务已变更');
    }
    if (_history != null) {
      db.dispose();
      return _history!;
    }
    return _history = db;
  }

  Future<T> _saved<T>(Future<T> Function(BridgeAiHistory) action) {
    final future = _runSaved(action);
    late final Future<void> tracked;
    tracked = future
        .then<void>((_) {}, onError: (Object _) {})
        .whenComplete(() => _pendingHistoryOps.remove(tracked));
    _pendingHistoryOps.add(tracked);
    unawaited(tracked);
    return future;
  }

  Future<T> _runSaved<T>(Future<T> Function(BridgeAiHistory) action) async {
    final revision = _revision;
    try {
      final db = await _database();
      _check(revision);
      final result = await action(db);
      await _validateOwner(revision);
      return result;
    } on Object catch (e) {
      throw assistantFailure(e);
    }
  }

  /// 按账号借用记忆句柄，仅在回调期间有效。
  @override
  Future<T> withMemories<T>(Future<T> Function(BridgeAiMemories) action) =>
      _saved((history) async {
        final revision = _revision;
        try {
          await _store.validateOwner();
          _check(revision);
          final handle = await openMemories(history: history);
          try {
            await _validateOwner(revision);
            return await action(handle);
          } finally {
            handle.dispose();
          }
        } on AiException {
          rethrow;
        } on LocalAccountConflict {
          throw const AiException('账号已变更，请重新打开助手');
        } on Object {
          throw const AiException('无法访问个人记忆，请检查账号和本机安全存储后重试');
        }
      });

  @override
  Future<List<AiConversation>> conversations() => _saved(
    (db) async => [
      for (final row in await db.list())
        AiConversation(
          id: row.id,
          serviceId: row.service,
          title: row.title,
          updatedAt: DateTime.fromMillisecondsSinceEpoch(
            row.updatedAtMs.toInt(),
          ),
        ),
    ],
  );

  @override
  Future<String> createConversation(
    String title, {
    required String serviceId,
  }) => _saved((db) async {
    await _checkTitle(title);
    return db.create(service: serviceId, title: title);
  });

  @override
  Future<AiPreview> messages(String id) => _saved((db) async {
    if (onFetchConversationChunks case final fetch?) {
      try {
        if (await db.hasUndownloadedChunks(conversationId: id)) {
          await fetch(id);
        }
      } on Object {
        // 按需拉取失败时仍保留展示本机已有消息。
      }
    }
    final data = await db.messages(id: id);
    return (
      revision: data.revision.toInt(),
      messages: [
        for (final msg in data.messages)
          AiMessage(
            text: msg.text,
            fromUser: msg.fromUser,
            cards: msg.fromUser
                ? const []
                : List<AiHistoryCard>.unmodifiable(
                    msg.cards.map(projectHistoryCard),
                  ),
          ),
      ],
    );
  });

  @override
  Future<AgendaItem> recheckHistoryItem(
    AiHistoryCardKey key, {
    required AiModelProfile expectedProfile,
  }) => _saved((db) async {
    final revision = _revision;
    final bound = await _store.loadBound();
    _check(revision);
    final active = bound.profiles.firstOrNull;
    if (active == null ||
        !active.consentConfirmed ||
        !displayProfile(active).matchesTask(expectedProfile)) {
      throw const AiException('模型服务已变更，请重新开始任务');
    }
    final backend = campus?.client.agendaBackend;
    if (backend is! LiveAgendaBackend ||
        backend.openAccountId != _store.accountId ||
        backend.openStore == null)
      throw const AiException('请先打开本账号日历');
    BridgeAgentHistoryTurn? history;
    try {
      history = await db.beginAgent(
        account: _store.accountId,
        service: expectedProfile.id,
        id: key.conversationId,
      );
      return fromAgendaItem(
        await history.recheck(
          key: BridgeAiHistoryCardKey(
            revision: key.revision,
            turn: key.turn,
            card: key.card,
          ),
          agenda: backend.openStore!,
        ),
      );
    } finally {
      history?.dispose();
    }
  });
  @override
  Future<List<String>> searchMessages(String query) =>
      _saved((db) => db.searchMessages(query: query));

  @override
  Future<void> renameConversation(String id, String title) =>
      _saved((db) async {
        await _checkTitle(title);
        await db.rename(id: id, title: title);
        onHistoryChanged?.call();
      });

  @override
  Future<void> deleteConversation(String id) => _saved((db) async {
    await db.delete(id: id);
    onHistoryChanged?.call();
  });

  @override
  Future<void> clearConversations() => _saved((db) async {
    await db.clear();
    onHistoryChanged?.call();
  });

  @override
  Future<void> clearLocalData() async {
    _cancel();
    final revision = _revision;
    await withMemories((h) => h.clearLocalData());
    _check(revision);
    await _access(_store.clear);
    _cancel();
  }

  Future<void> _checkTitle(String title) async {
    final revision = _revision;
    try {
      checkProfileKeys(await _store.load(), [title]);
      _check(revision);
    } on SecureMaterialException {
      // 配置损坏不能锁住本机历史，标题仍由 Rust 检查常见凭据格式。
      await _validateOwner(revision);
    }
  }

  @override
  Future<AiCapabilities> test(
    AiModelProfile profile,
    String? apiKey, {
    AiRequestCancellation? cancellation,
  }) => _connections.test(profile, apiKey, cancellation: cancellation);
  @override
  Future<List<String>> listModels(
    AiModelProfile profile,
    String? apiKey, {
    AiRequestCancellation? cancellation,
  }) => _connections.listModels(profile, apiKey, cancellation: cancellation);

  @override
  Stream<String> chat(
    String prompt, {
    List<AiImageAttachment> images = const [],
    List<BhpanLocalFile> files = const [],
    bool webSearch = true,
    required AiModelProfile expectedProfile,
    required String conversationId,
    required AiTurnTools tools,
  }) => _chat
      .send(
        prompt,
        expectedProfile,
        conversationId,
        tools,
        images,
        files: files,
        webSearch: webSearch,
      )
      .transform(
        StreamTransformer<String, String>.fromHandlers(
          handleDone: (sink) {
            onHistoryChanged?.call();
            sink.close();
          },
        ),
      );
}
