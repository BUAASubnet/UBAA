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

final class AiConversation {
  const AiConversation({
    required this.id,
    required this.title,
    required this.updatedAt,
    required this.serviceId,
  });
  final String id;
  final String title;
  final DateTime updatedAt;

  /// 唯一获准接收这段对话的模型服务。切换接收方会替换原授权。
  final String serviceId;
}

final class AiMessage {
  const AiMessage({required this.text, required this.fromUser});
  final String text;
  final bool fromUser;
}

typedef AgendaNoticeTarget = ({
  AiModelProfile profile,
  AgendaNoticeExtractor extract,
});

enum AiMemoryKind { preference, goal, learningExperience }

final class AiMemory {
  const AiMemory({
    required this.id,
    required this.kind,
    required this.topic,
    required this.text,
    required this.updatedAt,
    required this.inferred,
  });
  final String id;
  final AiMemoryKind kind;
  final String topic;
  final String text;
  final DateTime updatedAt;
  final bool inferred;
}

typedef AiMemorySnapshot = ({bool enabled, List<AiMemory> items});

/// 仅供本机管理。关闭后仍可读取和删除，不允许新增或编辑。
abstract interface class AiMemoryService {
  Future<AiMemorySnapshot> read();
  Future<void> setEnabled(bool enabled);
  Future<void> save({
    String? id,
    required AiMemoryKind kind,
    required String topic,
    required String text,
  });
  Future<void> delete(String id);
  Future<void> clear();
}

abstract interface class AiService {
  AiMemoryService get memories;

  /// 首项是当前选中的服务。
  Future<List<AiModelProfile>> profiles();
  Future<void> save(AiModelProfile profile, String? apiKey);
  Future<void> select(String id);
  Future<void> delete(String id);
  Future<void> test(AiModelProfile profile, String? apiKey);
  Future<AgendaContent> draft(
    String notice, {
    required AiModelProfile expectedProfile,
  });

  /// 历史记录按本机账号区分，读取和管理不依赖模型配置。
  Future<List<AiConversation>> conversations();
  Future<String> createConversation(String title, {required String serviceId});
  Future<List<AiMessage>> messages(String id);
  Future<void> renameConversation(String id, String title);
  Future<void> deleteConversation(String id);
  Future<void> clearConversations();

  /// 不传会话 ID 时使用临时上下文，不写入历史记录。
  /// 只有用户同意把历史交给指定接收方时才传 authorize。服务已变更时拒绝发送。
  Stream<String> chat(
    String prompt, {
    required AiModelProfile expectedProfile,
    String? conversationId,
    bool authorize = false,
  });
  void resetTemporary();
}
