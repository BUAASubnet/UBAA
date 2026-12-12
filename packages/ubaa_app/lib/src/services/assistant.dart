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
import 'assistant_agenda.dart';
import 'assistant_business.dart';
import 'assistant_campus.dart';
import 'assistant_memories.dart';
import 'assistant_records.dart';
import 'business/request.dart';
import 'records/intent.dart';

part 'assistant_recording.dart';
part 'assistant_sync.dart';

typedef _ActiveTurn = ({BridgeAiTurn turn, String service, bool campusAccess});

Future<BridgeAiTurn> _openTurn({
  required SharedAccountBinding binding,
  required String baseUrl,
  required String model,
  required String apiKey,
}) async {
  final scope = await captureNativeAccount(binding);
  try {
    return await BridgeAiTurn.open(
      scope: scope,
      baseUrl: baseUrl,
      model: model,
      apiKey: apiKey,
    );
  } finally {
    scope.dispose();
  }
}

/// 对外只交付展示配置，密钥从当前账号安全存储直接交给本轮模型。
final class AccountAssistant implements AiService, RecordingStudyService {
  AccountAssistant(
    this._store, {
    required this.configDir,
    this.campus,
    this.resources,
    this.syncClient,
    this.openSync = BridgeAiSync.open,
    this.records,
    this.business,
    this.open = _openTurn,
    this.openHistory = BridgeAiHistory.open,
    this.openMemories = openAccountMemories,
    this.temporary = BridgeAiConversation.temporary,
  });
  final String configDir;
  final AssistantCampus? campus;
  final ResourceStore? resources;
  BridgeAiConversation? _savedPage;
  ({Object session, String id, String service})? _savedKey;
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
  final AssistantRecords? records;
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
  final BridgeAiConversation Function() temporary;
  BridgeAiHistory? _history;
  BridgeAiConversation? _page;
  ({Object? session, String service})? _temporaryKey;
  final AiProfileStore _store;
  final Future<BridgeAiTurn> Function({
    required SharedAccountBinding binding,
    required String baseUrl,
    required String model,
    required String apiKey,
  })
  open;
  final _turns = <BridgeAiTurn>{};
  final _businessDialogs = Map<BridgeAiTurn, AiBusinessInteraction>.identity();
  int _revision = 0;
  bool _closed = false;

  final _recordingChanges = StreamController<void>.broadcast();
  @override
  Stream<void> get recordingInvalidated => _recordingChanges.stream;

  @override
  Stream<RecordingStudyReply> askRecording(
    RecordingStudyRequest request, {
    required AiModelProfile expectedProfile,
  }) => _recordingTurn(this, expectedProfile, (t) => t.studyPage(request));

  @override
  Stream<String> recognizeSlide(
    Uint8List png, {
    required AiModelProfile expectedProfile,
  }) => _recordingTurn(this, expectedProfile, (t) => t.recognizePage(png));

  void _cancel() {
    if (!_recordingChanges.isClosed) _recordingChanges.add(null);
    _revision++;
    _dropSavedPage();
    for (final dialog in _businessDialogs.values.toList()) {
      dialog.dismiss?.call();
    }
    _businessDialogs.clear();
    resetTemporary();
    for (final turn in _turns) {
      turn.cancel();
    }
  }

  void dispose() {
    if (_closed) return;
    _closed = true;
    _cancel();
    unawaited(_recordingChanges.close());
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
  Future<List<AiModelProfile>> profiles() async => [
    for (final p in await _access(_store.load))
      AiModelProfile(
        id: p.id,
        name: p.name,
        baseUrl: p.baseUrl,
        model: p.model,
        fullAccess: p.fullAccess,
        campusAccess: p.campusAccess,
      ),
  ];

  @override
  Future<void> save(AiModelProfile profile, String? apiKey) async {
    await _access(
      () => _store.save(
        AiProfile(
          id: profile.id,
          name: profile.name,
          baseUrl: profile.baseUrl,
          model: profile.model,
          apiKey: apiKey ?? '',
          fullAccess: profile.fullAccess,
          campusAccess: profile.campusAccess,
        ),
      ),
    );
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
      throw _safe(e);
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
  }) => _saved((db) => db.create(service: serviceId, title: title));

