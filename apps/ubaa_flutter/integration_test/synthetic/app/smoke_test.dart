import 'package:ubaa_test_support/privacy.dart';

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_flutter/main.dart';
import 'package:ubaa_platform/ubaa_platform.dart';
import 'package:ubaa_test_support/recovery.dart' as fixtures;
import 'package:ubaa_ui/ubaa_ui.dart';

import '../../support/rust_library.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('真实 FRB/Core 打开本地首页并将缺会话结果显示为需要登录', (tester) async {
    await tester.runAsync(() async {
      await initializeRustLibrary();
      final directory = await Directory.systemTemp.createTemp(
        'ubaa-host-smoke-',
      );
      final accounts = await fixtures.savedAccounts();
      final account = (await accounts.read())!.account!;
      final cacheKey = await accounts.cacheKey(account);
      final observer = _ObservedBridgeAdapter(directory.path);
      try {
        await tester.pumpWidget(
          UbaaFlutterApp(
            preferenceValues: acceptedPrivacyPreferences(),
            backend: observer,
            localAccountStore: accounts,
            credentialVault: MemoryCredentialVault(),
          ),
        );
        await _waitForSmokeReady(tester, observer);
        await tester.pumpAndSettle();

        expect(
          observer.recoveryFailure?.code ??
              (observer.sawNeedsInteraction
                  ? UbaaErrorCode.authenticationRequired
                  : null),
          UbaaErrorCode.authenticationRequired,
        );
        final shell = tester.widget<UbaaMainShell>(find.byType(UbaaMainShell));
        expect(shell.user?.username, account.username);
        expect(shell.session.connectionStatus, '需要重新登录，当前页面会保留');
        expect(find.byTooltip('完成登录'), findsOneWidget);

        final opened = BridgeClient.openAccount(
          configDir: directory.path,
          accountId: account.id,
          expectedIdentity: account.username,
          cacheKey: cacheKey,
        );
        try {
          expect((await opened.client.cacheUsage()).entryCount, BigInt.zero);
        } finally {
          await opened.client.dispose();
        }
        expect(tester.takeException(), isNull);
      } finally {
        cacheKey.fillRange(0, cacheKey.length, 0);
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
        await directory.delete(recursive: true);
      }
    });
  });
}

Future<void> _waitForSmokeReady(
  WidgetTester tester,
  _ObservedBridgeAdapter observer,
) async {
  final waiting = Stopwatch()..start();
  while (!observer.firstRecovery.isCompleted ||
      find.byTooltip('完成登录').evaluate().isEmpty) {
    if (waiting.elapsed > const Duration(seconds: 10)) {
      throw TimeoutException('首页首帧后的会话恢复未完成', const Duration(seconds: 10));
    }
    await Future<void>.delayed(const Duration(milliseconds: 5));
    await tester.pump(const Duration(milliseconds: 16));
  }
}

/// 只记录真实 LiveBridgeAdapter 返回的结果；认证恢复和缓存读取仍经过原生 Core。
final class _ObservedBridgeAdapter implements BridgeAdapter {
  _ObservedBridgeAdapter(this.directory);

  final String directory;
  final BridgeAdapter _inner = const LiveBridgeAdapter();
  final Completer<void> firstRecovery = Completer<void>();
  BackendException? recoveryFailure;
  bool sawNeedsInteraction = false;

  void _completeRecovery() {
    if (!firstRecovery.isCompleted) {
      firstRecovery.complete();
    }
  }

  @override
  Future<BridgeSessionClient> open({
    required String configDir,
    BridgeAppService? appService,
  }) async => _ObservedBridgeClient(
    await _inner.open(configDir: directory, appService: appService),
    this,
  );

  @override
  ({BridgeSessionClient client, BootstrapData snapshot}) openAccount({
    required String configDir,
    BridgeAppService? appService,
    required String accountId,
    required String expectedIdentity,
    required List<int> cacheKey,
  }) {
    final opened = _inner.openAccount(
      configDir: directory,
      appService: appService,
      accountId: accountId,
      expectedIdentity: expectedIdentity,
      cacheKey: cacheKey,
    );
    return (
      client: _ObservedBridgeClient(opened.client, this),
      snapshot: opened.snapshot,
    );
  }
}

final class _ObservedBridgeClient implements BridgeSessionClient {
  _ObservedBridgeClient(this._inner, this._observer);

  final BridgeSessionClient _inner;
  final _ObservedBridgeAdapter _observer;

  @override
  int get contractVersion => _inner.contractVersion;

  @override
  ClassroomService? get classroom => _inner.classroom;

  @override
  SpocFilesService? get spocFiles => _inner.spocFiles;

  @override
  Stream<AppBridgeEvent> subscribeEvents() => _inner.subscribeEvents().map((e) {
    if (e is AuthNeedsInteractionEvent) {
      _observer.sawNeedsInteraction = true;
      _observer._completeRecovery();
    }
    return e;
  });

