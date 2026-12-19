import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_platform/ubaa_platform.dart';
import 'package:ubaa_test_support/privacy.dart' show acceptedPrivacyPreferences;
import 'package:ubaa_test_support/recovery.dart' show widgetAccounts;
import 'package:ubaa_test_support/ubaa_test_support.dart';
import 'package:ubaa_ui/ubaa_ui.dart';
import '../support/host/fakes.dart' show fixtureHostReadOnlyBackend;
import '../support/host/recording_backend.dart' show FixtureRecordingBackend;
import '../support/host_harness.dart';

void _registerCallbackTests() {
  testWidgets('生产宿主把壳层读写与位置权限回调一一接到 BridgeAdapter', (tester) async {
    final backend = FixtureRecordingBackend();
    final vault = MemoryCredentialVault();
    final locations = MemoryLocationProvider(
      location: PlatformLocation(lat: 39.9, lng: 116.3),
    );
    const photo = YgdkPhotoInput(
      bytes: <int>[41, 13, 14],
      fileName: 'activity-41015.jpg',
      mimeType: 'image/jpeg',
    );
    final picker = MemoryPhotoPicker(photo: photo);
    final permissions = MemoryPermissionGateway(
      initial: <PlatformPermission, PlatformPermissionStatus>{
        PlatformPermission.foregroundLocation: PlatformPermissionStatus.granted,
        PlatformPermission.photos: PlatformPermissionStatus.granted,
      },
    );

    await tester.pumpWidget(
      buildTestHost(
        backend: backend.adapter,
        localAccountStore: MemoryLocalAccountStore(),
        preferenceValues: acceptedPrivacyPreferences(),
        credentialVault: vault,
        photoPicker: picker,
        permissionGateway: permissions,
        locationProvider: locations,
      ),
    );
    await tester.pumpAndSettle();

    final login = tester.widget<UbaaLoginView>(find.byType(UbaaLoginView));
    login.onUsernameChanged('student-fixture');
    login.onPasswordChanged('fixture-password');
    login.onRememberPasswordChanged(true);
    login.onAutoLoginChanged(true);
    login.onSubmit();
    await tester.pump();
    var shell = tester.widget<UbaaMainShell>(find.byType(UbaaMainShell));
    expect(shell.user?.username, 'student-fixture');

    backend.resetReadCalls();
    await shell.reads.onRetryFeature(FeatureId.judge);
    expect(backend.fetchedCoreSlots, contains(CoreSlotId.judgeSummaries));

    const query = FeatureQuery(
      view: FeatureQueryView.scheduleWeek,
      term: '2026-2027-1',
      week: 3,
    );
    backend.resetReadCalls();
    await shell.reads.onFeatureQuery!(FeatureId.schedule, query);
    expect(backend.fetchedDynamicSlots, <DynamicResourceKey>[
      const ScheduleWeekKey(term: '2026-2027-1', week: 3),
    ]);

    final selectResult = await shell.details.onBykcCourseAction!(
      WriteOperation.bykcSelectCourse,
      41001,
    );
    expect(selectResult.operation, WriteOperation.bykcSelectCourse);

    final deselectResult = await shell.details.onBykcCourseAction!(
      WriteOperation.bykcDeselectCourse,
      41002,
    );
    expect(deselectResult.operation, WriteOperation.bykcDeselectCourse);

    final signNoGps = await shell.details.onBykcSign!(
      const BykcSignAction(
        courseId: 41003,
        kind: BykcSignKind.signIn,
        eligibility: ActionEligibility.allowed,
        requiresCoordinates: false,
      ),
    );
    expect(signNoGps.operation, WriteOperation.bykcSignCourse);
    expect(locations.requestCount, 0);

    await shell.details.onBykcSign!(
      const BykcSignAction(
        courseId: 41003,
        kind: BykcSignKind.signOut,
        eligibility: ActionEligibility.allowed,
        requiresCoordinates: true,
      ),
    );
    expect(locations.requestCount, 1);
    expect(
      permissions.requests,
      contains(PlatformPermission.foregroundLocation),
    );

    final libbookCancel = await shell.loans.libbookAccess.cancel!(
      const LibbookCancelAction(
        bookingId: 'booking-41005',
        page: 2,
        limit: 10,
        eligibility: ActionEligibility.allowed,
      ),
    );
    expect(libbookCancel.operation, WriteOperation.libbookCancelBooking);

    final cgyyCancel = await shell.details.cgyyAccess.cancel!(
      const CgyyCancelAction(
        orderId: 41006,
        orderStatus: 1,
        checkStatus: 2,
        targetOrderId: 41006,
        eligibility: ActionEligibility.allowed,
      ),
    );
    expect(cgyyCancel.operation, WriteOperation.cgyyCancelOrder);

    const libbookAction = LibbookReserveAction(
      areaId: 'area-41007',
      seatId: 'seat-41008',
      day: '2099-04-09',
      segment: 'segment-41010',
      startTime: '08:11',
      endTime: '09:12',
      eligibility: ActionEligibility.allowed,
    );
    final reserveResult = await shell.loans.libbookAccess.reserve!(
      libbookAction,
    );
    expect(reserveResult.operation, WriteOperation.libbookReserve);

    const ygdkInput = YgdkSubmitInput(
      action: YgdkSubmitAction(
        classifyId: 41014,
        itemId: 41016,
        eligibility: ActionEligibility.allowed,
      ),
      startTime: '2099-04-17 08:17',
      endTime: '2099-04-17 09:18',
      place: 'playground-41019',
      shareToSquare: true,
      photo: photo,
    );
    final ygdkResult = await shell.details.ygdkAccess.submit!(ygdkInput);
    expect(ygdkResult.operation, WriteOperation.ygdkSubmit);

    const cgyyInput = CgyySubmitInput(
      actions: <CgyyReserveAction>[
        CgyyReserveAction(
          venueSiteId: 41020,
          reservationDate: '2099-04-21',
          spaceId: 41022,
          timeId: 41023,
          venueSpaceGroupId: 41024,
          timeOrdinal: 0,
          eligibility: ActionEligibility.allowed,
        ),
      ],
      phone: 'fixture-phone-41025',
      theme: 'fixture-theme-41026',
      purposeType: 41027,
      joinerNum: 41028,
      activityContent: 'fixture-content-41029',
      joiners: 'fixture-joiners-41030',
      isPhilosophySocialSciences: true,
      isOffSchoolJoiner: false,
    );
    final cgyyResult = await shell.details.cgyyAccess.submit!(cgyyInput);
    expect(cgyyResult.operation, WriteOperation.cgyySubmitReservation);

    const evaluationTargets = <EvaluationSubmitTarget>[
      EvaluationSubmitTarget(
        rwid: 'task-41031',
        wjid: 'questionnaire-41032',
        kcdm: 'course-code-41033',
        bpdm: 'teacher-code-41034',
      ),
    ];
    final evalResult = await shell.details.evaluationAccess.submit!(
      evaluationTargets,
    );
    expect(evalResult.operation, WriteOperation.evaluationSubmitCourses);
    expect(backend.writeOperations, <WriteOperation>[
      WriteOperation.bykcSelectCourse,
      WriteOperation.bykcDeselectCourse,
      WriteOperation.bykcSignCourse,
      WriteOperation.bykcSignCourse,
      WriteOperation.libbookCancelBooking,
      WriteOperation.cgyyCancelOrder,
      WriteOperation.libbookReserve,
      WriteOperation.ygdkSubmit,
      WriteOperation.cgyySubmitReservation,
      WriteOperation.evaluationSubmitCourses,
    ]);

    expect(await shell.details.ygdkAccess.pickPhoto!(), same(photo));
    expect(permissions.requests, <PlatformPermission>[
      PlatformPermission.foregroundLocation,
      PlatformPermission.photos,
    ]);

    await shell.session.onResetNetworkRouting!();
    expect(backend.client.resetNetworkRoutingCalls, 1);

    expect(shell.app.appService, isNull);
    expect(vault.hasValue, isTrue);
    await tester.runAsync(shell.session.onLogout);
    expect(vault.hasValue, isTrue);
    await expectLater(
      shell.session.onLogoutAndClearAccount(),
      throwsA(isA<BackendException>()),
    );
    await tester.pumpAndSettle();

    final relogin = tester.widget<UbaaLoginView>(find.byType(UbaaLoginView));
    relogin.onPasswordChanged('fixture-password');
    relogin.onSubmit();
    await tester.pump();
    shell = tester.widget<UbaaMainShell>(find.byType(UbaaMainShell));
    await tester.runAsync(shell.session.onLogoutAndClearAccount);
    expect(vault.hasValue, isFalse);
    expect(vault.clearCount, 1);
    await tester.pumpAndSettle();
    expect(backend.logoutCalls, 2);
    expect(find.byType(UbaaLoginView), findsOneWidget);
  });

  testWidgets('宿主只为支持预览的平台连接云盘预览回调', (tester) async {
    final accounts = await widgetAccounts(tester);
    final previewer = _Previewer();
    await tester.pumpWidget(
      buildTestHost(
        backend: fixtureHostReadOnlyBackend(),
        localAccountStore: accounts,
        bhpanFilePreviewer: previewer,
      ),
    );
    await accounts.settle(tester);
    await tester.pump();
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

  testWidgets('生产宿主恢复云盘、云打印、校园服务、课程中心按需加载与日程接入', (tester) async {
    final accounts = await widgetAccounts(tester);
    final client = FakeBridgeSessionClient(accountId: 'fixture')
      ..savedSession = true;
    await tester.pumpWidget(
      buildTestHost(
        backend: FakeBridgeAdapter(
          openClientFactory: () => client,
          accountClientFactory: (_, _) => client,
        ),
        localAccountStore: accounts,
      ),
    );
    await accounts.settle(tester);
    await tester.pump();
    final shell = tester.widget<UbaaMainShell>(find.byType(UbaaMainShell));
    expect(shell.files.bhpanService, same(client.bhpan));
    expect(shell.files.onBhpanDeliveryFailure, isNotNull);
    expect(shell.files.cloudPrintService?.service, same(client.cloudPrint));
    expect(shell.campus.ihomeService, same(client.ihome));
    expect(shell.campus.healthCloudRead, isNotNull);
    expect((await shell.campus.healthCloudRead!('2026')).selectedYear, '2026');
    expect(shell.campus.financeService, isNotNull);
    expect((await shell.campus.financeService!.refresh()).total, 0);
    expect(shell.campus.dormitoryService, isNotNull);
    expect(
      (await shell.campus.dormitoryService!.refresh()).dormitory.bedCode,
      'fixture-bed-code',
    );
    expect(
      (await shell.campus.campusAccountService!.networkUsage()).products,
      isEmpty,
    );
    expect(shell.hub.onNeedCourseHub, isNotNull);
    expect(shell.hub.onEnterCourseHub, isNotNull);
    expect(shell.hub.onLeaveCourseHub, isNotNull);
    expect(shell.details.agenda.prepareSync, isNotNull);
    expect(shell.details.agenda.ensureSchedule, isNotNull);
    expect(shell.details.agenda.saveFile, isNotNull);
  });
}

void main() {
  _registerCallbackTests();
}

class _Previewer implements BhpanFilePreviewer {
  String? name;
  bool Function()? current;

  @override
  bool get isAvailable => true;

  @override
  Future<BhpanDownloadDestination?> select(
    String name,
    bool Function() isCurrent,
  ) async {
    this.name = name;
    current = isCurrent;
    return null;
  }
}
