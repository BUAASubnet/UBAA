import 'dart:async';

import '../ai_endpoint.dart' show AiProviderPreset, sameAiEndpoint;
import 'common/error.dart';
import 'common/route.dart';
import 'assistant_guide.dart';
export 'assistant_guide.dart';
import 'assistant_business.dart';
import 'agenda/models.dart';
import 'agenda/school.dart';
import 'assistant_records.dart';
export 'assistant_records.dart';

import 'assistant_profile.dart';
export 'assistant_profile.dart';

part 'assistant_task.dart';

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

  /// 唯一获准接收这段对话的模型服务。同步导入后为空，续聊须重新确认。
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

enum AiGoalStatus { active, paused, completed }

/// 仅供用户管理和复习。独立于允许模型召回的记忆正文。
final class AiMemoryStudy {
  const AiMemoryStudy({
    this.seating,
    this.studyWindow,
    this.difficulty = false,
    this.dueDate,
    this.progress,
    this.status,
    this.followUp = false,
    this.course,
    this.term,
    this.favorite = false,
  });
  final (int, int)? studyWindow;
  final AiSeatPreference? seating;
  final bool difficulty;
  final String? dueDate, course, term;
  final int? progress;
  final AiGoalStatus? status;
  final bool followUp, favorite;
}

final class AiMemory {
  const AiMemory({
    required this.id,
    required this.kind,
    required this.topic,
    required this.text,
    required this.updatedAt,
    required this.inferred,
    this.study,
  });
  final String id;
  final AiMemoryKind kind;
  final String topic;
  final String text;
  final DateTime updatedAt;
  final bool inferred;
  final AiMemoryStudy? study;
}

typedef AiMemorySnapshot = ({bool enabled, List<AiMemory> items});

typedef StudyAlarm = ({int minute, String token, String? shown});

/// 宿主绑定账号。界面只获得当前账号的提醒偏好和匿名通知能力。
typedef StudyReminderScope = ({
  Object owner,
  bool Function() current,
  Future<StudyAlarm?> Function() read,
  Future<void> Function(StudyAlarm?) save,
  StudyNotificationDevice device,
});

abstract interface class StudyNotificationDevice {
  bool get system;
  StudyAlarm alarm(int minute, StudyAlarm? previous);
  void attach(void Function() listener);
  void detach(void Function() listener);
  Future<String?> takeOpen();
  Future<bool> authorize();
  Future<bool> replace(StudyAlarm? alarm);
  Future<void> enqueue(Future<void> Function() action);
}

/// 成功写入、清空或合并后，通知本机观察者重新读取。事件不携带记忆正文。
abstract interface class AiMemoryEvents {
  Stream<void> get changes;
}

/// 仅供本机管理。关闭后仍可读取和删除，不允许新增或编辑。
abstract interface class AiMemoryService {
  Future<AiMemorySnapshot> read();
  Future<void> setEnabled(bool enabled);
  Future<void> save({
    String? id,
    required AiMemoryKind kind,
    required String topic,
    required String text,
    AiMemoryStudy? study,
  });
  Future<void> delete(String id);
  Future<void> clear();
}

typedef AiPreview = ({int revision, List<AiMessage> messages});
typedef AiSyncState = ({bool enabled, bool hasKey, String? pendingId});

/// 仅由同步设置页调用。启用和云端清除分别确认，不向模型提供入口。
abstract interface class AiSyncService {
  Future<AiSyncState> state();
  Future<void> enableConfirmed({String? recoveryCode});
  Future<String> recoveryCode();
  Future<void> disable();
  Future<String> run({bool clearConfirmed = false});
  Future<String> checkPending(String id);
  Future<void> dismissPending(String id);
}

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
  bool streaming,
  bool tools,
  bool nonStreaming,
  bool? structuredOutput,
  String? streamIssue,
  String? toolIssue,
});

extension AiProbeResult on AiCapabilities {
  AiProbeRecord get record => (
    streaming: streaming,
    tools: tools,
    nonStreaming: nonStreaming,
    structuredOutput: structuredOutput,
  );
}

extension AiProfileCheck on AiService {
  /// 每次只读取当前账号本机配置。调用方仍需核实任务归属、原始委托和业务资格。
  Future<AiModelProfile> requireProfile(
    AiModelProfile expected, {
    Iterable<AiDataCategory> categories = const [],
    bool automatic = false,
  }) async {
    final active = (await profiles()).firstOrNull;
    return expected.requireAccess(
      active,
      categories: categories,
      automatic: automatic,
    );
  }
}

