import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_test_support/ubaa_test_support.dart';

import '../synthetic_bridge.dart';

class AllWritesIntegrationBackend extends SyntheticBridgeBackend {
  bool _bykcSelected = false;
  final List<WriteOperation> committedOperations = <WriteOperation>[];
  final Map<FeatureId, int> featureLoads = <FeatureId, int>{};

  bool get bykcSelected => _bykcSelected;

  @override
  Future<UserSummary?> userInfo() async =>
      signedIn ? const UserSummary(username: '2020000099') : null;

  @override
  Future<FeatureResult> loadFeature(FeatureId feature) async {
    if (!signedIn) {
      throw const BackendException(UbaaErrorCode.authenticationRequired);
    }
    featureLoads.update(feature, (count) => count + 1, ifAbsent: () => 1);
    final details = switch (feature) {
      FeatureId.bykc => <FeatureDetail>[
        FeatureDetail(
          title: '集成课程',
          fields: <FeatureField>[
            const FeatureField(label: '课程 ID', value: '42'),
            FeatureField(label: '已选', value: _bykcSelected ? '是' : '否'),
            FeatureField(label: '状态', value: _bykcSelected ? '已选' : '可选'),
            const FeatureField(label: '可上课', value: '是'),
            const FeatureField(label: '可下课', value: '是'),
          ],
          actions: <FeatureAction>[
            BykcSelectAction(
              courseId: 42,
              eligibility: _bykcSelected
                  ? ActionEligibility.denied
                  : ActionEligibility.allowed,
            ),
            BykcDeselectAction(
              courseId: 42,
              eligibility: _bykcSelected
                  ? ActionEligibility.allowed
                  : ActionEligibility.denied,
            ),
            const BykcSignAction(
              courseId: 42,
              kind: BykcSignKind.signIn,
              eligibility: ActionEligibility.allowed,
              requiresCoordinates: false,
            ),
            const BykcSignAction(
              courseId: 42,
              kind: BykcSignKind.signOut,
              eligibility: ActionEligibility.allowed,
              requiresCoordinates: false,
            ),
          ],
        ),
      ],
      FeatureId.signin => const <FeatureDetail>[
        FeatureDetail(
          title: '课堂集成课程',
          fields: <FeatureField>[
            FeatureField(label: '课程 ID', value: 'signin-course'),
            FeatureField(label: '上课状态', value: '未上课'),
          ],
          actions: <FeatureAction>[
            SigninPerformAction(
              scheduleId: 'signin-course',
              eligibility: ActionEligibility.allowed,
            ),
          ],
        ),
      ],
      FeatureId.libbook => const <FeatureDetail>[
        FeatureDetail(
          title: '集成座位',
          fields: <FeatureField>[
            FeatureField(label: '分区 ID', value: 'display-area-wrong'),
            FeatureField(label: '座位 ID', value: 'display-seat-wrong'),
            FeatureField(label: '日期', value: '1900-01-01'),
            FeatureField(label: '时段', value: 'display-segment-wrong'),
            FeatureField(label: '开始时间', value: '00:00'),
            FeatureField(label: '结束时间', value: '00:01'),
            FeatureField(label: '可预约', value: '否'),
            FeatureField(label: '预约 ID', value: 'booking-1'),
            FeatureField(label: '状态码', value: '1'),
            FeatureField(label: '状态', value: '有效'),
          ],
          actions: <FeatureAction>[
            LibbookReserveAction(
              areaId: 'area-1',
              seatId: 'seat-1',
              day: '2026-09-02',
              segment: '3',
              startTime: '10:00',
              endTime: '12:00',
              eligibility: ActionEligibility.allowed,
            ),
            LibbookCancelAction(
              bookingId: 'booking-1',
              page: 1,
              limit: 20,
              eligibility: ActionEligibility.allowed,
            ),
          ],
        ),
      ],
      FeatureId.cgyy => const <FeatureDetail>[
        FeatureDetail(
          title: '集成研讨室时段',
          fields: <FeatureField>[
            FeatureField(label: '站点 ID', value: '3'),
            FeatureField(label: '日期', value: '2026-09-03'),
            FeatureField(label: '空间 ID', value: '4'),
            FeatureField(label: '空间组 ID', value: '9'),
            FeatureField(label: '时段 ID', value: '5'),
            FeatureField(label: '可预约', value: '是'),
          ],
          actions: <FeatureAction>[
            CgyyReserveAction(
              venueSiteId: 3,
              reservationDate: '2026-09-03',
              spaceId: 4,
              timeId: 5,
              venueSpaceGroupId: 9,
              timeOrdinal: 0,
              eligibility: ActionEligibility.allowed,
            ),
          ],
        ),
        FeatureDetail(
          title: '集成研讨室订单',
          fields: <FeatureField>[
            FeatureField(label: '订单编号', value: '17'),
            FeatureField(label: '订单状态', value: '1'),
            FeatureField(label: '审核状态', value: '1'),
            FeatureField(label: '开始', value: '2099-01-01 10:00:00'),
            FeatureField(label: '结束', value: '2099-01-01 11:00:00'),
          ],
          actions: <FeatureAction>[
            CgyyCancelAction(
              orderId: 17,
              orderStatus: 1,
              checkStatus: 1,
              targetOrderId: 17,
              eligibility: ActionEligibility.allowed,
            ),
          ],
        ),
      ],
      FeatureId.ygdk => const <FeatureDetail>[
        FeatureDetail(
          title: '集成跑步项目',
          fields: <FeatureField>[FeatureField(label: '展示编号已改名', value: '999')],
          actions: <FeatureAction>[
            YgdkSubmitAction(
              classifyId: 31,
              itemId: 7,
              eligibility: ActionEligibility.allowed,
            ),
          ],
        ),
      ],
      FeatureId.evaluation => const <FeatureDetail>[
        FeatureDetail(
          title: '集成评教课程',
          fields: <FeatureField>[
            FeatureField(label: '状态', value: '待评'),
            FeatureField(
              label: '课程 ID',
              value: 'task-evaluation_questionnaire-evaluation_K-EVAL_teacher-evaluation',
            ),
          ],
          actions: <FeatureAction>[
            EvaluationSubmitAction(
              eligibility: ActionEligibility.allowed,
              target: EvaluationSubmitTarget(
                rwid: 'task-evaluation',
                wjid: 'questionnaire-evaluation',
                kcdm: 'K-EVAL',
                bpdm: 'teacher-evaluation',
              ),
            ),
          ],
        ),
      ],
      _ => <FeatureDetail>[FeatureDetail(title: feature.title)],
    };
    return FeatureResult.success(
      summary: feature.title,
      details: details,
      resolvedRoute: ConnectionMode.direct,
    );
  }

