import 'package:ubaa_app/src/session/app_session_writes.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_bindings/ubaa_bindings.dart';

BridgeAiBusinessDecision decisionFor(BridgeAiBusiness operation) =>
    BridgeAiBusinessDecision(
      allowChoice: false,
      preferred: const [],
      plan: BridgeAiBusinessPlan(
        operation: operation,
        terms: const [],
        exclude: const [],
      ),
    );

class LoanWrites implements AppSessionWrites {
  final sent = <Object>[];
  bool unknown = false;
  @override
  Future<ActionResult> libraryLoanRenew(LibraryLoanRenewRequest request) async {
    sent.add(request);
    if (unknown) throw StateError('不能显示的异常正文');
    return const ActionResult(
      operation: WriteOperation.libraryLoanRenew,
      success: true,
      message: '续借到合成日期',
    );
  }

  @override
  Future<ActionResult> bykcDeselectCourse(BykcDeselectAction action) async {
    sent.add(action.courseId);
    return const ActionResult(
      operation: WriteOperation.bykcDeselectCourse,
      success: true,
      message: '已退选',
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => throw StateError('意外写入');
}

class HandoffWrites extends LoanWrites {
  @override
  Future<ActionResult> bykcSelectCourse(BykcSelectAction action) =>
      record(action, action.operation);
  @override
  Future<ActionResult> evaluationSubmitCourses(
    List<EvaluationSubmitTarget> targets,
  ) async {
    sent.add(targets.single);
    return ActionResult(
      operation: WriteOperation.evaluationSubmitCourses,
      success: false,
      message: '不可当作成功',
      evaluationResult: EvaluationBatchResult(
        success: false,
        outcomeUnknown: true,
        items: [
          EvaluationCourseResult(
            target: targets.single,
            courseName: '课程',
            outcome: EvaluationCourseOutcome.outcomeUnknown,
            message: '未知',
          ),
        ],
      ),
    );
  }

  @override
  Future<ActionResult> hangzhouCgyyCancelOrder(
    HangzhouCgyyCancelAction action, {
    required String reason,
  }) => record((action.orderId, reason), action.operation);
  @override
  Future<ActionResult> cgyyCancelOrder(CgyyCancelAction action) =>
      record(action.targetOrderId!, action.operation);
  @override
  Future<ActionResult> libbookCancelBooking(LibbookCancelAction action) =>
      record(action.bookingId, action.operation);
  Future<ActionResult> record(Object input, WriteOperation operation) async {
    sent.add(input);
    if (unknown) throw StateError('提交失联');
    return ActionResult(operation: operation, success: true, message: '合成回执');
  }

  @override
  Future<ActionResult> ygdkSubmit(YgdkSubmitInput input) =>
      record(input, WriteOperation.ygdkSubmit);
  @override
  Future<ActionResult> libbookReserve(LibbookReserveAction action) =>
      record(action, action.operation);
  @override
  Future<ActionResult> hangzhouCgyySubmitReservation(
    HangzhouCgyySubmitInput input,
  ) => record(input, WriteOperation.hangzhouCgyySubmitReservation);
  @override
  Future<ActionResult> cgyySubmitReservation(CgyySubmitInput input) =>
      record(input, WriteOperation.cgyySubmitReservation);
  @override
  Future<ActionResult> bykcSignCourse(
    BykcSignAction action, {
    double? lat,
    double? lng,
  }) => record((action.kind, lat, lng), action.operation);
}

FeatureResult businessPage(List<FeatureDetail> rows) =>
    FeatureResult.success(resolvedRoute: ConnectionMode.direct, details: rows);
