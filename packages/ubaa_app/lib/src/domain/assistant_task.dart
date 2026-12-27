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

final class AiFileDeliveryItem {
  const AiFileDeliveryItem({
    required this.deliveryId,
    required this.name,
    required this.sourceLabel,
    this.sizeBytes,
    this.sizeText,
    this.isFolder = false,
    this.canBatchZip = false,
  });
  final String deliveryId;
  final String name;
  final String sourceLabel;
  final int? sizeBytes;
  final String? sizeText;
  final bool isFolder;
  final bool canBatchZip;
}

final class AiFileDeliveryCard extends AiTaskEvent {
  const AiFileDeliveryCard({
    required this.items,
    required this.download,
    required this.downloadBhpanZip,
    required this.createTransfer,
  });
  final List<AiFileDeliveryItem> items;
  final Future<AiFileDownloadReceipt> Function(
    String deliveryId,
    String destPath, {
    required bool overwrite,
    required BhpanTransferTask transfer,
  })
  download;
  final Future<AiFileDownloadReceipt> Function(
    List<String> deliveryIds,
    String zipName,
    String destPath, {
    required bool overwrite,
    required BhpanTransferTask transfer,
  })
  downloadBhpanZip;
  final BhpanTransferTask Function() createTransfer;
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
    this.reason, {
    this.actionLabel = '',
    this.agendaId,
    this.mailStatus,
  });
  final int operation;
  final String tool, target, actionLabel;
  final AiLedgerState state;
  final String? reason;
  final String? agendaId;
  final MailSendStatus? mailStatus;
  bool get attention =>
      state == AiLedgerState.uncertain ||
      mailStatus == MailSendStatus.outcomeUnknown;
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
  final int stepId;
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

final class AiAgendaProposal {
  const AiAgendaProposal({
    required this.action,
    required this.isTask,
    required this.title,
    this.start,
    this.end,
    this.allDay = false,
    this.courseName,
    this.note,
  });
  final String action;
  final bool isTask;
  final String title;
  final String? start;
  final String? end;
  final bool allDay;
  final String? courseName;
  final String? note;

  bool get editable => action == 'create' || action == 'update';
}

enum AiFileWriteKind { uploadBhpan, submitSpoc, cloudPrint }

final class AiFileWriteProposal {
  const AiFileWriteProposal({
    required this.kind,
    required this.needsLocalFile,
    required this.destinationLabel,
    this.sourceName,
    this.sourceSize,
    this.sourceOrigin,
    this.resolvedName,
    this.deadline,
    this.allowedExtensions = const [],
    this.existingSubmission,
    this.courseName,
    this.assignmentTitle,
  });
  final AiFileWriteKind kind;
  final bool needsLocalFile;
  final String destinationLabel;
  final String? sourceName;
  final int? sourceSize;
  final String? sourceOrigin;
  final String? resolvedName;
  final String? deadline;
  final List<String> allowedExtensions;
  final String? existingSubmission;
  final String? courseName;
  final String? assignmentTitle;
}

final class AiMailDraftProposal {
  const AiMailDraftProposal({
    required this.sender,
    required this.bindingEpoch,
    required this.send,
    required this.request,
  });

  final String sender;
  final int bindingEpoch;
  final bool send;
  final MailComposeRequest request;
}

final class AiApprovalItem {
  const AiApprovalItem({
    required this.target,
    required this.consequence,
    this.conflicts = const [],
    this.tool = '',
    this.isLocal = false,
    this.agenda,
    this.fileWrite,
    this.mail,
  });
  final String target;
  final String consequence;
  final List<String> conflicts;
  final String tool;
  final bool isLocal;
  final AiAgendaProposal? agenda;
  final AiFileWriteProposal? fileWrite;
  final AiMailDraftProposal? mail;
}

final class AiApprovalEdit {
  const AiApprovalEdit({
    required this.index,
    this.title,
    this.start,
    this.end,
    this.allDay,
    this.clearCourse = false,
    this.note,
    this.localFilePath,
    this.localFileName,
  });
  final int index;
  final String? title;
  final String? start;
  final String? end;
  final bool? allDay;
  final bool clearCourse;
  final String? note;
  final String? localFilePath;
  final String? localFileName;
}

final class AiApprovalDecision {
  const AiApprovalDecision({
    required this.approved,
    this.selectedIndices,
    this.edits = const [],
  });
  final bool approved;
  final List<int>? selectedIndices;
  final List<AiApprovalEdit> edits;
}

final class AiTaskApproval extends AiTaskEvent {
  AiTaskApproval(
    this.operation,
    this.target,
    void Function(bool accepted) respond, {
    this.accept = '确认办理',
    this.reject = '不办理',
    this.items = const [],
  }) : respondDecision = ((decision) => respond(decision.approved));

  const AiTaskApproval.structured({
    required this.operation,
    required this.items,
    required this.respondDecision,
    this.target = '',
    this.accept = '确认办理',
    this.reject = '取消',
  });

  final String accept, reject;
  final String operation, target;
  final List<AiApprovalItem> items;
  final void Function(AiApprovalDecision decision) respondDecision;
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
