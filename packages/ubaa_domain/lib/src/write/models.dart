import 'package:meta/meta.dart';

import '../bhpan/models.dart';
import '../common/cache_management.dart';
import '../common/error.dart';
import '../common/route.dart';
import '../feature/catalog.dart';

/// 业务页和助手在用户提交前展示的操作后果。
abstract final class WriteConsequences {
  static const loanRenew = '续借会更新应还日期，并消耗一次续借机会。';
  static const seatCancel = '取消后座位可能被他人预约，无法恢复。';
  static const venueCancel = '取消后时段可能被他人预约，无法恢复。';
}

/// 应用直接写操作类型。
enum WriteOperation {
  bykcSelectCourse,
  bykcDeselectCourse,
  bykcSignCourse,

  /// 已弃用：2026-11-26 学校拒绝该接口，签到统一为二维码。
  /// 见 `docs/protocol/parity/signin.md` 的 2026-11-26 记录。
  signinPerform,
  libbookReserve,
  libbookCancelBooking,
  ygdkSubmit,
  cgyySubmitReservation,
  cgyyCancelOrder,
  evaluationSubmitCourses,
  libraryLoanRenew,
  bhpan,
  spocSubmitAssignment,
  hangzhouCgyySubmitReservation,
  hangzhouCgyyCancelOrder,
  signinCommitScan,
}

extension WriteOperationText on WriteOperation {
  FeatureId? get feature => switch (this) {
    WriteOperation.bykcSelectCourse ||
    WriteOperation.bykcDeselectCourse ||
    WriteOperation.bykcSignCourse => FeatureId.bykc,
    WriteOperation.signinPerform ||
    WriteOperation.signinCommitScan => FeatureId.signin,
    WriteOperation.libbookReserve ||
    WriteOperation.libbookCancelBooking => FeatureId.libbook,
    WriteOperation.cgyySubmitReservation ||
    WriteOperation.cgyyCancelOrder => FeatureId.cgyy,
    WriteOperation.ygdkSubmit => FeatureId.ygdk,
    WriteOperation.evaluationSubmitCourses => FeatureId.evaluation,
    WriteOperation.libraryLoanRenew => null,
    WriteOperation.bhpan => null,
    WriteOperation.spocSubmitAssignment => FeatureId.spoc,
    WriteOperation.hangzhouCgyySubmitReservation ||
    WriteOperation.hangzhouCgyyCancelOrder => FeatureId.hangzhouCgyy,
  };

  String get title => switch (this) {
    WriteOperation.bykcSelectCourse => '博雅选课',
    WriteOperation.bykcDeselectCourse => '博雅退选',
    WriteOperation.bykcSignCourse => '博雅上课',
    WriteOperation.signinPerform => '上课',
    WriteOperation.signinCommitScan => '扫码签到',
    WriteOperation.libbookReserve => '图书馆预约',
    WriteOperation.libbookCancelBooking => '取消图书馆预约',
    WriteOperation.ygdkSubmit => '阳光打卡',
    WriteOperation.cgyySubmitReservation => '研讨室预约',
    WriteOperation.cgyyCancelOrder => '取消研讨室订单',
    WriteOperation.evaluationSubmitCourses => '教学评教',
    WriteOperation.libraryLoanRenew => '图书续借',
    WriteOperation.bhpan => '云盘',
    WriteOperation.spocSubmitAssignment => '提交 SPOC 文件作业',
    WriteOperation.hangzhouCgyySubmitReservation => '杭州空间预约',
    WriteOperation.hangzhouCgyyCancelOrder => '取消杭州预约',
  };

  bool get isIrreversible => switch (this) {
    WriteOperation.bykcDeselectCourse ||
    WriteOperation.libbookCancelBooking ||
    WriteOperation.cgyyCancelOrder ||
    WriteOperation.hangzhouCgyyCancelOrder => false,
    WriteOperation.bykcSelectCourse ||
    WriteOperation.bykcSignCourse ||
    WriteOperation.signinPerform ||
    WriteOperation.libbookReserve ||
    WriteOperation.ygdkSubmit ||
    WriteOperation.cgyySubmitReservation ||
    WriteOperation.evaluationSubmitCourses ||
    WriteOperation.libraryLoanRenew ||
    WriteOperation.bhpan ||
    WriteOperation.spocSubmitAssignment ||
    WriteOperation.hangzhouCgyySubmitReservation ||
    WriteOperation.signinCommitScan => true,
  };
}

/// 课堂签到二维码内容及写入二维码的毫秒时间戳。
@immutable
class SigninQr {
  const SigninQr({required this.content, required this.timestamp});

  final String content;
  final int timestamp;
}

/// 本地解析后的排课及其二维码时间戳。
@immutable
class ScannedSigninQr {
  const ScannedSigninQr({required this.courseId, required this.timestamp});

  final String courseId;
  final String timestamp;
}

