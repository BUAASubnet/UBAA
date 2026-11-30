import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_platform/ubaa_platform.dart';
import 'package:ubaa_test_support/async_pause.dart';
import 'package:ubaa_test_support/ubaa_test_support.dart';

void main() {
  test('界面从共享持久状态显示选择、关闭和待重试删除', () async {
    final store = _Store();
    final gui = AppController(backend: _Backend(store));
    final command = _Backend(store);
    addTearDown(gui.dispose);
    final notifications = <AppServiceView>[];
    gui.addListener(() => notifications.add(gui.appService));

    await gui.refreshAppService();
    expect(gui.appService.consent, AppServiceConsent.unasked);
    store.rejectAgreement = true;
    expect((await gui.agreePrivacyPolicy()).consent, AppServiceConsent.unasked);
    store.rejectAgreement = false;
    expect((await gui.agreePrivacyPolicy()).consent, AppServiceConsent.agreed);

    await command.setAppServiceTelemetry(false);
    await gui.refreshAppService();
    expect(gui.appService.telemetryEnabled, isFalse);

    final pending = gui.eraseUploadedTelemetry();
    await store.eraseStarted.future;
    expect(gui.appService.erase, AppServiceEraseStatus.running);
    expect(
      (await command.appServiceState()).erase,
      AppServiceEraseStatus.pending,
    );
    store.eraseReply.complete();
    expect(await pending, AppServiceEraseOutcome.pending);
    expect(gui.appService.erase, AppServiceEraseStatus.pending);
    expect(
      notifications.map((state) => state.erase),
      contains(AppServiceEraseStatus.running),
    );

    await gui.withdrawPrivacyConsent();
    expect(gui.appService.consent, AppServiceConsent.basic);
    expect(gui.appService.canErase, isTrue);
  });

  test('更新和公告投影保留版本，按本机时间筛选，读取与忽略通知监听者', () async {
    final store = _Store()..consent = AppServiceConsent.agreed;
    final gui = AppController(backend: _Backend(store));
    addTearDown(gui.dispose);
    await gui.refreshAppService();
    expect(gui.appUpdate, isNull);
    expect(gui.pendingAnnouncements, isEmpty);

    var notifications = 0;
    gui.addListener(() => notifications++);
    await gui.refreshAppBootstrap(force: true);
    expect(store.bootstrapForces, [true]);
    expect(gui.appUpdate?.latestVersion, '2.3.0+15');
    expect(gui.appUpdate?.availableDismissed, isFalse);
    expect(gui.pendingAnnouncements.map((item) => item.id), [
      'first',
      'second',
    ]);

    await gui.markAnnouncementRead('first');
    await gui.dismissUpdateAvailable();
    expect(gui.pendingAnnouncements.map((item) => item.id), ['second']);
    expect(store.dismissed, '2.3.0+15');
    expect(gui.appUpdate?.availableDismissed, isTrue);
    expect(notifications, 3);

    await gui.withdrawPrivacyConsent();
    expect(gui.appUpdate, isNull);
    expect(gui.pendingAnnouncements, isEmpty);
    await gui.agreePrivacyPolicy();
    await Future<void>.delayed(Duration.zero);
    expect(store.bootstrapForces, [true, true]);
    expect(gui.appUpdate?.availableDismissed, isTrue);
  });

  test('自动恢复和自动刷新不弹出提示，主动重试和下拉各发出一次信号', () async {
    final backend = _Backend(_Store());
    final gui = AppController(backend: backend);
    addTearDown(gui.dispose);
    var prompts = 0;
    final subscription = gui.updatePromptRequests.listen((_) => prompts++);
    addTearDown(subscription.cancel);
    await gui.initialize();
    gui.setUsername('synthetic-user');
    gui.setPassword('synthetic-password');
    await gui.submitLogin();
    await gui.refreshHome();
    backend.gated = true;
    backend.gatedAuth = true;
    await gui.resumeSession();
    expect(gui.error?.code, UbaaErrorCode.updateRequired);
    backend.gatedAuth = false;
    await gui.resumeSession();
    await Future<void>.delayed(Duration.zero);
    expect(backend.deniedReads, greaterThan(0));
    expect(prompts, 0);
    await gui.retryFeature(FeatureId.schedule);
    await Future<void>.delayed(Duration.zero);
    expect(prompts, 1);
    await gui.refreshHomePage();
    await Future<void>.delayed(Duration.zero);
    expect(prompts, 2);
  });

  for (final writeReadback in [false, true]) {
    test('主动下拉加入${writeReadback ? '写后自动核对' : '自动读取'}，门控只提示一次', () async {
      final backend = _PendingGateBackend();
      final gui = AppController(backend: backend);
      addTearDown(gui.dispose);
      var prompts = 0;
      final subscription = gui.updatePromptRequests.listen((_) => prompts++);
      addTearDown(subscription.cancel);
      await gui.initialize();
      gui.setUsername('synthetic-user');
      gui.setPassword('synthetic-password');
      await gui.submitLogin();
      await gui.refreshHome();

      backend.holdSignin = true;
      final automatic = writeReadback
          ? gui.internalRefreshAfterWrite(WriteOperation.signinPerform)
          : gui.internalRefreshHome(only: [FeatureId.signin]);
      await backend.started.future;
      final manual = gui.refreshHomePage();
      await Future<void>.delayed(Duration.zero);
      expect(prompts, 0);
      backend.reject.complete();
      await Future.wait([automatic, manual]);
      await Future<void>.delayed(Duration.zero);
      expect(backend.deniedReads, 1, reason: '主动与自动操作共用同一次读取');
      expect(prompts, 1);
    });
  }

  test('已知门控时主动登录保留会话，撤回后可重新提交', () async {
    final store = _Store()
      ..consent = AppServiceConsent.agreed
      ..gateActive = true;
    final backend = _Backend(store);
    final gui = AppController(backend: backend);
    addTearDown(gui.dispose);
    await gui.initialize();
    await gui.refreshAppBootstrap(force: true);
    gui.setUsername('synthetic-user');
    gui.setPassword('synthetic-password');
    final prompt = gui.updatePromptRequests.first;
    await gui.submitLogin();
    await prompt;
    expect(gui.error?.code, UbaaErrorCode.updateRequired);
    expect(gui.error?.retryable, isFalse);
    expect(backend.loginCalls, 0);
    await gui.withdrawPrivacyConsent();
    await gui.submitLogin();
    expect(backend.loginCalls, 1);
    expect(gui.phase, AppPhase.home);
  });

  test('门控状态读取失败时缓存横幅不阻止提交登录', () async {
    final store = _Store()
      ..consent = AppServiceConsent.agreed
      ..gateActive = true;
    final backend = _Backend(store);
    final gui = AppController(backend: backend);
    addTearDown(gui.dispose);
    await gui.initialize();
    await gui.refreshAppBootstrap(force: true);
    expect(gui.appUpdate?.gateActive, isTrue);

    store.rejectRead = true;
    gui.setUsername('synthetic-user');
    gui.setPassword('synthetic-password');
    await gui.submitLogin();
    expect(backend.loginCalls, 1);
    expect(gui.phase, AppPhase.home);
  });

  test('更换登录账号后，旧提交的更新门控结果不发布', () async {
    final (gui, backend) = await _loginWithUpdateGate();
    final pause = backend.store.stateReadPause = AsyncPause();
    final previousLogin = gui.submitLogin();
    await pause.reached;
    gui.setUsername('other-fixture-user');
    gui.setPassword('other-fixture-password');
    pause.release();
    await previousLogin;

    expect(gui.error, isNull);
    expect(backend.loginCalls, 0);
    backend.store.gateActive = false;
    await gui.submitLogin();
    expect(backend.loginCalls, 1);
    expect(gui.user?.username, 'other-fixture-user');
  });

  test('退出后迟到的更新门控放行不能重新登录或保存凭据', () async {
    final vault = MemoryCredentialVault(
      initial: const Credential(
        username: 'fixture-user',
        password: 'fixture-password',
        autoLogin: false,
      ),
    );
    final (gui, backend) = await _loginWithUpdateGate(vault: vault);
    final pause = backend.store.stateReadPause = AsyncPause();
    final previousLogin = gui.submitLogin();
    await pause.reached;
    try {
      await gui.logout();
      backend.store.gateActive = false;
    } finally {
      pause.release();
    }
    await previousLogin;

    expect(vault.saveCount, 0);
    expect(vault.clearCount, 0);
    expect(backend.loginCalls, 0);
    expect(gui.user, isNull);
    expect(gui.phase, AppPhase.login);
  });

  test('后端重建后丢弃旧实例发起的登录门控，保留继任登录页', () async {
    final replacement = _Backend(_Store());
    final (gui, backend) = await _loginWithUpdateGate(
      backendFactory: () => replacement,
    );
    final pause = backend.store.stateReadPause = AsyncPause();
    final previousLogin = gui.submitLogin();
    await pause.reached;
    try {
      expect(await gui.rebuildBackend(), isTrue);
    } finally {
      pause.release();
    }
    await previousLogin;

    expect(gui.error, isNull);
    expect(gui.phase, AppPhase.login);
    expect(backend.loginCalls, 0);
    expect(replacement.loginCalls, 0);
  });

  test('重建期间新提交先等待继任后端再读取登录门控', () async {
    final replacement = _Backend(_Store());
    final factoryStarted = Completer<void>();
    final releaseFactory = Completer<void>();
    final (gui, backend) = await _loginWithUpdateGate(
      backendFactory: () async {
        factoryStarted.complete();
        await releaseFactory.future;
        return replacement;
      },
    );
    gui.internalBackendNeedsRebuild = true;
    final rebuilding = gui.rebuildBackend();
    await factoryStarted.future;

    final login = gui.submitLogin();
    await Future<void>.delayed(Duration.zero);
    expect(replacement.loginCalls, 0);

    releaseFactory.complete();
    await rebuilding;
    await login;

    expect(replacement.loginCalls, 1);
    expect(backend.loginCalls, 0);
  });

  for (final (change, edit) in <(String, Future<void> Function(AppController))>[
    ('修改用户名', (gui) async => gui.setUsername('other-fixture-user')),
    ('修改密码', (gui) async => gui.setPassword('other-fixture-password')),
    ('切换路线', (gui) => gui.setRoutePolicy(RoutePolicy.webvpn)),
  ]) {
    test('重建等待期间$change会丢弃旧登录提交', () async {
      final replacement = _Backend(_Store());
      final factory = AsyncPause();
      final vault = MemoryCredentialVault(
        initial: const Credential(
          username: 'fixture-user',
          password: 'fixture-password',
          autoLogin: false,
        ),
      );
      final (gui, backend) = await _loginWithUpdateGate(
        vault: vault,
        backendFactory: () async {
          await factory.pause();
          return replacement;
        },
      );
      gui.internalBackendNeedsRebuild = true;
      final rebuilding = gui.rebuildBackend();
      await factory.reached;

      final login = gui.submitLogin();
      try {
        await edit(gui);
      } finally {
        factory.release();
      }
      expect(await rebuilding, isTrue);
      await login;

      expect(backend.loginCalls, 0);
      expect(replacement.loginCalls, 0);
      expect(vault.saveCount, 0);
      expect(vault.clearCount, 0);
      expect(gui.error, isNull);
      expect(gui.phase, AppPhase.login);
    });
  }

  test('切换路线再切回后，最初路线代次的登录门控结果仍失效', () async {
    final (gui, backend) = await _loginWithUpdateGate();
    final initialRoute = gui.loginForm.routePolicy;
    final pause = backend.store.stateReadPause = AsyncPause();
    final previousLogin = gui.submitLogin();
    await pause.reached;
    try {
      await gui.setRoutePolicy(RoutePolicy.webvpn);
      await gui.setRoutePolicy(initialRoute);
    } finally {
      pause.release();
    }
    await previousLogin;

    expect(gui.loginForm.routePolicy, initialRoute);
    expect(gui.error, isNull);
    expect(backend.loginCalls, 0);
  });

  test('撤回同意不等待在途启动配置，迟到的刷新不会重开界面', () async {
    final store = _Store()..consent = AppServiceConsent.agreed;
    final gui = AppController(backend: _Backend(store));
    addTearDown(gui.dispose);
    await gui.refreshAppBootstrap(force: true);
    expect(gui.appUpdate, isNotNull);
    final reply = store.bootstrapReply = Completer<void>();
    final refresh = gui.refreshAppBootstrap();
    expect(
      (await gui.withdrawPrivacyConsent()).consent,
      AppServiceConsent.basic,
    );
    expect(gui.appUpdate, isNull);
    reply.complete();
    await refresh;
    expect(gui.appUpdate, isNull);
    expect(gui.pendingAnnouncements, isEmpty);
  });
}