  @override
  Future<Object?> fetchCoreSlot(
    CoreSlotId id, {
    String? scopeKey,
    bool forceRefresh = false,
    RequestCancellation? cancellation,
  }) async {
    try {
      return await _inner.fetchCoreSlot(
        id,
        scopeKey: scopeKey,
        forceRefresh: forceRefresh,
        cancellation: cancellation,
      );
    } on BackendException catch (error) {
      _observer.recoveryFailure ??= error;
      _observer._completeRecovery();
      rethrow;
    }
  }

  @override
  Future<Object?> readLocalDynamicSlot(DynamicResourceKey key) =>
      _inner.readLocalDynamicSlot(key);

  @override
  Future<Object?> fetchDynamicSlot(
    DynamicResourceKey key, {
    bool forceRefresh = false,
    RequestCancellation? cancellation,
  }) => _inner.fetchDynamicSlot(
    key,
    forceRefresh: forceRefresh,
    cancellation: cancellation,
  );

  @override
  Future<Object?> readLocalCoreSlot(CoreSlotId id, {String? scopeKey}) =>
      _inner.readLocalCoreSlot(id, scopeKey: scopeKey);

  @override
  void supplyL0bCredential(String requestId, String password) =>
      _inner.supplyL0bCredential(requestId, password);

  @override
  void declineL0bCredential(String requestId) =>
      _inner.declineL0bCredential(requestId);

  @override
  Future<bool> hasSavedSession() => _inner.hasSavedSession();

  @override
  Future<BridgeLoginPreparation> prepareLogin() => _inner.prepareLogin();

  @override
  Future<BridgeLoginOutcome> login(String username, String password) =>
      _inner.login(username, password);

  @override
  Future<BootstrapData> activateAccount({
    required String accountId,
    required String expectedIdentity,
    required List<int> cacheKey,
  }) => _inner.activateAccount(
    accountId: accountId,
    expectedIdentity: expectedIdentity,
    cacheKey: cacheKey,
  );

  @override
  Future<void> logout({BridgeSharedAccount? sharedScope}) =>
      _inner.logout(sharedScope: sharedScope);

  @override
  Future<void> dispose() => _inner.dispose();

  @override
  void onNetworkChanged({required bool online}) =>
      _inner.onNetworkChanged(online: online);

  @override
  Future<void> resetNetworkRouting() => _inner.resetNetworkRouting();

  @override
  Future<StorageWatermark> checkStorageWatermark() =>
      _inner.checkStorageWatermark();

  @override
  Future<void> bindSharedAccount(
    BridgeSharedAccount scope, {
    String? expectedUsername,
  }) => _inner.bindSharedAccount(scope, expectedUsername: expectedUsername);

  @override
  Future<void> bindIbuaaTicketKey({String? accountId, Uint8List? key}) =>
      _inner.bindIbuaaTicketKey(accountId: accountId, key: key);

  @override
  Future<void> releaseSharedAccountForLogin() =>
      _inner.releaseSharedAccountForLogin();

  @override
  Future<void> releaseRevokedSharedAccountForLogin(BridgeSharedAccount scope) =>
      _inner.releaseRevokedSharedAccountForLogin(scope);

  @override
  Future<void> clearIbuaaTicket() => _inner.clearIbuaaTicket();

  @override
  Future<void> reauthenticateIbuaa(String username, String password) =>
      _inner.reauthenticateIbuaa(username, password);

  @override
  Future<String> exportRawDiagnostics() => _inner.exportRawDiagnostics();

  @override
  void endLocalSession() => _inner.endLocalSession();

  @override
  void clearBusinessSessionCache() => _inner.clearBusinessSessionCache();

  @override
  Future<AccountScope> accountScope() => _inner.accountScope();

  @override
  Future<AccountScope> setCampusPreference(CampusPreference preference) =>
      _inner.setCampusPreference(preference);

  @override
  Future<ActionResult> bykcSelectCourse(int courseId) =>
      _inner.bykcSelectCourse(courseId);

  @override
  Future<ActionResult> bykcDeselectCourse(int courseId) =>
      _inner.bykcDeselectCourse(courseId);

  @override
  Future<ActionResult> bykcSignCourse({
    required int courseId,
    required BykcSignKind kind,
    double? lat,
    double? lng,
  }) =>
      _inner.bykcSignCourse(courseId: courseId, kind: kind, lat: lat, lng: lng);

  @override
  ScannedSigninQr parseSigninScanQr(String raw) =>
      _inner.parseSigninScanQr(raw);

  @override
  Future<SigninScanHandle> prepareSigninScan() => _inner.prepareSigninScan();

  @override
  Future<ActionResult> libbookReserve(LibbookReserveAction action) =>
      _inner.libbookReserve(action);

  @override
  Future<ActionResult> libbookCancelBooking(LibbookCancelAction action) =>
      _inner.libbookCancelBooking(action);

  @override
  Future<ActionResult> libraryLoanRenew(LibraryLoanRenewRequest request) =>
      _inner.libraryLoanRenew(request);

  @override
  Future<ActionResult> ygdkSubmit(YgdkSubmitInput input) =>
      _inner.ygdkSubmit(input);

