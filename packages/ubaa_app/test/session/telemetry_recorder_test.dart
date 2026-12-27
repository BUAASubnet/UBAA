import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_app/src/host/coordinators/telemetry_recorder.dart';
import 'package:ubaa_app/src/host/issue_access.dart';
import 'package:ubaa_app/src/bridge/app_service.dart'
    show bridgeRecordAppService;
import 'package:ubaa_app/src/session/session_services.dart'
    show SessionServices;
import 'package:ubaa_bindings/ubaa_bindings.dart' as frb;
import 'package:ubaa_test_support/ubaa_test_support.dart';
import 'captcha_fake_client.dart';

const input = LoginInput(
  username: 'fixture-user',
  password: 'PRIVATE',
  rememberPassword: false,
  autoLogin: false,
);
const source = 'crates/ubaa_core/src/login.rs:7';

void main() {
  late MockTelemetryClient sink;
  late LocalDiagnostics log;
  late HostTelemetryRecorder recorder;
  setUp(() {
    sink = MockTelemetryClient();
    log = LocalDiagnostics();
    recorder = HostTelemetryRecorder(log);
  });

  test('无需共享账号存储也能在首屏前绑定安装服务账号', () async {
    final backend = _AppService();
    final session = AppSession(
      configDir: 'fixture',
      appService: backend,
      telemetry: recorder,
      bridge: FakeBridgeAdapter(
        accountClientFactory: (_, _) => FakeBridgeSessionClient(),
      ),
      localAccountStore: MemoryLocalAccountStore(
        initialAccount: const LocalAccount(
          id: 'fixture',
          username: 'fixture-user',
        ),
      ),
    );
    addTearDown(session.dispose);
    final events = <String?>[];
    recorder.connect(
      TelemetryClient(
        enabled: true,
        sink: (record) {
          if (record.name == 'app_started') events.add(backend.account);
        },
      ),
    );
    session.phase.addListener(() {
      if (session.phase.value == AppPhase.home) recorder.firstContent();
    });
    await session.bootstrap(triggerStartupRevalidation: false);
    expect(events, ['fixture-user']);
    expect(log.exportText(), isNot(contains('fixture-user')));
  });

  test('随手拍主读取通过 Bridge 上报，缓存与辅助读取不计数', () async {
    final service = _AppService();
    recorder.connect(
      TelemetryClient(
        enabled: true,
        sink: (record) => bridgeRecordAppService(service, record),
      ),
    );
    final services = SessionServices(
      FakeBridgeSessionClient(),
      log,
      () => true,
      (_) {},
      <T>(Future<T> f) => f,
      recorder,
    );
    for (final op in [
      DiagnosticOperation.repairList,
      DiagnosticOperation.repairPhoto,
      DiagnosticOperation.financeCache,
      DiagnosticOperation.healthCloudRead,
    ]) {
      await services.run(
        op,
        () async => const ReadResult(
          data: <int>[],
          resolvedRoute: ConnectionMode.webVpn,
        ),
      );
    }
    expect(service.counters, [
      (
        frb.CounterEvent.featureLoaded,
        frb.Feature.repair,
        frb.Route.webvpn,
        frb.CounterResult.empty,
      ),
      (
        frb.CounterEvent.routeResolved,
        frb.Feature.repair,
        frb.Route.webvpn,
        frb.CounterResult.success,
      ),
    ]);
    expect(service.timings, [frb.TimingMetric.featureLoad]);
  });

  test('同意前只缓冲四个不同崩溃，领域异常仅在本机可查，启动事件只发一次', () async {
    recorder.installed();
    recorder.firstContent();
    for (final line in [1, 1, 2, 3, 4, 5]) {
      await recorder.crash(
        StateError('PRIVATE'),
        StackTrace.fromString('#0 f (package:ubaa_flutter/main.dart:$line:1)'),
      );
    }
    expect(sink.records, isEmpty);
    recorder.connect(sink);
    recorder.firstContent();
    await recorder.crash(const BackendException(UbaaErrorCode.timeout), null);
    await recorder.crash(mapCoreError(code: UbaaErrorCode.timeout), null);
    await recorder.crash(
      StateError('PRIVATE'),
      StackTrace.fromString('#0 f (package:ubaa_flutter/main.dart:1:2)'),
    );
    expect(sink.records.map((r) => r.name), [
      'crash',
      'crash',
      'crash',
      'crash',
      'cold_start',
      'app_started',
      'first_content',
    ]);
    expect(log.records, hasLength(9));
    expect(log.records.first.toJson()['exception_type'], 'StateError');
    expect(log.records.first.source.single, contains('ubaa_flutter'));
    expect(log.exportText(), isNot(contains('PRIVATE')));
  });

  test('双路失败展示具体认证错误，导出保留两条关联记录和最后一次登录请求', () async {
    final handles = <_Client>[];
    recorder.connect(sink);
    final session = AppSession(
      configDir: 'fixture',
      telemetry: recorder,
      diagnostics: log,
      bridge: _Adapter(handles),
    );
    addTearDown(session.dispose);
    await session.bootstrap();
    for (var i = 0; i < 2; i++) {
      await expectLater(session.login(input), throwsA(isA<BackendException>()));
      final issue = session.error.value!;
      expect(issue.code, UbaaErrorCode.invalidCredentials);
      expect(issue.resolvedRoute, ConnectionMode.webVpn);
      expect(issue.authStage, AuthFailureStage.submission);
      expect(issue.authReason, AuthFailureReason.identityMismatch);
      expect(issue.kind, UbaaErrorKind.authentication);
      expect(issue.diagnostic?.toJson()['status'], 401);
      final report = jsonDecode(log.exportText(issueId: issue.issueId));
      expect(report['events'], hasLength(2));
      expect(report['runtime']['session_phase'], 'login');
      expect(
        log.formatSummaryText(issue.issueId!).split('\n').length,
        inInclusiveRange(6, 8),
      );
      expect(log.exportText(), isNot(contains('PRIVATE')));
      expect(handles.last.closed, isFalse);
      final access = issueAccess(
        log,
        const DiagnosticReportExporter(),
        session: session,
      );
      expect((await access.prepareFull!()).coverage, contains('1 条请求'));
    }
    expect(handles.first.closed, isTrue);
    expect(sink.records.map((r) => r.name), [
      'auth_started',
      'auth_failed',
      'auth_started',
      'auth_failed',
    ]);
    expect(sink.records.last.properties['route'], 'webvpn');
    await session.dispose();
    expect(handles.last.closed, isTrue);
  });

  test('取消验证码不算失败，续提不重复计数，会话恢复后才再次计过期', () async {
    final client = CaptchaFakeClient();
    recorder.connect(sink);
    final session = AppSession(
      configDir: 'fixture',
      telemetry: recorder,
      diagnostics: log,
      bridge: FakeBridgeAdapter(openClientFactory: () => client),
    );
    addTearDown(session.dispose);
    await session.login(input, triggerStartupRevalidation: false);
    session.cancelLoginCaptcha();
    await session.login(input, triggerStartupRevalidation: false);
    session.setLoginCaptchaAnswer(ConnectionMode.direct, 'fixture');
    await session.submitLoginCaptcha();
    expect(sink.records.where((e) => e.name == 'auth_started'), hasLength(2));
    expect(sink.records.where((e) => e.name == 'auth_succeeded'), hasLength(1));
    expect(sink.records.where((e) => e.name == 'auth_failed'), isEmpty);
    expect(
      sink.records
          .singleWhere((event) => event.name == 'route_resolved')
          .properties['route'],
      'direct',
    );
    for (var i = 0; i < 2; i++) {
      for (var j = 0; j < 5; j++) {
        client.emitEvent(
          const AuthNeedsInteractionEvent(reason: 'needs_interaction'),
        );
      }
      client.emitEvent(
        const SessionChangedEvent(
          route: ConnectionMode.direct,
          authenticated: true,
        ),
      );
    }
    await Future<void>.delayed(Duration.zero);
    expect(
      sink.records.where((e) => e.name == 'session_expired'),
      hasLength(2),
    );
  });

  test('缓存与能力限制不计入远程读取，空数据、真实失败和写入结果未知携带路线与诊断', () async {
    recorder.connect(sink);
    final client = FakeBridgeSessionClient();
    final store = ResourceStore(
      client: client,
      diagnostics: log,
      telemetry: recorder,
    );
    addTearDown(store.dispose);
    store.seedFromBootstrap(sampleBootstrapData());
    for (final origin in [DataOrigin.persisted, DataOrigin.online]) {
      client.onFetchCoreSlot = (_, _, _) async => ReadResult<List<SigninClass>>(
        data: const [],
        resolvedRoute: ConnectionMode.direct,
        evidence: DataEvidence(
          accountId: 'PRIVATE',
          origin: origin,
          fetchedAt: DateTime.now(),
          complete: true,
          savedForOffline: true,
        ),
      );
      await store.refreshCoreSlot(
        CoreSlotId.signinToday,
        forceRefresh: true,
        userInitiated: true,
      );
    }
    for (final code in [
      UbaaErrorCode.unsupported,
      UbaaErrorCode.operationConflict,
      UbaaErrorCode.authenticationRequired,
      UbaaErrorCode.timeout,
    ]) {
      client.onFetchCoreSlot = (_, _, _) async =>
          throw BackendException(code, resolvedRoute: ConnectionMode.webVpn);
      await store.refreshCoreSlot(
        CoreSlotId.signinToday,
        forceRefresh: true,
        userInitiated: true,
      );
    }
    expect(sink.records.map((r) => r.name), [
      'feature_loaded',
      'feature_load',
      'route_resolved',
      'feature_loaded',
      'feature_failed',
      'feature_load',
      'route_resolved',
    ]);
    expect(sink.records.first.properties['result'], 'empty');
    expect(sink.records.last.properties['result'], 'failure');
    final diagnostic = ErrorDiagnostic.parse(
      '{"source":"$source","stage":"submission","status":503}',
    );
    await expectLater(
      log.observeWrite(
        WriteOperation.signinCommitScan,
        () async {
          Error.throwWithStackTrace(
            BackendException(
              UbaaErrorCode.outcomeUnknown,
              resolvedRoute: ConnectionMode.webVpn,
              diagnostic: diagnostic,
            ),
            StackTrace.fromString(
              '#0 f (package:ubaa_app/src/bridge/live_bridge_writes.dart:420:3)',
            ),
          );
        },
        isCurrent: () => true,
        telemetry: recorder,
      ),
      throwsA(isA<BackendException>()),
    );
    final write = sink.records.last;
    expect(write.name, 'write_failed');
    expect(write.properties['route'], 'webvpn');
    expect(write.properties['source'], endsWith('dart:420'));
    expect(
      jsonDecode(write.properties['diagnostic'] as String),
      diagnostic!.toJson(),
    );
  });

  test('无 ReadMetadata 的远端槽位记录成功与空列表，缺失栈帧时不回退到遥测源码', () async {
    recorder.connect(sink);
    final client = FakeBridgeSessionClient();
    final store = ResourceStore(
      client: client,
      diagnostics: log,
      telemetry: recorder,
    );
    addTearDown(store.dispose);

    client.onFetchCoreSlot = (id, _, _) async => switch (id) {
      CoreSlotId.portalIdentity => const frb.PortalProfile(
        identity: '本科生',
        department: 'fixture',
        fetchedAt: 0,
      ),
      CoreSlotId.spocCourses => const <SpocCourse>[],
      _ => null,
    };
    await store.refreshCoreSlot(
      CoreSlotId.portalIdentity,
      forceRefresh: true,
      userInitiated: true,
    );
    await store.refreshCoreSlot(
      CoreSlotId.spocCourses,
      forceRefresh: true,
      userInitiated: true,
    );

    final loaded = sink.records
        .where((r) => r.name == 'feature_loaded')
        .toList();
    expect(
      loaded.map((r) => (r.properties['feature'], r.properties['result'])),
      [('portal', 'success'), ('spoc', 'empty')],
    );

    sink.reset();
    final error = mapCoreError(code: UbaaErrorCode.timeout);
    recorder.read('grades', Duration.zero, error: error);
    recorder.write('grades', error: error, stack: StackTrace.fromString(''));
    expect(sink.records.where((r) => r.name.endsWith('_failed')), hasLength(2));
    for (final failed in sink.records.where(
      (r) => r.name.endsWith('_failed'),
    )) {
      expect(failed.properties.containsKey('source'), isFalse);
    }
  });
}

