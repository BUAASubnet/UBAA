part of 'assistant.dart';

/// 卡片通过本轮回调交付，文字流仍只接收回答正文。
sealed class AiTaskEvent {
  const AiTaskEvent();
}

final class AiReasoningDelta extends AiTaskEvent {
  const AiReasoningDelta(this.text);
  final String text;
}

final class AiReadCard extends AiTaskEvent {
  const AiReadCard(this.card);
  final AiHistoryCard card;
}

final class AiTextReset extends AiTaskEvent {
  const AiTextReset();
}

enum AiLedgerState { declined, succeeded, failed, uncertain }

final class AiLedgerReceipt extends AiTaskEvent {
  const AiLedgerReceipt(
    this.operation,
    this.tool,
    this.target,
    this.state,
    this.reason,
  );
  final BigInt operation;
  final String tool, target;
  final AiLedgerState state;
  final String? reason;
  bool get attention => state == AiLedgerState.uncertain;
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

final class AiTaskQuestion extends AiTaskEvent {
  const AiTaskQuestion({
    required this.question,
    required this.options,
    required this.allowCustom,
    required this.respond,
  });
  final String question;
  final List<String> options;
  final bool allowCustom;
  final void Function(String? answer) respond;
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

typedef AiRecordingPoint = ({
  String kcid,
  String courseId,
  String subId,
  int seconds,
});

typedef AiTaskRow = ({
  String? subtitle,
  String? badge,
  AiRecordingPoint? recording,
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
  academic,
  grades,
  boya,
  evaluations,
  recording,
  assignments,
  classrooms,
  seats,
  bookings,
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