/// 研讨室预约提交后的非敏感订单收据。
@immutable
class CgyyReservationReceipt {
  const CgyyReservationReceipt({
    required this.orderId,
    this.venueSiteId,
    this.reservationDate,
    this.orderStatus,
  });

  final int orderId;
  final int? venueSiteId;
  final String? reservationDate;
  final int? orderStatus;
}

/// 杭州空间预约提交后的非敏感订单收据。
@immutable
class HangzhouCgyyReservationReceipt {
  const HangzhouCgyyReservationReceipt({
    required this.orderId,
    required this.tradeNo,
    this.reservationStartDate,
    this.reservationEndDate,
  });

  final int orderId;
  final String tradeNo;
  final String? reservationStartDate;
  final String? reservationEndDate;
}

/// 阳光打卡提交后的安全收据。
@immutable
class YgdkSubmitReceipt {
  const YgdkSubmitReceipt({required this.recordId});

  final int recordId;

  bool get isValid => recordId > 0;
}

/// 一门待评课程的稳定提交目标。
@immutable
class EvaluationSubmitTarget {
  const EvaluationSubmitTarget({
    required this.rwid,
    required this.wjid,
    required this.kcdm,
    this.bpdm,
  });

  final String rwid;
  final String wjid;
  final String kcdm;
  final String? bpdm;

  bool get hasRequiredIdentity =>
      rwid.trim().isNotEmpty &&
      wjid.trim().isNotEmpty &&
      kcdm.trim().isNotEmpty;

  String get selectionKey => <String>[
    _evaluationKeyPart(rwid),
    _evaluationKeyPart(wjid),
    _evaluationKeyPart(kcdm),
    _evaluationKeyPart(bpdm ?? ''),
  ].join('|');
}

String _evaluationKeyPart(String value) => '${value.length}:$value';

/// 单门课程提交后的封闭结果。
enum EvaluationCourseOutcome { success, failure, outcomeUnknown, unattempted }

/// 单门课程的安全提交结果；不包含原始上游正文。
@immutable
class EvaluationCourseResult {
  const EvaluationCourseResult({
    required this.target,
    required this.courseName,
    required this.outcome,
    required this.message,
  });

  final EvaluationSubmitTarget target;
  final String courseName;
  final EvaluationCourseOutcome outcome;
  final String message;
}

/// 一次批量评教提交的封闭结果。
@immutable
class EvaluationBatchResult {
  const EvaluationBatchResult({
    required this.items,
    required this.success,
    required this.outcomeUnknown,
    this.stoppedForUpdate = false,
  });

  final List<EvaluationCourseResult> items;
  final bool success;
  final bool outcomeUnknown;

  final bool stoppedForUpdate;
}

@immutable
final class SpocSubmitSummary {
  const SpocSubmitSummary({
    required this.title,
    required this.courseName,
    required this.fileName,
    required this.byteLen,
    this.dueTime,
    this.pastDue,
    this.lateSubmissionDeadline,
    this.submissionCount,
  });

  final String title, courseName, fileName;
  final int byteLen;
  final String? dueTime, lateSubmissionDeadline;
  final bool? pastDue;
  final int? submissionCount;
}

@immutable
final class SpocSubmitReceipt {
  const SpocSubmitReceipt({
    required this.fileId,
    required this.fileName,
    this.submittedAt,
  });

  final String fileId, fileName;
  final String? submittedAt;
}

/// 统一直接写操作结果；无两阶段意图或全局 `OutcomeUnknown` 语义。
@immutable
final class ActionResult {
  const ActionResult({
    required this.operation,
    required this.success,
    required this.message,
    this.resolvedRoute,
    this.cgyyReceipt,
    this.hangzhouReceipt,
    this.ygdkReceipt,
    this.evaluationResult,
    this.spocReceipt,
    this.bhpanReceipt,
    this.cacheFailure,
    this.issue,
  });

  final WriteOperation operation;
  final bool success;
  final String message;
  final ConnectionMode? resolvedRoute;
  final CgyyReservationReceipt? cgyyReceipt;
  final HangzhouCgyyReservationReceipt? hangzhouReceipt;
  final YgdkSubmitReceipt? ygdkReceipt;
  final EvaluationBatchResult? evaluationResult;
  final SpocSubmitReceipt? spocReceipt;
  final BhpanReceipt? bhpanReceipt;
  final CacheMaintenanceFailure? cacheFailure;
  final UiError? issue;

  ActionResult withIssue(UiError issue) => ActionResult(
    operation: operation,
    success: success,
    message: message,
    resolvedRoute: resolvedRoute,
    cgyyReceipt: cgyyReceipt,
    hangzhouReceipt: hangzhouReceipt,
    ygdkReceipt: ygdkReceipt,
    evaluationResult: evaluationResult,
    spocReceipt: spocReceipt,
    bhpanReceipt: bhpanReceipt,
    cacheFailure: cacheFailure,
    issue: issue,
  );
}
