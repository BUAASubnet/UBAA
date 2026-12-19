import 'dart:async';
import 'dart:typed_data';

import 'package:clock/clock.dart';
import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_platform/shared_accounts.dart';

import '../bridge/agenda/models.dart';
import '../bridge/features/spoc/recording.dart';
import '../session/account_lifecycle.dart' show captureNativeAccount;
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

part 'assistant_recording.dart';
part 'assistant_sync.dart';

/// 对外只交付展示配置，密钥从当前账号安全存储直接交给本轮模型。
final class AccountAssistant
    implements AssistantChatOwner, AiHistoryActions, RecordingStudyService {
  AccountAssistant(
    this._store, {
    required this.configDir,
    this.campus,
    this.resources,
    this.syncClient,
    this.openSync = BridgeAiSync.open,
    this.business,
    this.checkInput = bridgeAiSensitiveInput,
    this.open = openAssistantTurn,
    this.capture = captureNativeAccount,
    this.openAgent = openAgentSession,
    this.models = listAssistantModels,
    this.openHistory = BridgeAiHistory.open,
    this.openMemories = openAccountMemories,
  });
  final bool Function({required String text}) checkInput;
  final String configDir;
  final AssistantCampus? campus;
  @override
  final ResourceStore? resources;
  final BridgeClient Function(String alias)? syncClient;
  final Future<BridgeAiSync> Function({
    required BridgeAiMemories memories,
    required String accountId,
    required String owner,
    String? code,
  })
  openSync;
  @override
  late final AiSyncService sync = _AccountSync(this);

  @override
  final AssistantBusiness? business;
  final Future<BridgeAiMemories> Function({
    required SharedAccountBinding binding,
    required BridgeAiHistory history,
    required Uint8List accountKey,
  })
  openMemories;
  @override
  late final AccountMemories memories = AccountMemories(withMemories);

  final Future<BridgeAiHistory> Function({
    required String configDir,
    required String accountId,
  })
  openHistory;

  BridgeAiHistory? _history;
  final AiProfileStore _store;
  final AssistantOpen open;
  @override
  final Future<BridgeSharedAccount> Function(SharedAccountBinding) capture;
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
  final _turns = <BridgeAiTurn>{};
  int _revision = 0;

  bool waitingForAuthentication(AiTaskAuthentication request) =>
      _chat.waitingFor(request);

  void completeTaskAuthentication(
    AiTaskAuthentication request,
    AccountAssistant next,
  ) => _chat.authenticated(request, next._chat);

  bool _closed = false;

  final _recordingChanges = StreamController<void>.broadcast();
  @override
  Stream<void> get recordingInvalidated => _recordingChanges.stream;

  @override
  Stream<RecordingStudyReply> askRecording(
    RecordingStudyRequest request, {
    required AiModelProfile expectedProfile,
  }) => _recordingTurn(
    this,
    expectedProfile,
    (t) => t.studyPage(request),
    input: request.prompt,
  );

  @override
  Stream<String> recognizeSlide(
    Uint8List png, {
    required AiModelProfile expectedProfile,
  }) => _recordingTurn(this, expectedProfile, (t) => t.recognizePage(png));

  void _cancel() {
    if (!_recordingChanges.isClosed) _recordingChanges.add(null);
    _revision++;
    _connections.cancel();

    resetTemporary();
    for (final turn in _turns) {
      turn.cancel();
    }
  }

  void stopAcceptingRequests() => _closed = true;

  void cancelPending() {
    if (_recordingChanges.isClosed) return;
    stopAcceptingRequests();
    _cancel();
    unawaited(_recordingChanges.close());
  }

  void dispose() {
    cancelPending();
    memories.dispose();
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

  Future<BridgeAiHistory> _database() async {
    final revision = _revision;
    await _validateOwner(revision);
    if (_history case final db?) return db;
    final db = await openHistory(
      configDir: configDir,
      accountId: _store.accountId,
    );
    try {
      await _validateOwner(revision);
    } on Object {
      db.dispose();
      rethrow;
    }
    if (_history != null) {
      db.dispose();
      return _history!;
    }
    return _history = db;
  }

  Future<T> _saved<T>(Future<T> Function(BridgeAiHistory) action) async {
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

  /// 按账号借用记忆句柄，仅在回调期间有效。普通历史和临时对话不走此路径。
  Future<T> withMemories<T>(Future<T> Function(BridgeAiMemories) action) =>
      _saved((history) async {
        final revision = _revision;
        try {
          final handle = await _store.withMemoryKey((binding, key) {
            _check(revision);
            return openMemories(
              history: history,
              binding: binding,
              accountKey: key,
            );
          });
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
    final bound = await _store.loadBound();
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
    final scope = await captureNativeAccount(bound.binding);
    BridgeAgentHistoryTurn? history;
    try {
      history = await db.beginAgent(
        scope: scope,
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
      scope.dispose();
    }
  });
  @override
  Future<List<String>> searchMessages(String query) =>
      _saved((db) => db.searchMessages(query: query));

  @override
  Future<void> renameConversation(String id, String title) =>
      _saved((db) async {
        await _checkTitle(title);
        return db.rename(id: id, title: title);
      });

  @override
  Future<void> deleteConversation(String id) =>
      _saved((db) => db.delete(id: id));

  @override
  Future<void> clearConversations() => _saved((db) => db.clear());

  @override
  Future<void> clearLocalData() async {
    _cancel();
    final revision = _revision;
    // 同一事务解除本机同步并清除对话和记忆，保留云盘快照与同步密钥。
    await withMemories((h) => h.clearLocalData());
    memories.notifyChanged();
    _check(revision);
    await _access(_store.clear);
    _cancel();
  }

  @override
  void resetTemporary() => _chat.reset();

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

  Future<ActiveAssistantTurn> _begin({
    required AiModelProfile expectedProfile,
    String? input,
  }) async {
    final active = await _connections.begin(
      expectedProfile: expectedProfile,
      input: input,
    );
    _turns.add(active.turn);
    return active;
  }

  void _release(BridgeAiTurn? turn) {
    if (turn != null && _turns.remove(turn)) turn.dispose();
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
  bool sensitiveInput(String text) => checkInput(text: text);

  @override
  Future<AgendaContent> draft(
    String notice, {
    required AiModelProfile expectedProfile,
  }) async {
    final revision = _revision;
    BridgeAiTurn? turn;
    try {
      turn = (await _begin(
        expectedProfile: expectedProfile,
        input: notice,
      )).turn;
      final result = await turn.draft(
        notice: notice,
        now: toAgendaTime(agendaTime(campusDate(clock.now()))),
      );
      await _validateOwner(revision);
      return fromAgendaContent(result);
    } on Object catch (e) {
      throw assistantFailure(e);
    } finally {
      _release(turn);
    }
  }

  @override
  Stream<String> chat(
    String prompt, {
    required AiModelProfile expectedProfile,
    String? conversationId,
    required AiTurnTools tools,
  }) => _chat.send(prompt, expectedProfile, conversationId, tools);
}