  @override
  Future<FeatureResult> loadFeatureQuery(
    FeatureId feature,
    FeatureQuery query,
  ) async {
    if (feature == FeatureId.cgyy &&
        query.view == FeatureQueryView.cgyyPurposeTypes) {
      return const FeatureResult.success(
        details: [
          FeatureDetail(
            title: '合成用途',
            presentation: CgyyPurposePresentation(
              key: 2,
              name: '合成用途',
              isStaticFallback: false,
            ),
          ),
        ],
        resolvedRoute: ConnectionMode.direct,
      );
    }
    return loadFeature(feature);
  }

  ActionResult _record(WriteOperation operation) {
    commitCalls++;
    committedOperations.add(operation);
    if (operation == WriteOperation.bykcSelectCourse) _bykcSelected = true;
    if (operation == WriteOperation.bykcDeselectCourse) _bykcSelected = false;
    return ActionResult(
      operation: operation,
      success: true,
      message: '${operation.title}结果已提交',
    );
  }

  @override
  Future<ActionResult> handleBykcSelect(int courseId) async =>
      _record(WriteOperation.bykcSelectCourse);

  @override
  Future<ActionResult> handleBykcDeselect(int courseId) async =>
      _record(WriteOperation.bykcDeselectCourse);

  @override
  Future<ActionResult> handleBykcSign({
    required int courseId,
    required BykcSignKind kind,
    double? lat,
    double? lng,
  }) async => _record(WriteOperation.bykcSignCourse);

  @override
  Future<SigninScanHandle> handlePrepareSigninScan() async =>
      FakeSigninScanHandle(
        onCommit: (_) async => _record(WriteOperation.signinCommitScan),
      );

  @override
  Future<ActionResult> handleLibbookReserve(
    LibbookReserveAction action,
  ) async => _record(WriteOperation.libbookReserve);

  @override
  Future<ActionResult> handleLibbookCancelBooking(
    LibbookCancelAction action,
  ) async => _record(WriteOperation.libbookCancelBooking);

  @override
  Future<ActionResult> handleYgdkSubmit(YgdkSubmitInput input) async =>
      _record(WriteOperation.ygdkSubmit);

  @override
  Future<ActionResult> handleCgyySubmitReservation(
    CgyySubmitInput input,
  ) async => _record(WriteOperation.cgyySubmitReservation);

  @override
  Future<ActionResult> handleCgyyCancelOrder(int orderId) async =>
      _record(WriteOperation.cgyyCancelOrder);

  @override
  Future<ActionResult> handleEvaluationSubmitCourses(
    List<EvaluationSubmitTarget> targets,
  ) async => _record(WriteOperation.evaluationSubmitCourses);
}