Future<(AppController, _Backend)> _loginWithUpdateGate({
  CredentialVault? vault,
  BackendFactory? backendFactory,
}) async {
  final backend = _Backend(
    _Store()
      ..consent = AppServiceConsent.agreed
      ..gateActive = true,
  );
  final gui = AppController(
    backend: backend,
    backendFactory: backendFactory,
    credentialVault: vault,
  );
  addTearDown(gui.dispose);
  await gui.initialize();
  await gui.refreshAppBootstrap(force: true);
  if (vault == null) {
    gui.setUsername('fixture-user');
    gui.setPassword('fixture-password');
  }
  expect(gui.appUpdate?.gateActive, isTrue);
  return (gui, backend);
}

class _Store {
  bool rejectAgreement = false;
  bool rejectRead = false;
  bool enabled = false;
  var consent = AppServiceConsent.unasked;
  bool installed = false;
  var erase = AppServiceEraseStatus.idle;
  final eraseStarted = Completer<void>();
  final eraseReply = Completer<void>();
  final bootstrapForces = <bool>[];
  final read = <String>{};
  String? dismissed;
  bool gateActive = false;
  Completer<void>? bootstrapReply;
  AsyncPause? stateReadPause;
}

class _PendingGateBackend extends _Backend implements ProgressiveReadBackend {
  _PendingGateBackend() : super(_Store());

