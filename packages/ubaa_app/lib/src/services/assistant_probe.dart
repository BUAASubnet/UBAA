import 'dart:async';

import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/shared_accounts.dart';

import 'assistant_failure.dart';
import 'assistant_profiles.dart';

typedef ActiveAssistantTurn = ({
  BridgeAiTurn turn,
  SharedAccountBinding binding,
  String service,
  bool Function(String) usesKey,
});

typedef AssistantOpen =
    Future<BridgeAiTurn> Function({
      required SharedAccountBinding binding,
      required String baseUrl,
      required String model,
      required String apiKey,
      required BridgeAiProviderOptions options,
    });
typedef AssistantModels =
    Future<List<String>> Function({
      required SharedAccountBinding binding,
      required String baseUrl,
      required String apiKey,
      required BridgeAiProviderOptions options,
      required AiRequestCancellation cancellation,
    });

Future<BridgeAiTurn> openAssistantTurn({
  required SharedAccountBinding binding,
  required String baseUrl,
  required String model,
  required String apiKey,
  required BridgeAiProviderOptions options,
}) async {
  await binding.validate();
  return BridgeAiTurn.open(
    baseUrl: baseUrl,
    model: model,
    apiKey: apiKey,
    options: options,
  );
}

// 只在本机比较当前账号已保存的密钥，不向 Bridge 传递其他服务的配置。
void checkProfileKeys(Iterable<AiProfile> profiles, Iterable<String> values) {
  for (final profile in profiles) {
    final key = profile.apiKey;
    if (key.isNotEmpty &&
        values.any(
          (v) => v.trim() == key || (key.length >= 8 && v.contains(key)),
        )) {
      throw const AiException('内容可能含凭据，请移除密钥、密码或令牌后再试');
    }
  }
}

/// 每次使用前从当前账号取连接，只有明确发起的列表和探测请求才使用草稿。
final class AssistantConnections {
  AssistantConnections(
    this.store,
    this.open,
    this.models,
    this.access,
    this.revision,
  );
  final AiProfileStore store;
  final AssistantOpen open;
  final AssistantModels models;
  final Future<T> Function<T>(Future<T> Function()) access;
  final int Function() revision;
  final _requests = <AiRequestCancellation>{};

  void cancel() {
    for (final request in _requests) {
      request.cancel();
    }
  }

  Future<ActiveAssistantTurn> begin({
    required AiModelProfile expectedProfile,
    String? input,
    bool Function(String)? usesKey,
  }) async {
    final initial = revision();
    final (:profiles, :binding) = await access(store.loadBound);
    final saved = profiles.firstOrNull;
    if (saved == null) throw const AiException('请先添加模型服务');
    if (!displayProfile(saved).matchesTask(expectedProfile) ||
        saved.name != expectedProfile.name ||
        usesKey?.call(saved.apiKey) == false) {
      throw const AiException('模型服务已变更，请重新确认接收方');
    }
    final address = saved.baseUrl.trim();
    checkProfileKeys(profiles, [address, saved.model, ?input]);
    final turn = await open(
      binding: binding,
      baseUrl: address,
      model: saved.model,
      apiKey: connectionKey(saved, address, null),
      options: BridgeAiProviderOptions(
        protocol: ProtocolFamily.values.byName(saved.protocol.name),
        dialect: Dialect.values.byName(saved.dialect.name),
        nonStreaming: saved.probe?.nonStreaming == true,
        reasoningEffort: BridgeAiReasoningEffort.values.byName(
          saved.reasoningEffort.name,
        ),
      ),
    );
    try {
      await access(binding.validate);
      if (initial != revision()) throw const AiException('模型服务已变更。');
    } on Object {
      turn.dispose();
      rethrow;
    }
    return (
      turn: turn,
      binding: binding,
      service: saved.id,
      usesKey: (key) => key == saved.apiKey,
    );
  }

  Future<AiCapabilities> test(
    AiModelProfile profile,
    String? apiKey, {
    AiRequestCancellation? cancellation,
  }) => _inspectModel(profile, apiKey, cancellation, _probe);

  Future<List<String>> listModels(
    AiModelProfile profile,
    String? apiKey, {
    AiRequestCancellation? cancellation,
  }) => _inspectModel(
    profile,
    apiKey,
    cancellation,
    (request) => request.cancel.waitFor(
      models(
        binding: request.binding,
        baseUrl: request.profile.baseUrl.trim(),
        apiKey: request.key,
        options: request.options,
        cancellation: request.cancel,
      ),
    ),
  );