  @override
  Future<AiPreview> messages(String id) => _saved((db) async {
    final data = await db.messages(id: id);
    return (
      revision: data.revision.toInt(),
      messages: [
        for (final msg in data.messages)
          AiMessage(text: msg.text, fromUser: msg.fromUser),
      ],
    );
  });

  @override
  Future<List<String>> searchMessages(String query) =>
      _saved((db) => db.searchMessages(query: query));

  @override
  Future<void> renameConversation(String id, String title) =>
      _saved((db) => db.rename(id: id, title: title));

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
    _check(revision);
    await _access(_store.clear);
    _cancel();
  }

  @override
  void resetTemporary() {
    _page?.dispose();
    _page = null;
    _temporaryKey = null;
  }

  BridgeAiConversation _temporary(String service, Object? session) {
    final key = (session: session, service: service);
    if (_temporaryKey != key) resetTemporary();
    _temporaryKey = key;
    return _page ??= temporary();
  }

  Future<_ActiveTurn> _begin({
    AiModelProfile? test,
    AiModelProfile? expectedProfile,
    String? apiKey,
  }) async {
    final revision = _revision;
    final (:profiles, :binding) = await _access(_store.loadBound);
    final saved = test == null
        ? profiles.firstOrNull
        : profiles.where((p) => p.id == test.id).firstOrNull;
    if (test == null && saved == null) throw const AiException('请先添加模型服务');
    if (expectedProfile != null &&
        (saved?.id != expectedProfile.id ||
            saved?.baseUrl != expectedProfile.baseUrl ||
            saved?.name != expectedProfile.name ||
            saved?.model != expectedProfile.model ||
            saved?.fullAccess != expectedProfile.fullAccess)) {
      throw const AiException('模型服务已变更，请重新确认接收方');
    }
    final address = test?.baseUrl ?? saved!.baseUrl;
    final key =
        apiKey?.trim() ?? (saved?.baseUrl == address ? saved?.apiKey : null);
    if (key == null ||
        key.isEmpty ||
        (saved != null && saved.baseUrl != address && key == saved.apiKey)) {
      throw const AiException('请为当前服务地址输入新的 API 密钥');
    }
    final turn = await open(
      binding: binding,
      baseUrl: address,
      model: test?.model ?? saved!.model,
      apiKey: key,
    );
    try {
      await _validateOwner(revision);
    } on Object {
      turn.dispose();
      rethrow;
    }
    _turns.add(turn);
    return (
      turn: turn,
      service: saved?.id ?? test!.id,
      campusAccess:
          saved?.campusAccess == true && expectedProfile?.campusAccess == true,
    );
  }

  void _release(BridgeAiTurn? turn) {
    if (turn != null && _turns.remove(turn)) turn.dispose();
  }

  @override
  Future<void> test(AiModelProfile profile, String? apiKey) async {
    final revision = _revision;
    BridgeAiTurn? turn;
    try {
      turn = (await _begin(test: profile, apiKey: apiKey)).turn;
      final probe = temporary();
      try {
        await assistantReply(turn, '请只回复数字 1。', probe).drain<void>();
      } finally {
        probe.dispose();
      }
      _check(revision);
    } on Object catch (e) {
      throw _safe(e);
    } finally {
      _release(turn);
    }
  }

  @override
  Future<AgendaContent> draft(
    String notice, {
    required AiModelProfile expectedProfile,
  }) async {
    final revision = _revision;
    BridgeAiTurn? turn;
    try {
      turn = (await _begin(expectedProfile: expectedProfile)).turn;
      final result = await turn.draft(
        notice: notice,
        now: toAgendaTime(agendaTime(campusDate(clock.now()))),
      );
      await _validateOwner(revision);
      return fromAgendaContent(result);
    } on Object catch (e) {
      throw _safe(e);
    } finally {
      _release(turn);
    }
  }

  Future<void> _bindReads(
    BridgeAiTurn turn,
    AiTurnTools tools,
    String prompt,
    bool persistent,
    Future<bool> Function() valid,
    bool Function() current,
  ) async {
    final selected = tools.record;
    final reader = records;
    if (selected != null && reader == null) {
      throw const AiException('本账号暂时无法读取所选资料');
    }
    if (reader != null &&
        (selected != null ||
            (!tools.campusQuery &&
                tools.recall == null &&
                requestedRecord(prompt) != null))) {
      await turn.bindRecord(
        selected: selected != null,
        read: (query) => reader.request(
          query,
          selected: selected,
          prompt: prompt,
          owner: _store.accountId,
          valid: valid,
          deliver: tools.onCard,
        ),
      );
      if (!current()) return;
    }
    if (selected != null ||
        (!tools.campusQuery && (!persistent || tools.recall != null))) {
      return;
    }
    final source = campus;
    if (source == null) {
      if (tools.campusQuery) throw const AiException('本账号暂时无法查询校园信息');
      return;
    }
    await source.bind(turn, _store.accountId, tools.campus, valid, current);
  }

  Future<void> _bindTools(
    _ActiveTurn active,
    String prompt,
    String? id,
    AiTurnTools tools,
    bool Function() current, {
    bool reads = true,
  }) async {
    final revision = _revision;
    Future<bool> valid() async {
      await _validateOwner(revision);
      return current();
    }

    final turn = active.turn;
    if (reads) {
      await _bindReads(
        turn,
        tools,
        prompt,
        active.campusAccess,
        valid,
        current,
      );
    }
    if (!current() || tools.record != null) return;
    if (id == null || tools.decide == null || tools.readOnly) return;
    try {
      await memories.bind(turn, tools, valid, current);
    } on AiException {
      if (tools.recall != null) rethrow;
      await _validateOwner(revision);
    }
  }

  void _dropSavedPage() {
    _savedPage?.dispose();
    _savedPage = null;
    _savedKey = null;
  }

  BridgeAiConversation _conversation(
    BridgeAiHistory db,
    Object? session,
    String id,
    String service,
  ) {
    if (session == null) {
      _dropSavedPage();
      return db.conversation(service: service, id: id);
    }
    final key = (session: session, id: id, service: service);
    if (_savedKey != key) _dropSavedPage();
    _savedKey = key;
    return _savedPage ??= db.conversation(service: service, id: id);
  }

  Future<BridgeAiConversation?> _chatPage(
    String service,
    String? id,
    int? authorizedRevision,
    Object? session,
    int revision,
    bool Function() current,
  ) async {
    if (id == null) {
      _dropSavedPage();
      return _temporary(service, session);
    }
    final db = await _database();
    _check(revision);
    if (!current()) return null;
    if (authorizedRevision != null) {
      try {
        await db.authorize(
          id: id,
          service: service,
          revision: authorizedRevision,
        );
      } on BridgeAiError {
        throw const AiException('对话已变化或无法保存授权，请重新预览并确认');
      }
      await _validateOwner(revision);
      if (!current()) return null;
    }
    return _conversation(db, session, id, service);
  }

  Future<String> _runBusiness(
    AiBusinessInteraction interaction,
    BridgeAiTurn turn,
    String prompt,
    AiModelProfile expectedProfile,
    bool Function() current, [
    BridgeAiBusiness? proposed,
  ]) async {
    final source = business;
    if (source == null) throw const AiException('本账号暂时无法办理业务');
    final operation = proposed ?? await turn.bindBusiness(prompt: prompt);
    if (!current()) return '已取消，未提交。';
    final decision = await turn.verifyBusiness(
      prompt: prompt,
      proposed: operation,
    );
    Future<bool> authorized() async {
      if (!current()) return false;
      try {
        final selected = (await _store.loadBound()).profiles.firstOrNull;
        return current() &&
            selected != null &&
            selected.id == expectedProfile.id &&
            selected.name == expectedProfile.name &&
            selected.model == expectedProfile.model &&
            selected.baseUrl == expectedProfile.baseUrl &&
            selected.fullAccess == expectedProfile.fullAccess;
      } on Object {
        return false;
      }
    }

    _businessDialogs[turn] = interaction;
    try {
      return await source.runVerified(
        decision,
        interaction,
        prompt: prompt,
        resources: resources,
        fullAccess: expectedProfile.fullAccess,
        current: authorized,
      );
    } finally {
      _businessDialogs.remove(turn);
    }
  }

  Future<void> _answer(
    _ActiveTurn active,
    BridgeAiConversation page,
    String prompt,
    AiModelProfile expectedProfile,
    AiTurnTools? tools,
    String? conversationId,
    StreamController<String> output,
  ) async {
    final revision = _revision;
    bool current() => !_closed && revision == _revision && output.hasListener;
    final agenda = tools?.agenda;
    final actions = agenda == null
        ? null
        : AssistantActions(
            accountId: _store.accountId,
            resources: resources,
            campus: campus,
            profiles: profiles,
            validateOwner: () => _validateOwner(revision),
            current: current,
          );
    if (actions != null) {
      final receipt = await actions.prepare(
        active.turn,
        page,
        prompt,
        expectedProfile,
        tools!,
        campusAccess: active.campusAccess,
      );
      if (!current()) return;
      if (receipt != null) {
        output.add(receipt);
        return;
      }
    }
    if (tools != null) {
      await _bindTools(active, prompt, conversationId, tools, current);
      if (!current()) return;
    }
    await for (final text in assistantReply(
      active.turn,
      prompt,
      page,
      onCard: (card) {
        if (current()) tools?.onCard(projectAiCard(card));
      },
    )) {
      if (_closed || revision != _revision || !output.hasListener) break;
      output.add(text);
    }
    if (actions != null && current()) {
      await actions.finish(
        turn: active.turn,
        page: page,
        tools: tools!,
        prompt: prompt,
        emit: output.add,
        business: (interaction, operation) => _runBusiness(
          interaction,
          active.turn,
          prompt,
          expectedProfile,
          current,
          operation,
        ),
        rebind: () => _bindTools(
          active,
          prompt,
          conversationId,
          tools,
          current,
          reads: false,
        ),
      );
    }
  }

  @override
  Stream<String> chat(
    String prompt, {
    required AiModelProfile expectedProfile,
    String? conversationId,
    int? authorizedRevision,
    AiTurnTools? tools,
  }) {
    final revision = _revision;
    BridgeAiTurn? turn;
    BridgeAiConversation? saved;
    late final StreamController<String> output;
    Future<void> start() async {
      try {
        _check(revision);
        final task = businessRequest(
          tools,
          prompt,
          conversationId,
          authorizedRevision,
        );
        final active = await _begin(expectedProfile: expectedProfile);
        turn = active.turn;
        if (!output.hasListener) return;
        bool current() =>
            !_closed && revision == _revision && output.hasListener;
        if (task != null) {
          final result = await _runBusiness(
            task,
            active.turn,
            prompt,
            expectedProfile,
            current,
          );
          if (current()) output.add(result);
          return;
        }
        final agenda = tools?.agenda;
        final page = await _chatPage(
          active.service,
          conversationId,
          authorizedRevision,
          agenda?.session,
          revision,
          current,
        );
        if (page == null) return;
        if (conversationId != null && agenda == null) saved = page;
        if (!current()) return;
        await _answer(
          active,
          page,
          prompt,
          expectedProfile,
          tools,
          conversationId,
          output,
        );
      } on Object catch (e) {
        if (!_closed && output.hasListener) output.addError(_safe(e));
      } finally {
        saved?.dispose();
        _release(turn);
        turn = null;
        await output.close();
      }
    }

    output = StreamController(
      onListen: start,
      onCancel: () {
        _businessDialogs.remove(turn)?.dismiss?.call();
        turn?.cancel();
      },
    );
    return output.stream;
  }
}

