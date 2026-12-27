import 'package:meta/meta.dart';
import 'package:ubaa_bindings/ubaa_bindings.dart'
    show
        CgyyReservationReceipt,
        EvaluationCourseResult,
        EvaluationSubmitTarget,
        HangzhouCgyyReservationReceipt,
        SpocSubmitReceipt;

import '../bhpan/models.dart';
import '../common/cache_management.dart';
import '../common/error.dart';
import '../common/route.dart';
import '../feature/catalog.dart';

export 'package:ubaa_bindings/ubaa_bindings.dart'
    show
        CgyyReservationReceipt,
        EvaluationCourseOutcome,
        EvaluationCourseResult,
        EvaluationSubmitTarget,
        HangzhouCgyyReservationReceipt,
        ScannedSigninQr,
        SigninQr,
        SpocSubmitReceipt;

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
  String? get telemetryFeature => switch (this) {
    WriteOperation.bhpan => 'bhpan',
    WriteOperation.libraryLoanRenew => 'library_loans',
    _ => feature?.wireName,
  };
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

/// 阳光打卡提交后的安全收据。
@immutable
class YgdkSubmitReceipt {
  const YgdkSubmitReceipt({required this.recordId});

  final int recordId;

  bool get isValid => recordId > 0;
}

extension EvaluationSubmitTargetX on EvaluationSubmitTarget {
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
  final CacheError? cacheFailure;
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
