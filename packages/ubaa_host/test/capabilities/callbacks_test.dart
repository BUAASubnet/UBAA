import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_platform/ubaa_platform.dart';
import 'package:ubaa_ui/ubaa_ui.dart';
import '../support/host/recording_backend.dart' show FixtureRecordingBackend;
import '../support/host/fakes.dart' show FixtureHostReadOnlyBackend;
import '../support/host_harness.dart';

void _registerCallbackTests() {
  testWidgets('共享宿主完整连接登录页与主界面回调', (tester) async {
    final backend = FixtureRecordingBackend();
    final vault = MemoryCredentialVault();
    final photo = const YgdkPhotoInput(
      bytes: <int>[1, 2, 3],
      fileName: 'fixture.jpg',
      mimeType: 'image/jpeg',
    );
    final picker = MemoryPhotoPicker(photo: photo);
    final permissions = MemoryPermissionGateway(
      initial: <PlatformPermission, PlatformPermissionStatus>{
        PlatformPermission.photos: PlatformPermissionStatus.granted,
        PlatformPermission.foregroundLocation: PlatformPermissionStatus.granted,
      },
    );
    final locations = MemoryLocationProvider(
      location: PlatformLocation(lat: 39.9, lng: 116.3),
    );

    await tester.pumpWidget(
      buildTestHost(
        backend: backend,
        credentialVault: vault,
        photoPicker: picker,
        permissionGateway: permissions,
        locationProvider: locations,
        initialDestination: UiDestination.campus,
      ),
    );
    await tester.pumpAndSettle();

    final login = tester.widget<UbaaLoginView>(find.byType(UbaaLoginView));
    expect(<Object?>[
      login.onUsernameChanged,
      login.onPasswordChanged,
      login.onCaptchaChanged,
      login.onRememberPasswordChanged,
      login.onAutoLoginChanged,
      login.onSubmit,
    ], everyElement(isA<Function>()));
    login.onUsernameChanged('student-fixture');
    login.onPasswordChanged('fixture-password');
    login.onCaptchaChanged('1234');
    login.onRememberPasswordChanged(true);
    login.onAutoLoginChanged(true);
    await tester.pumpAndSettle();
    login.onSubmit();
    await tester.pumpAndSettle();

    expect(backend.lastLogin?.username, 'student-fixture');
    expect(backend.lastLogin?.password, 'fixture-password');
    expect(backend.lastLogin?.captcha, '1234');
    expect(backend.lastLogin?.rememberPassword, isTrue);
    expect(backend.lastLogin?.autoLogin, isTrue);
    expect(backend.lastLogin?.routePolicy, RoutePolicy.auto);
    expect(vault.saveCount, 1);

    var shell = tester.widget<UbaaMainShell>(find.byType(UbaaMainShell));
    expect(shell.files.onPreviewBhpanFile, isNull);
    expect(shell.initialDestination, UiDestination.campus);
    backend.resetReadCalls();
    await shell.reads.onRefresh();
    expect(backend.loadedFeatures, [
      FeatureId.signin,
      FeatureId.spoc,
      FeatureId.judge,
      FeatureId.ygdk,
      FeatureId.exam,
    ]);
    expect(backend.queryCalls.map((call) => (call.feature, call.query.view)), [
      (FeatureId.bykc, FeatureQueryView.bykcChosenCourses),
      (FeatureId.cgyy, FeatureQueryView.cgyyOrders),
      (FeatureId.schedule, FeatureQueryView.scheduleTerms),
    ]);

    backend.resetReadCalls();
    await shell.reads.onRetryFeature(FeatureId.judge);
    expect(backend.loadedFeatures, <FeatureId>[FeatureId.judge]);
    expect(backend.queryCalls, isEmpty);

    const query = FeatureQuery(view: FeatureQueryView.scheduleWeek, week: 3);
    backend.resetReadCalls();
    await shell.reads.onFeatureQuery!(FeatureId.schedule, query);
    expect(backend.loadedFeatures, isEmpty);
    expect(backend.queryCalls, hasLength(1));
    expect(backend.queryCalls.single.feature, FeatureId.schedule);
    // App 冻结批量键后转发独立查询对象，宿主合同约束全部参数保真。
    expect(backend.queryCalls.single.query.hasSameParameters(query), isTrue);
    expect(backend.queryCalls.single.query.view, FeatureQueryView.scheduleWeek);
    expect(backend.queryCalls.single.query.week, 3);

    final selectIntent = await shell.details.onPrepareBykcWrite!(
      WriteOperation.bykcSelectCourse,
      41001,
    );
    expect(selectIntent.operation, WriteOperation.bykcSelectCourse);
    expect(selectIntent.intentId, 'intent-bykc-select');
    expect(backend.bykcSelectCourseId, 41001);

    final deselectIntent = await shell.details.onPrepareBykcWrite!(
      WriteOperation.bykcDeselectCourse,
      41002,
    );
    expect(deselectIntent.operation, WriteOperation.bykcDeselectCourse);
    expect(deselectIntent.intentId, 'intent-bykc-deselect');
    expect(backend.bykcDeselectCourseId, 41002);

    final signIntent = await shell.details.onPrepareBykcSignWrite!(
      const BykcSignAction(
        courseId: 41003,
        kind: BykcSignKind.signIn,
        eligibility: ActionEligibility.allowed,
        requiresCoordinates: false,
      ),
    );
    expect(signIntent.operation, WriteOperation.bykcSignCourse);
    expect(signIntent.intentId, 'intent-bykc-sign');
    expect(backend.bykcSign?.courseId, 41003);
    expect(backend.bykcSign?.signType, 1);
    expect(backend.bykcSign?.lat, isNull);
    expect(backend.bykcSign?.lng, isNull);
    expect(locations.requestCount, 0);
    expect(
      permissions.requests,
      isNot(contains(PlatformPermission.foregroundLocation)),
    );

    await shell.details.onPrepareBykcSignWrite!(
      const BykcSignAction(
        courseId: 41003,
        kind: BykcSignKind.signOut,
        eligibility: ActionEligibility.allowed,
        requiresCoordinates: true,
      ),
    );
    expect(backend.bykcSign?.signType, 2);
    expect(backend.bykcSign?.lat, 39.9);
    expect(backend.bykcSign?.lng, 116.3);
    expect(locations.requestCount, 1);
    expect(
      permissions.requests,
      contains(PlatformPermission.foregroundLocation),
    );

    await shell.write.onDiscardWriteIntent!(' intent-bykc-sign ');
    expect(backend.discardedIntentId, 'intent-bykc-sign');

    final qr = await shell.details.signinAccess.fetchQr!(
      'signin-course-41004',
      Duration.zero,
    );
    expect(qr, '合成二维码');
    expect(backend.signinQrRead, ('signin-course-41004', Duration.zero));
    expect(backend.signinCourseId, isNull);

    final libbookCancelIntent = await shell.loans.libbookAccess.prepareCancel!(
      const LibbookCancelAction(
        bookingId: ' booking-41005 ',
        page: 2,
        limit: 10,
        eligibility: ActionEligibility.allowed,
      ),
    );
    expect(libbookCancelIntent.operation, WriteOperation.libbookCancelBooking);
    expect(libbookCancelIntent.intentId, 'intent-libbook-cancel');
    expect(backend.libbookCancellationId, 'booking-41005');
    expect(backend.libbookCancellationPage, 2);
    expect(backend.libbookCancellationLimit, 10);

    final cgyyCancelIntent = await shell.details.cgyyAccess.prepareCancel!(
      const CgyyCancelAction(
        orderId: 41006,
        orderStatus: 1,
        checkStatus: 2,
        targetOrderId: 41006,
        eligibility: ActionEligibility.allowed,
      ),
    );
    expect(cgyyCancelIntent.operation, WriteOperation.cgyyCancelOrder);
    expect(cgyyCancelIntent.intentId, 'intent-cgyy-cancel');
    expect(backend.cgyyCancellationId, 41006);

    const libbookAction = LibbookReserveAction(
      areaId: ' area-41007 ',
      seatId: ' seat-41008 ',
      day: ' 2099-04-09 ',
      segment: ' segment-41010 ',
      startTime: ' 08:11 ',
      endTime: ' 09:12 ',
      eligibility: ActionEligibility.allowed,
    );
    final reserveIntent = await shell.loans.libbookAccess.prepareReserve!(
      libbookAction,
    );
    expect(reserveIntent.operation, WriteOperation.libbookReserve);
    expect(reserveIntent.intentId, 'intent-libbook-reserve');
    expect(backend.libbookReservation?.areaId, 'area-41007');
    expect(backend.libbookReservation?.seatId, 'seat-41008');
    expect(backend.libbookReservation?.day, '2099-04-09');
    expect(backend.libbookReservation?.segment, 'segment-41010');
    expect(backend.libbookReservation?.startTime, '08:11');
    expect(backend.libbookReservation?.endTime, '09:12');

    const writePhoto = YgdkPhotoInput(
      bytes: <int>[41, 13, 14],
      fileName: 'activity-41015.jpg',
      mimeType: 'image/jpeg',
    );
    const ygdkInput = YgdkSubmitInput(
      action: YgdkSubmitAction(
        classifyId: 41014,
        itemId: 41016,
        eligibility: ActionEligibility.allowed,
      ),
      startTime: '2099-04-17 08:17',
      endTime: '2099-04-17 09:18',
      place: ' playground-41019 ',
      shareToSquare: true,
      photo: writePhoto,
    );
    final ygdkIntent = await shell.details.ygdkAccess.prepareSubmit!(ygdkInput);
    expect(ygdkIntent.operation, WriteOperation.ygdkSubmit);
    expect(ygdkIntent.intentId, 'intent-ygdk-submit');
    expect(backend.ygdkInput?.action.classifyId, 41014);
    expect(backend.ygdkInput?.action.itemId, 41016);
    expect(backend.ygdkInput?.startTime, '2099-04-17 08:17');
    expect(backend.ygdkInput?.endTime, '2099-04-17 09:18');
    expect(backend.ygdkInput?.place, 'playground-41019');
    expect(backend.ygdkInput?.shareToSquare, isTrue);
    expect(backend.ygdkInput?.photo.bytes, <int>[41, 13, 14]);
    expect(backend.ygdkInput?.photo.fileName, 'activity-41015.jpg');
    expect(backend.ygdkInput?.photo.mimeType, 'image/jpeg');

    const cgyyInput = CgyySubmitInput(
      actions: <CgyyReserveAction>[
        CgyyReserveAction(
          venueSiteId: 41020,
          reservationDate: ' 2099-04-21 ',
          spaceId: 41022,
          timeId: 41023,
          venueSpaceGroupId: 41024,
          timeOrdinal: 0,
          eligibility: ActionEligibility.allowed,
        ),
      ],
      phone: ' fixture-phone-41025 ',
      theme: ' fixture-theme-41026 ',
      purposeType: 41027,
      joinerNum: 41028,
      activityContent: ' fixture-content-41029 ',
      joiners: ' fixture-joiners-41030 ',
      isPhilosophySocialSciences: true,
      isOffSchoolJoiner: false,
    );
    final cgyyIntent = await shell.details.cgyyAccess.prepareSubmit!(cgyyInput);
    expect(cgyyIntent.operation, WriteOperation.cgyySubmitReservation);
    expect(cgyyIntent.intentId, 'intent-cgyy-submit');
    expect(backend.cgyyInput?.actions.single.venueSiteId, 41020);
    expect(backend.cgyyInput?.actions.single.reservationDate, '2099-04-21');
    expect(backend.cgyyInput?.actions, hasLength(1));
    expect(backend.cgyyInput?.actions.single.spaceId, 41022);
    expect(backend.cgyyInput?.actions.single.timeId, 41023);
    expect(backend.cgyyInput?.actions.single.venueSpaceGroupId, 41024);
    expect(backend.cgyyInput?.actions.single.timeOrdinal, 0);
    expect(backend.cgyyInput?.phone, 'fixture-phone-41025');
    expect(backend.cgyyInput?.theme, 'fixture-theme-41026');
    expect(backend.cgyyInput?.purposeType, 41027);
    expect(backend.cgyyInput?.joinerNum, 41028);
    expect(backend.cgyyInput?.activityContent, 'fixture-content-41029');
    expect(backend.cgyyInput?.joiners, 'fixture-joiners-41030');
    expect(backend.cgyyInput?.isPhilosophySocialSciences, isTrue);
    expect(backend.cgyyInput?.isOffSchoolJoiner, isFalse);

    const evaluationTargets = <EvaluationSubmitTarget>[
      EvaluationSubmitTarget(
        rwid: ' task-41031 ',
        wjid: ' questionnaire-41032 ',
        kcdm: ' course-code-41033 ',
        bpdm: ' teacher-code-41034 ',
      ),
      EvaluationSubmitTarget(
        rwid: ' task-41035 ',
        wjid: ' questionnaire-41036 ',
        kcdm: ' course-code-41037 ',
        bpdm: '   ',
      ),
    ];
    final evaluationIntent = await shell.details.evaluationAccess.prepareWrite!(
      evaluationTargets,
    );
    expect(evaluationIntent.operation, WriteOperation.evaluationSubmitCourses);
    expect(evaluationIntent.intentId, 'intent-evaluation-submit');
    expect(
      backend.evaluationTargets
          ?.map(
            (target) => (
              rwid: target.rwid,
              wjid: target.wjid,
              kcdm: target.kcdm,
              bpdm: target.bpdm,
            ),
          )
          .toList(growable: false),
      <({String rwid, String wjid, String kcdm, String? bpdm})>[
        (
          rwid: 'task-41031',
          wjid: 'questionnaire-41032',
          kcdm: 'course-code-41033',
          bpdm: 'teacher-code-41034',
        ),
        (
          rwid: 'task-41035',
          wjid: 'questionnaire-41036',
          kcdm: 'course-code-41037',
          bpdm: null,
        ),
      ],
    );

    final commitResult = await shell.write.onCommitWrite!(
      'intent-commit-41052',
    );
    expect(backend.committedIntentId, 'intent-commit-41052');
    expect(commitResult, same(FixtureRecordingBackend.commitResult));

    expect(await shell.details.ygdkAccess.pickPhoto!(), same(photo));
    expect(permissions.requests, <PlatformPermission>[
      PlatformPermission.foregroundLocation,
      PlatformPermission.photos,
    ]);

    backend.resetReadCalls();
    await shell.details.ygdkAccess.refreshAfterWrite!(
      expectedRoute: ConnectionMode.webvpn,
    );
    expect(backend.loadedFeatures, isEmpty);
    expect(backend.queryCalls, isEmpty);
    expect(backend.ygdkOverviewRoutes, <ConnectionMode>[ConnectionMode.webvpn]);
    expect(
      backend.ygdkRecordReads,
      <({ConnectionMode route, int page, int size})>[
        (route: ConnectionMode.webvpn, page: 1, size: 20),
      ],
    );

    shell.session.onRoutePolicyChanged(RoutePolicy.webvpn);
    await tester.pumpAndSettle();
    shell = tester.widget<UbaaMainShell>(find.byType(UbaaMainShell));
    expect(shell.session.routePolicy, RoutePolicy.webvpn);
    // 未接入应用服务的后端不提供隐私与统计条目。
    expect(shell.app.appService, isNull);

    expect(vault.hasValue, isTrue);
    await shell.session.onLogout();
    expect(vault.hasValue, isTrue);
    // 已退出页面的回调不能继续清理；重新显式登录后由当前页面执行。
    await expectLater(
      shell.session.onLogoutAndClearAccount(),
      throwsA(isA<BackendException>()),
    );
    await tester.pumpAndSettle();
    final relogin = tester.widget<UbaaLoginView>(find.byType(UbaaLoginView));
    relogin.onPasswordChanged('fixture-password');
    relogin.onSubmit();
    await tester.pumpAndSettle();
    shell = tester.widget<UbaaMainShell>(find.byType(UbaaMainShell));
    await shell.session.onLogoutAndClearAccount();
    expect(vault.hasValue, isFalse);
    expect(vault.clearCount, 1);
    await tester.pumpAndSettle();
    expect(backend.logoutCalls, 2);
    expect(find.byType(UbaaLoginView), findsOneWidget);
  });
}

