import 'package:ubaa_bindings/ubaa_bindings.dart';

enum BridgeAiAgendaAction {
  get_,
  find,
  resolveCourse,
  resolveAssignment,
  confirm,
  reviewConflicts,
  apply,
}

class BridgeAiAgendaCourse {
  final String name;
  final String? teacher;
  final String? code;

  const BridgeAiAgendaCourse({required this.name, this.teacher, this.code});
}

class BridgeAiAgendaReply {
  final BridgeAgendaItem? item;
  final List<String> ids;
  final bool confirmed;
  final String? appliedId;
  final String? courseKey;
  final bool? assignmentFound;
  final bool? overlayVerified;
  final bool unknown;

  const BridgeAiAgendaReply({
    this.item,
    required this.ids,
    required this.confirmed,
    this.appliedId,
    this.courseKey,
    this.assignmentFound,
    this.overlayVerified,
    required this.unknown,
  });
}

class BridgeAiAgendaRequest {
  final BridgeAiAgendaAction action;
  final int? batchSize;
  final String? id;
  final String? date;
  final String? title;
  final BridgeAgendaContent? before;
  final BridgeAgendaContent? after;
  final BridgeAiAgendaSeries? series;
  final BridgeAiAgendaCourse? course;
  final BridgeAiTaskMark? mark;

  const BridgeAiAgendaRequest({
    required this.action,
    this.batchSize,
    this.id,
    this.date,
    this.title,
    this.before,
    this.after,
    this.series,
    this.course,
    this.mark,
  });
}

class BridgeAiAgendaSeries {
  final BridgeAgendaEditScope scope;
  final BridgeAgendaTime? at;
  final String rule;
  final List<BridgeAgendaTime> exdates;
  final String summary;
  final List<BridgeAgendaContent> preview;
  final bool incomplete;

  const BridgeAiAgendaSeries({
    required this.scope,
    this.at,
    required this.rule,
    required this.exdates,
    required this.summary,
    required this.preview,
    required this.incomplete,
  });
}

class BridgeAiTaskMark {
  final BridgeAiTaskOrigin origin;
  final bool completed;

  /// 本地待办的原始发生时间。学校作业键仅由当轮宿主持有。
  final BridgeAgendaTime? at;

  const BridgeAiTaskMark({
    required this.origin,
    required this.completed,
    this.at,
  });
}

enum BridgeAiTaskOrigin { local, assignment, spoc, judge }

enum BridgeAiBusiness {
  bykcSelect,
  bykcDeselect,
  bykcSignIn,
  bykcSignOut,
  loanRenew,
  ihomeFollow,
  ihomeUnfollow,
  ihomeSupport,
  ihomeUnsupport,
  bookingCancel,
  seatCancel,
  venueCancel,
  hangzhouCancel,
  evaluation,
  scanSignin,
  seatReserve,
  venueReserve,
  hangzhouReserve,
  ygdk,
  courseDownload,
  classroomPptExport,
  spocSubmit,
  spocAttachmentDownload,
  spocSubmissionDownload,
  bhpanDownload,
  bhpanPreview,
  bhpanUpload,
  bhpanCreateFolder,
  bhpanRename,
  bhpanMove,
  bhpanCopy,
  bhpanRecycle,
  bhpanRestore,
  bhpanDeleteForever,
  bhpanCreateShare,
  bhpanUpdateShare,
  bhpanCancelShare,
  bhpanSaveReceived,
  bhpanCopyLink,
  bhpanDownloadReceived,
  printUpload,
  scanSave,
  printPreview,
  scanPreview,
  printDelete,
  scanDelete,
}

enum BridgeRecordState {
  shown,
  empty,
  partial,
  stale,
  unavailable,
  needsSelection,
  cancelled,
}

enum BridgeRecordTopic {
  grades,
  boya,
  boyaChosen,
  boyaProgress,
  course,
  spoc,
  judge,
  judgeAll,
  profile,
  card,
  mail,
  network,
  finance,
  health,
  loans,
  seats,
  rooms,
  hangzhou,
  ihome,
  ihomePublic,
  notices,
  exercise,

  boyaFit,
  libraries,
  venues,
  hangzhouVenues,
  courseFiles,
  classroom,
  drive,
  driveTrash,
  driveShares,
  printDocuments,
  printScans,
  printStations,
  printHistory,
  copyHistory,
  scanHistory,
  evaluation,
  signin,
  networkBalance,
  traffic,
  dueSoon,
  overdue,

  loanCount,
  cloudSpace,
  exerciseProgress,
  driveRoots,
}

enum BridgeAiCampus { xueyuanlu, shahe, hangzhou }

class BridgeAiCampusInput {
  final String term;
  final List<BridgeWeek> weeks;
  final int scheduleTtlSeconds;
  final int examTtlSeconds;
  final int spocTtlSeconds;
  final int judgeTtlSeconds;
  final BridgeAiCampus? campus;

  const BridgeAiCampusInput({
    required this.term,
    required this.weeks,
    required this.scheduleTtlSeconds,
    required this.examTtlSeconds,
    required this.spocTtlSeconds,
    required this.judgeTtlSeconds,
    this.campus,
  });
}

class BridgeAiRefresh {
  final String term;
  final String from;
  final String to;
  final List<BridgeAiSource> sources;

  const BridgeAiRefresh({
    required this.term,
    required this.from,
    required this.to,
    required this.sources,
  });
}

enum BridgeAiSource { schedule, exam, spoc, judge, personal, cgyy }