class _AppService extends Fake implements frb.BridgeAppService {
  String? account;
  @override
  void setAccount({String? username, frb.UserProfile? profile}) {
    account = username;
  }

  final counters =
      <(frb.CounterEvent, frb.Feature, frb.Route, frb.CounterResult)>[];
  final timings = <frb.TimingMetric>[];
  @override
  Future<bool> enqueueCounter({
    required frb.CounterEvent event,
    required frb.Feature feature,
    required frb.Route route,
    required frb.CounterResult result,
  }) async {
    counters.add((event, feature, route, result));
    return true;
  }

  @override
  Future<bool> enqueueTiming({
    required frb.TimingMetric metric,
    required frb.Feature feature,
    required frb.Route route,
    required frb.TimingBucket bucket,
  }) async {
    timings.add(metric);
    return true;
  }
}

class _Adapter extends Fake implements BridgeAdapter {
  _Adapter(this.handles);
  final List<_Client> handles;
  @override
  Future<BridgeSessionClient> open({
    required String configDir,
    frb.BridgeAppService? appService,
  }) async {
    final handle = _Client();
    handles.add(handle);
    return LiveBridgeSessionClient(handle, configDir: configDir);
  }
}

class _Login extends Fake implements frb.BridgeInteractiveLogin {}

class _Client extends Fake implements frb.BridgeClient {
  bool closed = false;
  @override
  Future<void> dispose() async {
    closed = true;
  }

