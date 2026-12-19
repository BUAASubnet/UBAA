import 'dart:async';
import 'dart:typed_data';

export 'campus_guide.dart';
import 'assistant_business.dart';
import 'agenda/models.dart';

import 'assistant_profile.dart';
export 'assistant_profile.dart';

part 'assistant_task.dart';

typedef AiImagePicker = Future<AiImageAttachment?> Function();

final class AiImageAttachment {
  const AiImageAttachment({
    required this.bytes,
    required this.width,
    required this.height,
  });
  static const maxCount = 4;
  static const maxBytes = 4 * 1024 * 1024;
  static const maxTotalBytes = 10 * 1024 * 1024;
  final Uint8List bytes;
  final int width, height;
  String get mimeType => 'image/png';

  static String history(String prompt, int count) =>
      count == 0 ? prompt : '$prompt\n[附 $count 张图片]'.trim();

  @override
  String toString() => 'AiImageAttachment($mimeType, $width×$height)';
}

/// 只包含应用提供的提示，不转发模型服务的原始错误。
final class AiException implements Exception {
  const AiException(this.message, {this.clarifyAgenda = false});
  final bool clarifyAgenda;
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

  /// 唯一获准接收这段对话的模型服务。
  final String serviceId;
}

final class AiMessage {
  const AiMessage({
    required this.text,
    required this.fromUser,
    this.cards = const [],
  });
  final List<AiHistoryCard> cards;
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
  });
  final String id;
  final AiMemoryKind kind;
  final String topic;
  final String text;
  final DateTime updatedAt;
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

typedef AiPreview = ({int revision, List<AiMessage> messages});

/// 每次主动探测或列出模型单独持有，取消不会影响其他对话。
final class AiRequestCancellation {
  final _stopped = Completer<void>();
  bool get isCancelled => _stopped.isCompleted;
  Future<void> get cancelled => _stopped.future;
  void cancel() {
    if (!isCancelled) _stopped.complete();
  }
}

typedef AiCapabilities = ({
  AiSupport streaming,
  AiSupport tools,
  AiSupport vision,
  AiSupport reasoning,
  bool nonStreaming,
  String? streamIssue,
  String? toolIssue,
});

extension AiProbeResult on AiCapabilities {
  AiProbeRecord get record => (
    vision: vision,
    reasoning: reasoning,
    streaming: streaming,
    tools: tools,
    nonStreaming: nonStreaming,
  );
}

abstract interface class AiService {
  AiMemoryService get memories;

  /// 首项是当前选中的服务。
  Future<List<AiModelProfile>> profiles();
  Future<void> save(AiModelProfile profile, String? apiKey);
  Future<void> select(String id);
  Future<void> delete(String id);
  bool sensitiveInput(String text);
  Future<AiCapabilities> test(
    AiModelProfile profile,
    String? apiKey, {
    AiRequestCancellation? cancellation,
  });
  Future<List<String>> listModels(
    AiModelProfile profile,
    String? apiKey, {
    AiRequestCancellation? cancellation,
  });
  Future<AgendaContent> draft(
    String notice, {
    required AiModelProfile expectedProfile,
  });

  /// 历史记录按本机账号区分，读取和管理不依赖模型配置。
  Future<List<AiConversation>> conversations();
  Future<String> createConversation(String title, {required String serviceId});
  Future<AiPreview> messages(String id);
  Future<List<String>> searchMessages(String query);
  Future<void> renameConversation(String id, String title);
  Future<void> deleteConversation(String id);
  Future<void> clearConversations();

  /// 清除本机对话、记忆和模型配置。
  Future<void> clearLocalData();

  /// 不传会话 ID 时使用临时上下文，不写入历史记录。
  Stream<String> chat(
    String prompt, {
    List<AiImageAttachment> images = const [],
    required AiModelProfile expectedProfile,
    String? conversationId,
    required AiTurnTools tools,
  });
  void resetTemporary();
}

/// 用户在本轮查询中选择的校区。未选时不推测校区。
enum AiCampus { xueyuanlu, shahe, hangzhou }

typedef AiCardRow = ({
  String title,
  String? location,
  String timing,
  String? source,
});

/// 全部在本机绘制，不拼接到回答、剪贴板或对话历史。
final class AiToolCard {
  const AiToolCard({
    required this.title,
    required this.range,
    required this.rows,
    required this.coverage,
    required this.unknown,
    this.note,
    this.draftId,
    this.itemRefs = const [],
    this.status,
  });
  final String title, range;
  final List<AiCardRow> rows;
  final List<String> coverage;
  final bool unknown;
  final String? note;
  final String? draftId;
  final List<String> itemRefs;
  final AiTaskLocalStatus? status;
}

/// 只有当前订阅接收执行事件。工具调用结束不等于本机操作成功。
enum AiActivity { assistant, appAction }

enum AiPhase {
  started,
  completed,
  failed,
  cancelled,
  skipped,
  confirmation,
  interaction,
  suggestion,
  declined,
  submitting,
  applied,
  partial,
  unknown,
  saved,
  forgotten,
  recalled,
  handoff,
}

typedef AiEventSink = void Function(AiActivity activity, AiPhase phase);

final class AssistantCancelled implements Exception {}

final class AssistantAction {
  const AssistantAction(this.impact, this.run);
  final String impact;
  final Future<String?> Function() run;
}

abstract interface class AssistantHostActions {
  Future<AssistantAction?> openPage(String page);
  Future<AssistantAction?> updateSetting(String setting, String value);
  Future<AssistantAction?> exportIcs(
    String? from,
    String? through,
    bool? includeCompleted,
  );
  Future<AssistantAction?> openLiveOrReplay(
    String course,
    String? session, {
    required bool replay,
  });
}

/// 允许聊天页在等待态收到用户新消息时，原子作废旧票据并保留脱敏轮次上下文。
final class AiTaskControl {
  bool Function()? _supersede;
  void bind(bool Function() supersede) => _supersede = supersede;
  void clear() => _supersede = null;
  bool supersede() => _supersede?.call() ?? false;
}

/// 聊天只通过当前订阅交付卡片、内联交互和回执。
final class AiTurnTools {
  const AiTurnTools({
    required this.onCard,
    required this.onTask,
    this.onEvent,
    this.onBusiness,
    this.readOnly = false,
    this.notice,
    this.hostActions,
    this.agenda,
    this.campus,
    this.control,
  });
  final void Function(AiToolCard) onCard;
  final void Function(AiTaskEvent) onTask;
  final AiEventSink? onEvent;
  final AiBusinessInteraction Function()? onBusiness;
  final bool readOnly;
  final String? notice;
  final AssistantHostActions? hostActions;
  final AiAgendaTurn? agenda;
  final AiCampus? campus;
  final AiTaskControl? control;
}

typedef AiDraftSelection = ({
  String cardId,
  List<int> numbers,
  List<String> itemRefs,
});

/// 同一个打开的对话复用 session。每条新输入分配一次编号，重投不另取号。
final class AiAgendaTurn {
  const AiAgendaTurn({
    required this.session,
    required this.number,
    this.selection,
  });
  final Object session;
  final int number;
  final AiDraftSelection? selection;
}
