import 'agenda/models.dart';

/// 模型服务的展示配置。密钥只在用户提交设置时传入。
final class AiModelProfile {
  const AiModelProfile({
    required this.id,
    required this.name,
    required this.baseUrl,
    required this.model,
    this.fullAccess = false,
  });
  final String id;
  final String name;
  final String baseUrl;
  final String model;
  final bool fullAccess;
}

/// 只包含应用提供的提示，不转发模型服务的原始错误。
final class AiException implements Exception {
  const AiException(this.message);
  final String message;
  @override
  String toString() => message;
}

abstract interface class AiService {
  /// 首项是当前选中的服务。
  Future<List<AiModelProfile>> profiles();
  Future<void> save(AiModelProfile profile, String? apiKey);
  Future<void> select(String id);
  Future<void> delete(String id);
  Future<void> test(AiModelProfile profile, String? apiKey);
  Future<AgendaContent> draft(String notice);
  Stream<String> chat(String prompt);
}
