import 'dart:async';

import 'package:clock/clock.dart';
import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_platform/shared_accounts.dart';

import '../bridge/agenda/models.dart';

/// 对外只交付展示配置，密钥从当前账号安全存储直接交给本轮模型。
final class AccountAssistant implements AiService {
  AccountAssistant(this._store, {this.open = BridgeAiTurn.open});
  final AiProfileStore _store;
  final Future<BridgeAiTurn> Function({
    required String baseUrl,
    required String model,
    required String apiKey,
  })
  open;
  final _turns = <BridgeAiTurn>{};
  int _revision = 0;
  bool _closed = false;

  void _cancel() {
    _revision++;
    for (final turn in _turns) {
      turn.cancel();
    }
  }

  void dispose() {
    if (_closed) return;
    _closed = true;
    _cancel();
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

  Future<BridgeAiTurn> _begin({AiModelProfile? test, String? apiKey}) async {
    final revision = _revision;
    final profiles = await _access(_store.load);
    final saved = test == null
        ? profiles.firstOrNull
        : profiles.where((p) => p.id == test.id).firstOrNull;
    if (test == null && saved == null) throw const AiException('请先添加模型服务');
    final address = test?.baseUrl ?? saved!.baseUrl;
    final key =
        apiKey?.trim() ?? (saved?.baseUrl == address ? saved?.apiKey : null);
    if (key == null ||
        key.isEmpty ||
        (saved != null && saved.baseUrl != address && key == saved.apiKey)) {
      throw const AiException('请为当前服务地址输入新的 API 密钥');
    }
    final turn = await open(
      baseUrl: address,
      model: test?.model ?? saved!.model,
      apiKey: key,
    );
    if (_closed || revision != _revision) {
      turn.dispose();
      throw const AiException('账号或模型服务已变更');
    }
    _turns.add(turn);
    return turn;
  }

  void _release(BridgeAiTurn? turn) {
    if (turn != null && _turns.remove(turn)) turn.dispose();
  }

  @override
  Future<void> test(AiModelProfile profile, String? apiKey) async {
    final revision = _revision;
    BridgeAiTurn? turn;
    try {
      turn = await _begin(test: profile, apiKey: apiKey);
      await _reply(turn, '请只回复数字 1。').drain<void>();
      _check(revision);
    } on Object catch (e) {
      throw _safe(e);
    } finally {
      _release(turn);
    }
  }

  @override
  Future<AgendaContent> draft(String notice) async {
    final revision = _revision;
    BridgeAiTurn? turn;
    try {
      turn = await _begin();
      final result = await turn.draft(
        notice: notice,
        now: toAgendaTime(agendaTime(campusDate(clock.now()))),
      );
      _check(revision);
      return fromAgendaContent(result);
    } on Object catch (e) {
      throw _safe(e);
    } finally {
      _release(turn);
    }
  }

  @override
  Stream<String> chat(String prompt) {
    final revision = _revision;
    BridgeAiTurn? turn;
    late final StreamController<String> output;
    Future<void> start() async {
      try {
        _check(revision);
        final active = turn = await _begin();
        if (!output.hasListener) return;
        await for (final text in _reply(active, prompt)) {
          if (_closed || revision != _revision || !output.hasListener) break;
          output.add(text);
        }
      } on Object catch (e) {
        if (!_closed && output.hasListener) output.addError(_safe(e));
      } finally {
        _release(turn);
        turn = null;
        await output.close();
      }
    }

    output = StreamController(onListen: start, onCancel: () => turn?.cancel());
    return output.stream;
  }
}

Stream<String> _reply(BridgeAiTurn turn, String prompt) =>
    turn.chat(prompt: prompt).map((chunk) {
      if (chunk.failure case final failure?)
        throw BridgeAiError(failure: failure);
      return chunk.text;
    });

AiException _safe(Object error) {
  if (error is AiException) return error;
  final failure = error is BridgeAiError ? error.failure : null;
  return AiException(switch (failure) {
    BridgeAiFailure.authentication => '模型服务拒绝访问，请检查 API 密钥',
    BridgeAiFailure.rateLimited => '模型服务已限流或额度不足',
    BridgeAiFailure.configuration => '请检查服务地址、模型名和接口兼容性',
    BridgeAiFailure.incompleteAgenda => '请一次输入一项，补全日期和起止时间',
    BridgeAiFailure.invalidResponse => '模型未返回可用内容，请检查模型是否支持所需功能',
    BridgeAiFailure.cancelled => '本次请求已取消',
    BridgeAiFailure.unavailable || null => '无法连接模型服务，请检查网络和服务地址',
  });
}