void main() {
  _registerCallbackTests();

  test('应用控制器按写入类型回读并核对研讨室订单', () async {
    final backend = FixtureRecordingBackend()..signedIn = true;
    final controller = AppController(backend: backend);
    addTearDown(controller.dispose);
    await controller.initialize();

    const featureRoutes = <WriteOperation, FeatureId>{
      WriteOperation.bykcSelectCourse: FeatureId.bykc,
      WriteOperation.bykcDeselectCourse: FeatureId.bykc,
      WriteOperation.bykcSignCourse: FeatureId.bykc,
      WriteOperation.signinPerform: FeatureId.signin,
    };
    for (final route in featureRoutes.entries) {
      backend.resetReadCalls();
      await controller.refreshAfterWrite(route.key);
      expect(backend.loadedFeatures, <FeatureId>[route.value]);
      expect(backend.queryCalls, isEmpty);
    }
    backend.resetReadCalls();
    await controller.refreshAfterWrite(WriteOperation.ygdkSubmit);
    expect(backend.loadedFeatures, isEmpty);
    expect(backend.queryCalls, isEmpty);
    expect(backend.ygdkOverviewRoutes, isEmpty);
    expect(backend.ygdkRecordReads, isEmpty);

    backend.resetReadCalls();
    await controller.refreshAfterWrite(WriteOperation.evaluationSubmitCourses);
    expect(backend.loadedFeatures, isEmpty);
    expect(backend.queryCalls, isEmpty);
    expect(backend.evaluationReadbackRoutes, isEmpty);
    await controller.refreshEvaluationAfterWrite(
      expectedRoute: ConnectionMode.webvpn,
    );
    expect(backend.evaluationReadbackRoutes, <ConnectionMode>[
      ConnectionMode.webvpn,
    ]);
    for (final operation in <WriteOperation>[
      WriteOperation.libbookReserve,
      WriteOperation.libbookCancelBooking,
    ]) {
      backend.resetReadCalls();
      await controller.refreshAfterWrite(operation);
      expect(backend.loadedFeatures, isEmpty);
      expect(backend.queryCalls, hasLength(1));
      expect(backend.queryCalls.single.feature, FeatureId.libbook);
      expect(
        backend.queryCalls.single.query.view,
        FeatureQueryView.libbookBookings,
      );
    }
    backend.resetReadCalls();
    await controller.refreshAfterWrite(WriteOperation.cgyySubmitReservation);
    expect(backend.loadedFeatures, isEmpty);
    expect(backend.queryCalls, hasLength(1));
    expect(backend.queryCalls.single.feature, FeatureId.cgyy);
    expect(backend.queryCalls.single.query.view, FeatureQueryView.cgyyOrders);
    expect(
      await controller.matchesCgyyReceipt(
        const CgyyReservationReceipt(orderId: 41999),
      ),
      isTrue,
    );
    expect(
      await controller.matchesCgyyReceipt(
        const CgyyReservationReceipt(orderId: 41998),
      ),
      isFalse,
    );
    backend.resetReadCalls();
    expect(
      await controller.verifyCgyyCancellation(
        orderId: 41006,
        expectedRoute: ConnectionMode.direct,
      ),
      isTrue,
    );
    expect(
      backend.queryCalls.map((call) => call.query.view),
      <FeatureQueryView>[
        FeatureQueryView.cgyyOrders,
        FeatureQueryView.cgyyOrderDetail,
      ],
    );

    final evaluationIntent = await controller
        .prepareEvaluationWrite(const <EvaluationSubmitTarget>[
          EvaluationSubmitTarget(
            rwid: 'task-41031',
            wjid: 'questionnaire-41032',
            kcdm: 'course-code-41033',
            bpdm: 'teacher-code-41034',
          ),
        ]);
    await controller.setRoutePolicy(RoutePolicy.webvpn);
    backend.resetReadCalls();
    await controller.refreshEvaluationAfterWrite(
      expectedRoute: evaluationIntent.resolvedRoute,
    );
    expect(backend.evaluationReadbackRoutes, <ConnectionMode>[
      ConnectionMode.direct,
    ]);
  });

  testWidgets('宿主只为支持预览的平台连接云盘预览回调', (tester) async {
    final previewer = _Previewer();
    await tester.pumpWidget(
      buildTestHost(
        backend: FixtureHostReadOnlyBackend(),
        bhpanFilePreviewer: previewer,
      ),
    );
    await tester.pumpAndSettle();
    final shell = tester.widget<UbaaMainShell>(find.byType(UbaaMainShell));
    var current = true;
    expect(
      await shell.files.onPreviewBhpanFile!('报告.pdf', () => current),
      isNull,
    );
    expect(previewer.name, '报告.pdf');
    current = false;
    expect(previewer.current!(), false);
  });
}

class _Previewer implements BhpanFilePreviewer {
  String? name;
  bool Function()? current;

  @override
  bool get isAvailable => true;

  @override
  Future<BhpanDownloadDestination?> select(
    String name,
    bool Function() current,
  ) async {
    this.name = name;
    this.current = current;
    return null;
  }
}
