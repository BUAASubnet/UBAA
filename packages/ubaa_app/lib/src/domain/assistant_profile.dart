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
    this.protocolLocked = false,
    this.reasoningEffort = AiReasoningEffort.auto,
    this.probe,
    this.webSearchDisabled = false,
  }) : dialectSetting = dialect;
  final String id, name, baseUrl, model;

  final AiProtocol protocol;
  final bool protocolLocked;
  final bool consentConfirmed;
  final AiDialect? dialectSetting;
  AiDialect get dialect => dialectSetting ?? AiDialect.auto;
  final AiReasoningEffort reasoningEffort;
  final AiProbeRecord? probe;
  final bool webSearchDisabled;

  /// 当前连接是否命中四条内置联网搜索主干道（Responses / Anthropic / Gemini / DeepSeek）。
  bool get supportsWebSearch {
    if (webSearchDisabled || !aiEndpointRequiresKey(baseUrl)) return false;
    if (protocol == AiProtocol.openAiResponses ||
        protocol == AiProtocol.anthropic ||
        protocol == AiProtocol.gemini) {
      return true;
    }
    final host = Uri.tryParse(baseUrl.trim())?.host.toLowerCase();
    return dialect == AiDialect.deepSeek || host == 'api.deepseek.com';
  }

  bool requiresConfirmation(AiModelProfile? previous) =>
      previous == null ||
      id.isEmpty ||
      id != previous.id ||
      !sameAiRecipient(
        previous.baseUrl,
        baseUrl,
        previous: previous.protocol,
        protocol: protocol,
      ) ||
      !previous.consentConfirmed;

  bool matchesTask(AiModelProfile expected) =>
      id.isNotEmpty &&
      id == expected.id &&
      model == expected.model &&
      protocol == expected.protocol &&
      sameAiRecipient(
        baseUrl,
        expected.baseUrl,
        previous: protocol,
        protocol: expected.protocol,
      ) &&
      dialect == expected.dialect &&
      reasoningEffort == expected.reasoningEffort &&
      consentConfirmed == expected.consentConfirmed;

  AiModelProfile copyWith({
    AiProtocol? protocol,
    bool? protocolLocked,
    String? name,
    String? baseUrl,
    String? model,
    AiDialect? dialect,
    AiReasoningEffort? reasoningEffort,
    bool? consentConfirmed,
    AiProbeRecord? probe,
    bool? webSearchDisabled,
  }) {
    final nextProtocol = protocol ?? this.protocol;
    final moved =
        baseUrl != null &&
        !sameAiRecipient(
          this.baseUrl,
          baseUrl,
          previous: this.protocol,
          protocol: nextProtocol,
        );
    final sameModel =
        !moved &&
        (model == null || this.model == model) &&
        (dialect == null || this.dialect == dialect) &&
        nextProtocol == this.protocol;
    return AiModelProfile(
      protocol: nextProtocol,
      protocolLocked: protocolLocked ?? this.protocolLocked,
      id: id,
      name: name ?? this.name,
      baseUrl: baseUrl ?? this.baseUrl,
      model: model ?? this.model,
      dialect: dialect ?? dialectSetting,
      reasoningEffort: reasoningEffort ?? this.reasoningEffort,
      consentConfirmed: !moved && (consentConfirmed ?? this.consentConfirmed),
      probe: probe ?? (sameModel ? this.probe : null),
      webSearchDisabled:
          webSearchDisabled ?? (sameModel && this.webSearchDisabled),
    );
  }
}
