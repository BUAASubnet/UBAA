import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/runtime.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_bindings/src/rust/frb_generated.dart' show RustLibApi;
import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_platform/ubaa_platform.dart';
import 'package:ubaa_test_support/materials.dart';
import 'package:ubaa_test_support/recovery.dart' show MemoryMaterials;

import '../support/bridge/fixtures.dart';
import '../support/bridge/recording_client.dart';

void main() {
  final api = _Api();
  setUpAll(() => RustLib.initMock(api: api));

  test('健康云经控制器按指定年读取，退出后旧入口不能再次读取', () async {
    final client = _Client();
    final controller = AppController(backend: BridgeBackend(client));
    addTearDown(controller.dispose);
    await controller.initialize();

    final read = controller.healthCloudRead!;
    final page = await read('year-key');
    expect(page.selectedYear, 'year-key');
    expect(page.route, ConnectionMode.webvpn);
    expect(page.report!.events.single.name, '合成项目');

    await controller.logout();
    await expectLater(
      read('year-key'),
      throwsA(
        isA<UiError>().having(
          (error) => error.code,
          '错误码',
          UbaaErrorCode.operationConflict,
        ),
      ),
    );
    expect(client.healthYears, ['year-key']);
  });

  test('续借经控制器传递规范化标识，待核对期间拒绝再次准备', () async {
    final client = _Client();
    final controller = AppController(backend: BridgeBackend(client));
    addTearDown(controller.dispose);
    await controller.initialize();
    expect(controller.canPrepareLibraryLoanRenew, isTrue);

    final intent = await controller.prepareLibraryLoanRenew(' loan-1 ');
    expect(intent.libraryLoanRenewTarget?.loanId, 'loan-1');
    controller.writeCoordinator.setIntent(intent);
    final outcome = await controller.writeCoordinator.confirmForUi();
    expect(outcome?.error?.code, UbaaErrorCode.outcomeUnknown);
    expect(controller.writeCoordinator.pendingLibraryLoanIds, {'loan-1'});
    await expectLater(
      controller.prepareLibraryLoanRenew(' loan-1 '),
      throwsA(
        isA<BackendException>().having(
          (error) => error.code,
          '错误码',
          UbaaErrorCode.operationConflict,
        ),
      ),
    );
    expect(client.loanIds, ['loan-1']);
    expect(client.committedIntents, [intent.intentId]);
  });

  test('SPOC 准备经控制器传递同一个传输柄并保留作业回读范围', () async {
    final client = _Client();
    final controller = AppController(backend: BridgeBackend(client));
    addTearDown(controller.dispose);
    await controller.initialize();
    final transfer = controller.createSpocTransfer();
    final intent = await controller.prepareSpocSubmitAssignment(
      const SpocSubmitAction(
        assignmentId: 'assignment-1',
        courseId: 'course-1',
        allowedExtensions: ['pdf'],
      ),
      '/cache/selected_uuid',
      '合成作业.pdf',
      transfer: transfer,
    );
    final call = client.spocCalls.single;
    expect(call.$1.assignmentId, 'assignment-1');
    expect(call.$1.courseId, 'course-1');
    expect(call.$1.allowedExtensions, ['pdf']);
    expect(call.$2, '/cache/selected_uuid');
    expect(call.$3, '合成作业.pdf');
    expect(call.$4, same(api.transfer));
    expect(intent.operation, WriteOperation.spocSubmitAssignment);
    expect(intent.readbackQuery?.view, FeatureQueryView.spocDetail);
    expect(intent.readbackQuery?.assignmentId, 'assignment-1');
    expect(client.committedIntents, isEmpty);
  });

  test('专用目标恢复将剩余期限和取消交给 Bridge，且只交付有效消费者', () async {
    final client = _Client();
    final backend = BridgeBackend(client);
    addTearDown(backend.dispose);
    final recovery = RequiredSessionRecovery(
      backend: backend,
      credentials: MemoryCredentialVault(),
    );
    addTearDown(recovery.close);
    final scope = RecoveryScope(
      accountAlias: 'fixture-user',
      expectedUsername: 'fixture-user',
      accountGeneration: 1,
      routeGeneration: 1,
      backendGeneration: 1,
      credentialGeneration: 1,
      routePolicy: RoutePolicy.webvpn,
      allowAutomaticLogin: false,
      isCurrent: () => true,
    );

    final cancellation = RecoveryCancellation();
    final first = recovery.ensureTargetSession(
      target: RecoveryTarget.healthCloud,
      scope: scope,
      deadline: DateTime.now().add(const Duration(seconds: 30)),
      cancellation: cancellation,
    );
    final cancelled = expectLater(
      first,
      throwsA(
        isA<RecoveryInterrupted>().having(
          (error) => error.reason,
          '原因',
          RecoveryStopReason.cancelled,
        ),
      ),
    );
    await client.recoveryStarted.future;
    final firstControl = client.recoveryCalls.single.$2;
    expect(firstControl.timeoutMillis, inInclusiveRange(1, 30000));
    cancellation.cancel();
    await cancelled;
    expect(firstControl.cancelled, isTrue);
    client.recovered!.complete(_recovered);
    await firstControl.disposal.future;

    client.recoveryStarted = Completer<void>();
    final next = recovery.ensureTargetSession(
      target: RecoveryTarget.healthCloud,
      scope: scope,
      deadline: DateTime.now().add(const Duration(minutes: 3)),
    );
    await client.recoveryStarted.future;
    expect(client.recoveryCalls.last.$2.timeoutMillis, 120000);
    client.recovered!.complete(_recovered);
    final result = await next;
    expect(result.session.route, ConnectionMode.webvpn);
    expect(result.session.profile.username, 'fixture-user');
    expect(client.recoveryCalls.map((call) => call.$1), [
      BridgeRecoveryFeature.healthCloud,
      BridgeRecoveryFeature.healthCloud,
    ]);
  });

  test('应用服务仅绑定恢复已确认的本机账号，并在退出时清除', () async {
    final materials = syntheticMaterials(MemoryMaterials());
    await materials.probe();
    final accounts = SecureLocalAccountStore(materials);
    await accounts.retain('fixture-user', retainSession: true);
    final snapshot = (await accounts.capture())!;
    final client = _Client()..completeRecovery = true;
    final appService = _AppService();
    final backend = BridgeBackend(client, appService: appService);
    addTearDown(backend.dispose);
    final recovery = RequiredSessionRecovery(
      backend: backend,
      credentials: MemoryCredentialVault(),
    );
    addTearDown(recovery.close);
    final scope = await RecoveryScope.capture(
      accounts: accounts,
      snapshot: snapshot,
      routeGeneration: 1,
      backendGeneration: 1,
      credentialGeneration: 1,
      routePolicy: RoutePolicy.webvpn,
      allowAutomaticLogin: false,
      isCurrent: () => true,
    );
    expect(appService.binding, isNull);
    await recovery.ensureTargetSession(
      target: RecoveryTarget.healthCloud,
      scope: scope,
      deadline: DateTime.now().add(const Duration(seconds: 30)),
    );
    expect(client.boundUsername, 'fixture-user');
    expect(appService.binding?.$1, same(client.boundAccount));
    expect(appService.binding?.$2, 'fixture-user');
    await backend.logout();
    expect(appService.binding, isNull);
    expect(appService.calls, ['bind', 'clear']);
  });

  for (final erasePending in [false, true]) {
    test('隐私放行前只允许继续待删除，待删除=$erasePending', () async {
      final appService = _AppService()..erasePending = erasePending;
      final controller = AppController(
        backend: BridgeBackend(_Client(), appService: appService),
        privacyAccepted: false,
      );
      addTearDown(controller.dispose);
      await controller.refreshAppService();
      await controller.uploadAppService(force: true);
      expect(appService.calls, [if (erasePending) 'upload:true']);
      controller.allowHostPrivacy();
      await controller.uploadAppService(force: false);
      expect(appService.calls, [
        if (erasePending) 'upload:true',
        'allow',
        'upload:false',
      ]);
    });
  }
}

