part of 'assistant.dart';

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
  final Future<AiLedgerReceipt?> Function()? check;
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

enum AiToolStepState { running, done, failed }

final class AiToolStep extends AiTaskEvent {
  const AiToolStep({
    required this.stepId,
    required this.title,
    required this.state,
    this.summary,
    this.detail,
  });
  final BigInt stepId;
  final String title;
  final AiToolStepState state;
  final String? summary, detail;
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
