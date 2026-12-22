import '../../ai_endpoint.dart';

export '../../ai_endpoint.dart'
    show AiDialect, AiProtocol, AiReasoningEffort, AiSupport;

/// 普通模式仅根据实际降级记录选择。只观察到一段文字，并不表示流式失败。
typedef AiProbeRecord = ({
  AiSupport streaming,
  AiSupport tools,
  AiSupport vision,
  AiSupport reasoning,
  bool nonStreaming,
});

/// 模型服务的展示配置。密钥只在用户提交设置时传入。
final class AiModelProfile {
  const AiModelProfile({
    required this.id,
    required this.name,
    required this.baseUrl,
    required this.model,
    this.consentConfirmed = false,
    AiDialect? dialect,
    this.protocol = AiProtocol.openAiChat,
    this.reasoningEffort = AiReasoningEffort.auto,
    this.probe,
  }) : dialectSetting = dialect;
  final String id, name, baseUrl, model;

  final AiProtocol protocol;
  final bool consentConfirmed;
  final AiDialect? dialectSetting;
  AiDialect get dialect => dialectSetting ?? AiDialect.auto;
  final AiReasoningEffort reasoningEffort;
  final AiProbeRecord? probe;

  bool requiresConfirmation(AiModelProfile? previous) =>
      previous == null ||
      id.isEmpty ||
      id != previous.id ||
      protocol != previous.protocol ||
      !sameAiEndpoint(baseUrl, previous.baseUrl, protocol: protocol) ||
      !previous.consentConfirmed;

  bool matchesTask(AiModelProfile expected) =>
      id.isNotEmpty &&
      id == expected.id &&
      model == expected.model &&
      protocol == expected.protocol &&
      sameAiEndpoint(baseUrl, expected.baseUrl, protocol: protocol) &&
      dialect == expected.dialect &&
      reasoningEffort == expected.reasoningEffort &&
      consentConfirmed == expected.consentConfirmed;

  AiModelProfile copyWith({
    AiProtocol? protocol,
    String? name,
    String? baseUrl,
    String? model,
    AiDialect? dialect,
    AiReasoningEffort? reasoningEffort,
    bool? consentConfirmed,
    AiProbeRecord? probe,
  }) {
    final moved =
        (protocol != null && protocol != this.protocol) ||
        baseUrl != null &&
            !sameAiEndpoint(this.baseUrl, baseUrl, protocol: this.protocol);
    final sameModel =
        !moved &&
        (model == null || this.model == model) &&
        (dialect == null || this.dialect == dialect);
    return AiModelProfile(
      protocol: protocol ?? this.protocol,
      id: id,
      name: name ?? this.name,
      baseUrl: baseUrl ?? this.baseUrl,
      model: model ?? this.model,
      dialect: dialect ?? dialectSetting,
      reasoningEffort: reasoningEffort ?? this.reasoningEffort,
      consentConfirmed: !moved && (consentConfirmed ?? this.consentConfirmed),
      probe: probe ?? (sameModel ? this.probe : null),
    );
  }
}