  bool holdSignin = false;
  final started = Completer<void>();
  final reject = Completer<void>();

  @override
  Future<FeatureReadTask?> beginFeatureRead(
    FeatureId feature,
    FeatureQuery? query,
  ) async => null;

  @override
  Future<FeatureResult> loadFeature(FeatureId feature) async {
    if (holdSignin && feature == FeatureId.signin) {
      if (!started.isCompleted) started.complete();
      await reject.future;
      deniedReads++;
      throw const BackendException(UbaaErrorCode.updateRequired);
    }
    return super.loadFeature(feature);
  }
}

class _Backend extends DemoBackend implements AppBootstrapBackend {
  _Backend(this.store) : super(loginDelay: Duration.zero);
  final _Store store;
  bool gated = false;
  bool gatedAuth = false;
  int loginCalls = 0;
  int deniedReads = 0;

  @override
  Future<AuthStatus> authStatus() async {
    if (gatedAuth) throw const BackendException(UbaaErrorCode.updateRequired);
    return super.authStatus();
  }

  @override
  Future<void> login(LoginInput input) {
    loginCalls++;
    return super.login(input);
  }

  @override
  Future<FeatureResult> loadFeature(FeatureId feature) async {
    if (gated) {
      deniedReads++;
      throw const BackendException(UbaaErrorCode.updateRequired);
    }
    if (await super.authStatus() != AuthStatus.signedIn) {
      throw const BackendException(UbaaErrorCode.authenticationRequired);
    }
    return FeatureResult.success(
      details: [FeatureDetail(title: feature.title)],
    );
  }

