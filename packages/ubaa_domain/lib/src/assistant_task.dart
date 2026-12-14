part of 'assistant.dart';

/// 按 ADR 0014 划分的日常校园资料（首次启用默认勾选，支持逐类关闭）。
const Set<AiDataCategory> aiRoutineDataCategories = {
  AiDataCategory.calendar,
  AiDataCategory.agenda,
  AiDataCategory.assignments,
  AiDataCategory.grades,
  AiDataCategory.boya,
  AiDataCategory.loans,
  AiDataCategory.venues,
  AiDataCategory.classrooms,
  AiDataCategory.cardBalance,
  AiDataCategory.network,
  AiDataCategory.exercise,
  AiDataCategory.notices,
  AiDataCategory.ihome,
  AiDataCategory.profile,
  AiDataCategory.unreadMail,
};

/// 按 ADR 0014 划分的敏感个人资料（默认关闭，按需询问）。
const Set<AiDataCategory> aiSensitiveDataCategories = {
  AiDataCategory.finance,
  AiDataCategory.health,
  AiDataCategory.files,
};

const aiDetailCategories = {
  AiDataCategory.assignmentBody,
  AiDataCategory.bookingDetail,
  AiDataCategory.memoryBody,
  AiDataCategory.fileBody,
};
const Set<AiDataCategory> aiTaskCategories = {
  ...aiRoutineDataCategories,
  ...aiSensitiveDataCategories,
  ...aiDetailCategories,
};

extension AiTaskProfile on AiModelProfile {
  /// 校验当前服务和本次读取所需的持久授权，不将旧版许可换算成类别。
  AiModelProfile requireAccess(
    AiModelProfile? active, {
    required Iterable<AiDataCategory> categories,
  }) {
    if (active == null || !active.matchesTask(this)) {
      throw const AiException('模型服务或授权已变更，请重新开始任务');
    }
    if (!categories.every(active.allows)) {
      throw const AiException('当前服务未获准使用本次所需的资料');
    }
    return active;
  }
}

/// 卡片通过本轮回调交付，文字流仍只接收回答正文。
sealed class AiTaskEvent {
  const AiTaskEvent();
}

final class AiTextReset extends AiTaskEvent {
  const AiTextReset();
}

enum AiLedgerState {
  prepared,
  declined,
  notSent,
  possiblySent,
  rejected,
  pendingApproval,
  verified,
  unknown,
}

final class AiLedgerReceipt extends AiTaskEvent {
  const AiLedgerReceipt(
    this.operation,
    this.tool,
    this.target,
    this.state,
    this.reason,
    this.check,
  );
  final BigInt operation;
  final String tool, target;
  final AiLedgerState state;
  final String? reason;
  final Future<AiLedgerReceipt?> Function(
    Future<bool> Function(AiDataCategory) authorize,
  )?
  check;
  bool get attention =>
      state == AiLedgerState.unknown ||
      state == AiLedgerState.possiblySent ||
      state == AiLedgerState.rejected;
}

enum AiTaskPhase {
  running,
  user,
  authentication,
  host,
  executing,
  checking,
  finished,
}

final class AiTaskProgress extends AiTaskEvent {
  const AiTaskProgress(this.phase);
  final AiTaskPhase phase;
}

enum AiTaskPermissionChoice { once, always, deny }

final class AiTaskPermission extends AiTaskEvent {
  const AiTaskPermission(this.category, this.respond);
  final AiDataCategory category;
  final void Function(AiTaskPermissionChoice) respond;
}

/// 本类别已获持续授权，当前任务沿原票继续。
final class AiTaskPermissionSaved extends AiTaskEvent {
  const AiTaskPermissionSaved(this.category);
  final AiDataCategory category;
}

/// 候选项只在本轮有效。取消选择传 null。
/// 业务候选和确认只在本机渲染。回调只接受当前清单的一次回答。
final class AiTaskOptions extends AiTaskEvent {
  const AiTaskOptions(this.selection, this.respond);
  final AiBusinessSelection selection;
  final void Function(int? index) respond;
}

final class AiTaskAgendaReview extends AiTaskEvent {
  const AiTaskAgendaReview(
    this.before,
    this.after,
    this.respond, {
    this.check,
    this.series,
    this.mark,
  });
  final AgendaContent? before, after;
  final void Function(bool) respond;
  final ({List<AgendaEntry> conflicts, bool incomplete})? check;
  final String? series;
  final ({bool completed, bool school})? mark;
}

final class AiTaskApproval extends AiTaskEvent {
  const AiTaskApproval(
    this.operation,
    this.target,
    this.respond, {
    this.accept = '确认办理',
    this.reject = '不办理',
  });
  final String accept, reject;
  final String operation, target;
  final void Function(bool accepted) respond;
}

final class AiTaskAuthentication extends AiTaskEvent {
  const AiTaskAuthentication({
    required this.cancel,
    required this.continuesWith,
  });
  final void Function() cancel;
  final bool Function(AiService service) continuesWith;
}

enum AiTaskCoverage { complete, partial, stale, failed, unsupported }

typedef AiTaskRow = ({
  String title,
  String? reference,
  String? date,
  AgendaTime? start,
  AgendaTime? end,
  bool notArranged,
  int? remaining,
  bool? available,
  String? restriction,
});

final class AiTaskUsage extends AiTaskEvent {
  const AiTaskUsage({
    required this.requests,
    required this.tools,
    this.inputTokens,
    this.outputTokens,
  });
  final int requests, tools;
  final int? inputTokens, outputTokens;
}

enum AiTaskStop {
  denied,
  unrelated,
  incomplete,
  unsupported,
  ineligible,
  changed,
  conflict,
  noMatch,
  duplicate,
  rejected,
  pending,
  cancelled,
  unknown,
  failed,
  finished,
}

enum AiTaskError {
  model,
  budget,
  invalidCall,
  repeatedCall,
  invalidReply,
  waiting,
  finished,
}

enum AiTaskLocalStatus {
  shown,
  applied,
  declined,
  cancelled,
  skipped,
  handoff,
  partial,
  failed,
  unknown,
}

final class AiTaskFinished extends AiTaskEvent {
  const AiTaskFinished({
    this.stop,
    this.error,
    this.message,
    this.historySaved,
    this.localStatus,
    this.hasMessage = false,
  });
  final AiTaskStop? stop;
  final AiTaskError? error;
  final String? message;
  final bool? historySaved;
  final AiTaskLocalStatus? localStatus;
  final bool hasMessage;
}

enum AiHistoryCardKind {
  exams,
  schedule,
  busy,
  free,
  loans,
  venues,
  renewed,
  reserved,
  todo,
  event,
  operation,
}

typedef AiHistoryCard = ({
  AiHistoryCardKind kind,
  int fetchedAtMs,
  List<AiTaskRow> rows,
  AiTaskCoverage? coverage,
  bool linked,
});

typedef AiHistoryCardKey = ({
  String conversationId,
  int revision,
  int turn,
  int card,
});

abstract interface class AiHistoryActions {
  Future<AgendaItem> recheckHistoryItem(
    AiHistoryCardKey key, {
    required AiModelProfile expectedProfile,
  });
}
