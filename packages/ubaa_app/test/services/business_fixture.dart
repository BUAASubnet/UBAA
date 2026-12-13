import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/src/bridge/features/bykc/projection.dart';
import 'package:ubaa_app/src/services/assistant_business.dart';
import 'package:ubaa_app/src/store/resource_keys.dart';
import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_test_support/fake_bridge.dart';
import 'package:ubaa_app/src/session/app_session_writes.dart';
import 'package:ubaa_domain/ubaa_domain.dart';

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
  Future<ActionResult> libraryLoanRenew(
    LibraryLoanRenewRequest request, {
    ConnectionMode? expectedRoute,
  }) async {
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
  Future<ActionResult> cgyySubmitReservation(
    CgyySubmitInput input, {
    ConnectionMode? expectedRoute,
  }) => record(input, WriteOperation.cgyySubmitReservation);
  @override
  Future<ActionResult> bykcSignCourse(BykcSignAction action) =>
      record(action.kind, action.operation);
}

FeatureResult signPage(BykcSignKind kind, {bool hasPoint = true}) =>
    bridgeProjectBykcChosen([
      BridgeBykcChosenCourse(
        id: 12,
        courseId: 6,
        courseName: '音乐',
        signEligibility: kind == BykcSignKind.signIn
            ? BridgeActionEligibility.allowed
            : BridgeActionEligibility.denied,
        signOutEligibility: kind == BykcSignKind.signOut
            ? BridgeActionEligibility.allowed
            : BridgeActionEligibility.denied,
        deselectEligibility: BridgeActionEligibility.denied,
        signConfig: BridgeBykcSignConfig(
          signPoints: [
            if (hasPoint) const BridgeBykcSignPoint(lat: 1, lng: 2, radius: 10),
          ],
        ),
      ),
    ], ConnectionMode.direct);

FeatureResult businessPage(List<FeatureDetail> rows) =>
    FeatureResult.success(resolvedRoute: ConnectionMode.direct, details: rows);

Future<void> seatPreferenceCases(
  AssistantBusiness service,
  FakeBridgeSessionClient client,
  HandoffWrites writes,
  String today,
  LibbookTimeSlotPresentation slot,
) async {
  final key = LibbookSeatsKey(
    areaId: 'b',
    day: today,
    segment: slot.id,
    startTime: slot.start,
    endTime: slot.end,
  );
  final original = client.remoteDynamicData[key]! as FeatureResult;
  final other = LibbookReserveAction(
    areaId: 'b',
    seatId: 'd',
    day: today,
    segment: slot.id,
    startTime: slot.start,
    endTime: slot.end,
    eligibility: ActionEligibility.allowed,
  );
  client.remoteDynamicData[key] = businessPage([
    ...original.details,
    FeatureDetail(
      title: '靠窗',
      presentation: LibbookSeatPresentation(
        id: 'd',
        name: '靠窗',
        number: '101',
        status: 1,
        statusName: '空闲',
        areaId: 'b',
        queryDate: today,
        segment: slot.id,
        startTime: slot.start,
        endTime: slot.end,
      ),
      actions: [other],
    ),
  ]);
  var reads = 0;
  Future<void> reserve({
    String? seat,
    bool choose = true,
    bool revoke = false,
    bool wrongField = false,
  }) async {
    var valid = true;
    await service.runVerified(
      BridgeAiBusinessDecision(
        allowChoice: choose,
        fields: [if (seat != null) 'seat'],
        preferred: [],
        plan: BridgeAiBusinessPlan(
          operation: BridgeAiBusiness.seatReserve,
          terms: [?seat],
          exclude: [],
          day: today,
          period: '13:00-15:00',
        ),
      ),
      AiBusinessInteraction(
        choose: (_) async => null,
        confirm: (_, _) async => fail('不重复确认'),
      ),
      sources: BusinessSources(
        seatPreference: () async {
          reads++;
          if (revoke) valid = false;
          return (
            library: null,
            floor: null,
            area: null,
            name: wrongField ? '101' : '靠窗',
            seat: null,
          );
        },
      ),
      prompt: '$today 13:00-15:00 预约座位${seat ?? ''}',
      fullAccess: true,
      current: () async => valid,
    );
  }

  final before = writes.sent.length;
  await reserve(choose: false);
  expect(writes.sent, hasLength(before));
  expect(reads, 0);
  await reserve(revoke: true);
  expect(writes.sent, hasLength(before));
  await reserve(wrongField: true);
  expect((writes.sent.last as LibbookReserveAction).seatId, 'c');
  await reserve();
  expect(writes.sent.last, other);
  await reserve(seat: '01');
  expect((writes.sent.last as LibbookReserveAction).seatId, 'c');
  await reserve(seat: '1');
  expect(writes.sent, hasLength(before + 3));
  writes.sent.removeRange(before, writes.sent.length);
  client.remoteDynamicData[key] = original;
}