const _recovered = BridgeRequiredSession(
  route: BridgeConnectionMode.webVpn,
  profile: BridgeUserProfile(username: 'fixture-user'),
);

class _Client extends FixtureCharacterizationBridgeClient {
  final healthYears = <String?>[];
  final loanIds = <String>[];
  final committedIntents = <String>[];
  final spocCalls =
      <(BridgeSpocSubmitAction, String, String, BridgeBhpanTransfer)>[];
  final recoveryCalls = <(BridgeRecoveryFeature, _Control)>[];
  Completer<void> recoveryStarted = Completer<void>();
  Completer<BridgeRequiredSession>? recovered;
  bool completeRecovery = false;
  BridgeSharedAccount? boundAccount;
  String? boundUsername;

  @override
  int contractVersion() => currentBridgeContractVersion;

  @override
  void endLocalSession() {}

  @override
  Future<BridgeRoutedUserProfile> userInfo() async =>
      const BridgeRoutedUserProfile(
        data: BridgeUserProfile(username: 'fixture-user', name: '合成用户'),
        route: fixtureWebVpnRoute,
      );

  @override
  Future<BridgeHealthCloudPage> healthCloudPage({String? year}) async {
    healthYears.add(year);
    return BridgeHealthCloudPage(
      years: const [BridgeHealthCloudYear(year: 2026, key: 'year-key')],
      selectedYear: year,
      report: const BridgeHealthCloudReport(
        events: [BridgeHealthCloudEvent(name: '合成项目')],
      ),
      route: fixtureWebVpnRoute,
    );
  }