AiException _safe(Object error) {
  if (error is AiException) return error;
  final failure = error is BridgeAiError ? error.failure : null;
  return AiException(switch (failure) {
    BridgeAiFailure.authentication => '模型服务拒绝访问，请检查 API 密钥',
    BridgeAiFailure.rateLimited => '模型服务已限流或额度不足',
    BridgeAiFailure.configuration => '请检查服务地址、模型名和接口兼容性',
    BridgeAiFailure.agendaClarify =>
      '未执行。请补充标题、日期和时间，或核对要修改的事项。新建时也可以点“从通知导入”，编辑原文后核对草稿。',
    BridgeAiFailure.agendaNotPending => '这条消息已处理或正在处理，请先核对日程。',
    BridgeAiFailure.agendaHistory => '无法核对对话授权，未执行日程操作。',
    BridgeAiFailure.incompleteAgenda => '请一次输入一项，补全日期和起止时间',
    BridgeAiFailure.invalidResponse => '模型未返回可用内容，请检查模型是否支持所需功能',
    BridgeAiFailure.history => '本机历史不可用，请重试或使用临时对话',
    BridgeAiFailure.cancelled => '本次请求已取消',
    BridgeAiFailure.unavailable || null => '无法连接模型服务，请检查网络和服务地址',
  }, clarifyAgenda: failure == BridgeAiFailure.agendaClarify);
}