  @override
  Future<String> exportRawDiagnostics() async =>
      '{"redacted":true,"records":[{}]}';
  @override
  frb.BridgeInteractiveLogin beginInteractiveLogin({
    required String username,
  }) => _Login();
  @override
  Future<frb.BridgeInteractiveLoginOutcome> login({
    required String username,
    required String password,
    frb.BridgeInteractiveLogin? handle,
  }) async => frb.BridgeInteractiveLoginOutcome(
    login: handle!,
    readiness: frb.LoginReadiness.noneReady,
    routes: const [
      frb.BridgeInteractiveRouteResult(
        route: ConnectionMode.direct,
        state: frb.InteractiveRouteState.failed,
        revision: 1,
        validForMillis: 0,
        error: frb.BridgeSafeError(
          code: frb.BridgeErrorCode.networkError,
          kind: frb.ErrorKind.network,
          retryable: true,
          message: 'PRIVATE',
          diagnosticJson:
              '{"source":"$source","reason":"campus_network_required"}',
        ),
      ),
      frb.BridgeInteractiveRouteResult(
        route: ConnectionMode.webVpn,
        state: frb.InteractiveRouteState.failed,
        revision: 1,
        validForMillis: 0,
        error: frb.BridgeSafeError(
          code: frb.BridgeErrorCode.invalidCredentials,
          kind: frb.ErrorKind.authentication,
          retryable: false,
          message: 'PRIVATE',
          authStage: 'submission',
          authReason: 'identity_mismatch',
          diagnosticJson: '{"source":"$source","status":401}',
        ),
      ),
    ],
  );
}