  @override
  Future<BridgeWriteIntent> prepareLibraryLoanRenew({
    required BridgeLibraryLoanRenewRequest request,
  }) async {
    loanIds.add(request.loanId);
    return fixtureWriteIntent(
      BridgeWriteOperation.libraryLoanRenew,
      libraryLoanRenewTarget: BridgeLibraryLoanRenewTarget(
        loanId: request.loanId,
        dueDate: '2026-12-05',
        renewTimes: 1,
      ),
    );
  }

  @override
  Future<BridgeWriteCommitResult> commitWrite({
    required String intentId,
  }) async {
    committedIntents.add(intentId);
    throw const BridgeError(
      code: BridgeErrorCode.outcomeUnknown,
      kind: BridgeErrorKind.upstream,
      retryable: false,
      message: '合成结果未知',
      resolvedRoute: BridgeConnectionMode.direct,
    );
  }

  @override
  Future<BridgeWriteIntent> prepareSpocSubmitAssignment({
    required BridgeSpocSubmitAction action,
    required String path,
    required String name,
    required BridgeBhpanTransfer transfer,
  }) async {
    spocCalls.add((action, path, name, transfer));
    return fixtureWriteIntent(BridgeWriteOperation.spocSubmitAssignment);
  }

  @override
  Future<BridgeRequiredSession> recoverRequiredSessionControlled({
    required BridgeRecoveryFeature feature,
    required BridgeRequiredRecoveryControl control,
  }) {
    recoveryCalls.add((feature, control as _Control));
    if (completeRecovery) return Future.value(_recovered);
    recovered = Completer<BridgeRequiredSession>();
    recoveryStarted.complete();
    return recovered!.future;
  }

  @override
  Future<void> bindSharedAccount({
    required BridgeSharedAccount scope,
    String? expectedDiagnosticsUsername,
  }) async {
    boundAccount = scope;
    boundUsername = expectedDiagnosticsUsername;
  }

  @override
  Future<void> bindIbuaaTicketKey({String? accountId, Uint8List? key}) async {}
}

class _Api implements RustLibApi {
  final transfer = _Transfer();

  @override
  BridgeBhpanTransfer crateApiBhpanBridgeBhpanTransferNew() => transfer;

  @override
  BridgeRequiredRecoveryControl
  crateApiRecoveryControlBridgeRequiredRecoveryControlNew({
    required int timeoutMillis,
  }) => _Control(timeoutMillis);

  @override
  Future<BridgeSharedAccount> crateApiSharedAccountBridgeSharedAccountCapture({
    required String directory,
    required BigInt generation,
    required bool retainSession,
  }) async => _SharedAccount();

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Control implements BridgeRequiredRecoveryControl {
  _Control(this.timeoutMillis);

  final int timeoutMillis;
  bool cancelled = false;
  final disposal = Completer<void>();
  @override
  void cancel() => cancelled = true;
  @override
  void dispose() => disposal.complete();
  @override
  bool get isDisposed => disposal.isCompleted;
}

class _Transfer implements BridgeBhpanTransfer {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _SharedAccount implements BridgeSharedAccount {
  @override
  void dispose() {}
  @override
  bool get isDisposed => false;
}

class _AppService implements BridgeAppService {
  final calls = <String>[];
  (BridgeSharedAccount, String)? binding;
  bool erasePending = false;

  @override
  void bindAccount({
    required BridgeSharedAccount scope,
    required String expectedUsername,
  }) {
    binding = (scope, expectedUsername);
    calls.add('bind');
  }

  @override
  void clearAccount() {
    binding = null;
    calls.add('clear');
  }

  @override
  void allowHostPrivacy() => calls.add('allow');

  @override
  Future<BridgeAppServiceUpload> upload({
    required bool force,
    int? budgetMillis,
  }) async {
    calls.add('upload:$force');
    return const BridgeAppServiceUpload(
      erase: BridgeAppServiceEraseOutcome.unavailable,
      batchesSent: 0,
    );
  }

  @override
  Future<BridgeAppServiceState> state() async => BridgeAppServiceState(
    available: true,
    telemetryAllowed: false,
    consent: BridgeAppServiceConsent.unasked,
    policyVersion: 1,
    telemetryEnabled: false,
    canErase: true,
    erasePending: erasePending,
    announcements: const [],
  );

  @override
  void dispose() {}
  @override
  bool get isDisposed => false;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