  Future<T> _inspectModel<T>(
    AiModelProfile profile,
    String? apiKey,
    AiRequestCancellation? cancellation,
    Future<T> Function(_ModelRequest) send,
  ) async {
    final initial = revision();
    final cancel = cancellation ?? AiRequestCancellation();
    _requests.add(cancel);
    try {
      cancel.check();
      final (:profiles, :binding) = await access(store.loadBound);
      final saved = profiles.where((p) => p.id == profile.id).firstOrNull;
      if (profile.id.isNotEmpty && saved == null) {
        throw const AiException('配置已失效，请重新选择模型服务');
      }
      final address = profile.baseUrl.trim();
      final key = connectionKey(
        saved,
        address,
        apiKey,
        protocol: profile.protocol,
      );
      checkProfileKeys(profiles, [address, profile.model]);
      final request = _ModelRequest(
        binding,
        profile,
        key,
        Dialect.values.byName(
          (profile.dialectSetting ?? saved?.dialect ?? AiDialect.auto).name,
        ),
        cancel,
      );
      cancel.check();
      final result = await send(request);
      cancel.check();
      await access(binding.validate);
      final latest = await access(store.load);
      final current = latest.where((p) => p.id == profile.id).firstOrNull;
      if (profiles.firstOrNull?.id != latest.firstOrNull?.id ||
          saved != null &&
              (current == null ||
                  !testingSavedProfile(
                    current,
                    displayProfile(saved),
                    saved.apiKey,
                  ))) {
        throw const AiException('模型服务已变更，请重新检查。');
      }
      cancel.check();
      if (result is AiCapabilities &&
          saved != null &&
          testingSavedProfile(saved, profile, key)) {
        await access(
          () => store.recordProbe(
            saved,
            result.record,
            protocol: result.protocol,
          ),
        );
      }
      if (initial != revision()) throw const AiException('模型服务已变更。');
      cancel.check();
      return result;
    } on Object catch (error) {
      throw assistantFailure(error);
    } finally {
      _requests.remove(cancel);
    }
  }

  Future<AiCapabilities> _probe(_ModelRequest request) async {
    final turn = await open(
      binding: request.binding,
      baseUrl: request.profile.baseUrl.trim(),
      model: request.profile.model,
      apiKey: request.key,
      options: request.options,
    );
    try {
      await access(request.binding.validate);
      request.cancel.check();
      final result = await request.cancel.waitFor(
        request.profile.protocolLocked
            ? turn.probe()
            : turn.probeAuto(explicitProtocol: false),
      );
      return (
        protocol: AiProtocol.values.byName(result.protocol.name),
        streaming: AiSupport.values.byName(result.streaming.name),
        tools: AiSupport.values.byName(result.tools.name),
        vision: AiSupport.values.byName(result.vision.name),
        reasoning: AiSupport.values.byName(result.reasoning.name),
        nonStreaming: result.nonStreaming,
        streamIssue: result.streamFailure == null
            ? null
            : '流式请求失败。${probeIssue(result.streamFailure!)}',
        toolIssue: result.toolFailure != null
            ? probeIssue(result.toolFailure!)
            : result.tools == Support.supported
            ? null
            : '未验证工具调用，请检查模型和服务是否支持工具调用。',
      );
    } finally {
      if (request.cancel.isCancelled) turn.cancel();
      turn.dispose();
    }
  }
}

final class _ModelRequest {
  _ModelRequest(
    this.binding,
    this.profile,
    this.key,
    this.dialect,
    this.cancel,
  );
  final SharedAccountBinding binding;
  final AiModelProfile profile;
  final String key;
  final Dialect dialect;
  BridgeAiProviderOptions get options => BridgeAiProviderOptions(
    protocol: ProtocolFamily.values.byName(profile.protocol.name),
    dialect: dialect,
    nonStreaming: false,
    reasoningEffort: BridgeAiReasoningEffort.auto,
  );
  final AiRequestCancellation cancel;
}

extension on AiRequestCancellation {
  Future<T> waitFor<T>(Future<T> request) => Future.any<T>([
    request,
    cancelled.then<T>((_) => throw const AiException('本次检查已取消。')),
  ]);

  void check() {
    if (isCancelled) throw const AiException('本次检查已取消。');
  }
}

Future<List<String>> listAssistantModels({
  required SharedAccountBinding binding,
  required String baseUrl,
  required String apiKey,
  required BridgeAiProviderOptions options,
  required AiRequestCancellation cancellation,
}) async {
  await binding.validate();
  cancellation.check();
  final discovered = await BridgeAiTurn.discoverModels(
    baseUrl: baseUrl,
    apiKey: apiKey,
    dialect: options.dialect,
  );
  return discovered.models;
}