  @override
  Future<ActionResult> cgyySubmitReservation(CgyySubmitInput input) =>
      _inner.cgyySubmitReservation(input);

  @override
  Future<ActionResult> cgyyCancelOrder(int orderId) =>
      _inner.cgyyCancelOrder(orderId);

  @override
  Future<HangzhouCgyyCaptcha> hangzhouCgyyCaptcha() =>
      _inner.hangzhouCgyyCaptcha();

  @override
  Future<ActionResult> hangzhouCgyySubmitReservation(
    HangzhouCgyySubmitInput input,
  ) => _inner.hangzhouCgyySubmitReservation(input);

  @override
  Future<ActionResult> hangzhouCgyyCancelOrder({
    required int orderId,
    required String reason,
  }) => _inner.hangzhouCgyyCancelOrder(orderId: orderId, reason: reason);

  @override
  Future<ActionResult> evaluationSubmitCourses(
    List<EvaluationSubmitTarget> targets,
  ) => _inner.evaluationSubmitCourses(targets);

  @override
  Future<ActionResult> spocSubmitAssignment({
    required SpocSubmitAction action,
    required String path,
    required String name,
  }) => _inner.spocSubmitAssignment(action: action, path: path, name: name);

  @override
  Future<void> ihomeSetReaction({
    required int id,
    required IhomeReaction reaction,
    required bool enabled,
  }) => _inner.ihomeSetReaction(id: id, reaction: reaction, enabled: enabled);

  @override
  Future<List<UiError?>> cloudPrintUpload({
    required List<PrintSource> files,
    required PrintOptions options,
  }) => _inner.cloudPrintUpload(files: files, options: options);

  @override
  Future<List<UiError?>> cloudPrintDelete({
    required bool scans,
    required List<String> ids,
  }) => _inner.cloudPrintDelete(scans: scans, ids: ids);

  @override
  Future<ActionResult> bhpanWrite(BhpanMutation request) =>
      _inner.bhpanWrite(request);

  @override
  Future<ActionResult> bhpanUpload({
    required String parent,
    required String path,
    required String name,
  }) => _inner.bhpanUpload(parent: parent, path: path, name: name);

  @override
  Future<void> setCourseHubLink({
    required String term,
    required String courseId,
    required bool linked,
  }) => _inner.setCourseHubLink(term: term, courseId: courseId, linked: linked);

  @override
  IhomeService? get ihome => _inner.ihome;

  @override
  BhpanService? get bhpan => _inner.bhpan;

  @override
  CloudPrintService? get cloudPrint => _inner.cloudPrint;

  @override
  AgendaBackend? get agendaBackend => _inner.agendaBackend;

  @override
  Future<CacheUsageSummary> cacheUsage() => _inner.cacheUsage();

  @override
  Future<CacheClearOutcome> clearBusinessCache() => _inner.clearBusinessCache();

  @override
  Future<List<String>> readJudgeOverrides({required String term}) =>
      _inner.readJudgeOverrides(term: term);

  @override
  Future<GradeScoreBaseline?> readGradeScoreBaseline({
    required String term,
    StudentKind? degree,
  }) => _inner.readGradeScoreBaseline(term: term, degree: degree);

  @override
  Future<GradeScoreBaseline?> updateGradeScoreBaseline({
    required GradeScoreBaseline latest,
    GradeScoreBaseline? legacy,
    StudentKind? degree,
  }) => _inner.updateGradeScoreBaseline(
    latest: latest,
    legacy: legacy,
    degree: degree,
  );

  @override
  Future<CampusAccountSnapshot> readCachedCampusAccount() =>
      _inner.readCachedCampusAccount();

  @override
  Future<PortalIdentity> fetchPortalIdentity() => _inner.fetchPortalIdentity();

  @override
  Future<NetworkUsage> fetchNetworkUsage() => _inner.fetchNetworkUsage();

  @override
  Future<FinanceSnapshot?> readCachedFinance() => _inner.readCachedFinance();

  @override
  Future<FinanceSnapshot> fetchFinanceIncomes() => _inner.fetchFinanceIncomes();

  @override
  Future<HealthCloudPage> fetchHealthCloudPage({String? year}) =>
      _inner.fetchHealthCloudPage(year: year);
  @override
  Future<DormitorySnapshot> fetchDormitorySnapshot() =>
      _inner.fetchDormitorySnapshot();

  @override
  Future<HomeTodoProjection?> projectHomeTodos({
    required HomeTodoRequest request,
  }) => _inner.projectHomeTodos(request: request);

  @override
  Future<String> signinQr(String courseId, {int offsetMs = 0}) =>
      _inner.signinQr(courseId, offsetMs: offsetMs);

  @override
  Future<FeatureResult> cgyyPurposeTypes({bool forceRefresh = false}) =>
      _inner.cgyyPurposeTypes(forceRefresh: forceRefresh);

  @override
  Future<CgyyLockDisplaySession> openCgyyLockDisplay() =>
      _inner.openCgyyLockDisplay();
}