  AppAnnouncement _announcement(String id, int start, int? end) =>
      AppAnnouncement(
        id: id,
        level: AppAnnouncementLevel.popup,
        title: '公告',
        body: '正文',
        startsAt: DateTime.now().add(Duration(days: start)),
        endsAt: end == null ? null : DateTime.now().add(Duration(days: end)),
      );

  late final _announcements = [
    _announcement('first', -1, 1),
    _announcement('expired', -2, -1),
    _announcement('future', 1, 2),
    _announcement('second', -1, null),
  ];

  @override
  Future<AppServiceView> appServiceState() async {
    if (store.stateReadPause case final pause?) {
      store.stateReadPause = null;
      await pause.pause();
    }
    if (store.rejectRead) throw StateError('合成持久化读取失败');
    return AppServiceView(
      available: true,
      telemetryAllowed: true,
      consent: store.consent,
      policyVersion: 1,
      agreedPolicyVersion: store.consent == AppServiceConsent.agreed ? 1 : null,
      telemetryEnabled: store.enabled,
      canErase: store.installed,
      erase: store.erase,
      update: store.bootstrapForces.isEmpty
          ? null
          : AppUpdateView(
              status: store.gateActive
                  ? AppUpdateStatus.updateRequired
                  : AppUpdateStatus.updateAvailable,
              latestVersion: '2.3.0+15',
              gateActive: store.gateActive,
              availableDismissed: store.dismissed == '2.3.0+15',
            ),
      announcements: store.bootstrapForces.isEmpty
          ? const []
          : _announcements
                .where((item) => !store.read.contains(item.id))
                .toList(),
    );
  }

  @override
  Future<void> refreshAppBootstrap({required bool force}) async {
    store.bootstrapForces.add(force);
    await store.bootstrapReply?.future;
  }

  @override
  Future<AppServiceView> markAppAnnouncementRead(String id) {
    store.read.add(id);
    return appServiceState();
  }

  @override
  Future<AppServiceView> dismissAppUpdateAvailable(String latestVersion) {
    store.dismissed = latestVersion;
    return appServiceState();
  }

  @override
  Future<AppServiceView> agreeAppService() async {
    if (store.rejectAgreement) throw StateError('合成持久化失败');
    store.consent = AppServiceConsent.agreed;
    store.enabled = true;
    store.installed = true;
    return appServiceState();
  }

  @override
  Future<AppServiceView> enterBasicAppService() async {
    store.consent = AppServiceConsent.basic;
    return appServiceState();
  }

  @override
  Future<AppServiceView> setAppServiceTelemetry(bool enabled) async {
    store.enabled = enabled;
    return appServiceState();
  }

  @override
  Future<AppServiceEraseOutcome> eraseAppService() async {
    store.erase = AppServiceEraseStatus.pending;
    store.eraseStarted.complete();
    await store.eraseReply.future;
    return AppServiceEraseOutcome.pending;
  }

  @override
  Future<void> uploadAppService({required bool force}) async {}

  @override
  Future<void> recordAppService(TelemetryRecord record) async {}
}
