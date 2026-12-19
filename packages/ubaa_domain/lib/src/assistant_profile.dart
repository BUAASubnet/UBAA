import '../ai_endpoint.dart';

export '../ai_endpoint.dart' show AiDialect;

/// 普通模式仅根据实际降级记录选择。只观察到一段文字，并不表示流式失败。
typedef AiProbeRecord = ({
  bool streaming,
  bool tools,
  bool nonStreaming,
  bool? structuredOutput,
});

/// 模型服务的展示配置。密钥只在用户提交设置时传入。
final class AiModelProfile {
  const AiModelProfile({
    required this.id,
    required this.name,
    required this.baseUrl,
    required this.model,
    this.consentConfirmed = true,
    AiDialect? dialect,
    this.probe,
  }) : dialectSetting = dialect;
  final String id, name, baseUrl, model;

  final bool consentConfirmed;
  final AiDialect? dialectSetting;
  AiDialect get dialect => dialectSetting ?? AiDialect.auto;
  final AiProbeRecord? probe;

  bool requiresConfirmation(AiModelProfile? previous) =>
      previous == null ||
      id.isEmpty ||
      id != previous.id ||
      !sameAiEndpoint(baseUrl, previous.baseUrl) ||
      !previous.consentConfirmed;

  bool matchesTask(AiModelProfile expected) =>
      id.isNotEmpty &&
      id == expected.id &&
      model == expected.model &&
      sameAiEndpoint(baseUrl, expected.baseUrl) &&
      dialect == expected.dialect &&
      consentConfirmed == expected.consentConfirmed;

  AiModelProfile copyWith({
    String? name,
    String? baseUrl,
    String? model,
    AiDialect? dialect,
    bool? consentConfirmed,
    AiProbeRecord? probe,
  }) {
    final moved = baseUrl != null && !sameAiEndpoint(this.baseUrl, baseUrl);
    final sameModel =
        !moved &&
        (model == null || this.model == model) &&
        (dialect == null || this.dialect == dialect);
    return AiModelProfile(
      id: id,
      name: name ?? this.name,
      baseUrl: baseUrl ?? this.baseUrl,
      model: model ?? this.model,
      dialect: dialect ?? dialectSetting,
      consentConfirmed: !moved && (consentConfirmed ?? this.consentConfirmed),
      probe: probe ?? (sameModel ? this.probe : null),
    );
  }
}