abstract interface class AiService {
  AiSyncService get sync;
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

  /// 停用本机同步，清除本机对话、记忆和模型配置，保留同步密钥与云端数据。
  Future<void> clearLocalData();

  /// 不传会话 ID 时使用临时上下文，不写入历史记录。
  /// 只有用户同意把历史交给指定接收方时才传预览的版本号。服务已变更时拒绝发送。
  Stream<String> chat(
    String prompt, {
    required AiModelProfile expectedProfile,
    String? conversationId,
    int? authorizedRevision,
    AiTurnTools? tools,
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
    this.studyId,
    this.status,
  });
  final String title, range;
  final List<AiCardRow> rows;
  final List<String> coverage;
  final bool unknown;
  final String? note;
  final String? studyId;
  final AiTaskLocalStatus? status;
}

/// 只有当前订阅接收执行事件。工具调用结束不等于本机操作成功。
enum AiActivity {
  assistant,
  campus,
  classrooms,
  study,
  records,
  guide,
  memory,
  agenda,
  business,
}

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
  authorized,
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
typedef AiGuideRun =
    Future<AiToolCard?> Function(
      AiGuidePlan plan,
      Future<bool> Function() valid,
    );

final class AiTurnTools {
  const AiTurnTools({
    required this.onCard,
    this.onEvent,
    this.business,
    this.onBusiness,
    this.feedback,
    this.readOnly = false,
    this.notice,
    this.guide,
    this.campusQuery = false,
    this.requestCampus,
    this.agenda,
    this.record,
    this.campus,
    this.recall,
    this.decide,
  });
  final void Function(AiToolCard) onCard;
  final AiEventSink? onEvent;
  final AiBusinessInteraction? business;
  final AiBusinessInteraction Function()? onBusiness;
  final AiTurnFeedback? feedback;
  void Function(AiTaskEvent)? get onTask => feedback?.onTask;
  void Function(bool saved)? get onBusinessHistory =>
      feedback?.onBusinessHistory;
  final bool readOnly;
  bool get filesAvailable => feedback?.filesAvailable == true;
  final String? notice;
  final AiGuideRun? guide;
  final bool campusQuery;
  final Future<({AiCampus? campus})?> Function(bool chooseCampus)?
  requestCampus;
  final AiAgendaTurn? agenda;
  final AiRecordSelection? record;
  final AiCampus? campus;
  final AiRecall? recall;
  final Future<int> Function(AiMemoryRequest)? decide;
}

typedef AiRecall = ({AiMemoryKind kind, String topic});

enum AiMemoryAction { confirm, show, choose }

final class AiMemoryRequest {
  const AiMemoryRequest(
    this.action, {
    this.kind,
    this.topic = '',
    this.text = '',
    this.choices = const [],
  });
  final AiMemoryAction action;
  final AiMemoryKind? kind;
  final String topic, text;
  final List<String> choices;
}

typedef AiStudySelection = ({String cardId, List<int> numbers});

/// 同一个打开的对话复用 session。每条新输入分配一次编号，重投不另取号。
final class AiAgendaTurn {
  const AiAgendaTurn({
    required this.session,
    required this.number,
    required this.confirm,
    required this.onReceipt,
    this.selection,
    this.review,
    this.reviewSeries,
    this.reviewTask,
  });
  final Future<bool> Function(AgendaContent task, bool completed, bool school)?
  reviewTask;
  final Future<bool> Function(
    ({
      String summary,
      AgendaContent? before,
      AgendaContent? after,
      List<AgendaEntry> conflicts,
      bool incomplete,
    })
    review,
  )?
  reviewSeries;
  final Future<bool> Function(
    AgendaContent? before,
    AgendaContent after,
    List<AgendaEntry> conflicts,
    bool incomplete,
  )?
  review;
  final AiStudySelection? selection;
  final Object session;
  final int number;
  final Future<bool> Function(AgendaContent? before, AgendaContent? after)
  confirm;
  final void Function(AiAgendaStatus status, bool historyUnsaved) onReceipt;
}

enum AiAgendaStatus { applied, declined, failed, unknown }
