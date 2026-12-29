import 'dart:async';
import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_app/ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/host.dart';
import 'package:ubaa_app/platform.dart';
import 'package:ubaa_app/src/host/phase_home.dart';
import 'package:ubaa_test_support/ubaa_test_support.dart';
import '../support/host/fakes.dart' show fixtureCapabilities;

void _registerBootstrapTests() {
  test('共享 bootstrap 严格按初始化顺序启动同一宿主', () async {
    final events = <String>[];
    final vault = MemoryCredentialVault();
    final picker = MemoryPhotoPicker();
    final scanner = MemoryQrScanner();
    GlobalKey<NavigatorState>? navigatorKey;
    final permissions = MemoryPermissionGateway();
    final locations = MemoryLocationProvider();
    Widget? launched;

    await bootstrapUbaaHost(
      readThemeMode: () async => ThemeMode.system,
      ensureFlutterInitialized: () => events.add('binding'),
      initializeSdk: () async {
        events.add('sdk:start');
        await Future<void>.delayed(Duration.zero);
        events.add('sdk:end');
      },
      debugHello: () {
        events.add('hello');
        return 'UBAA FRB 2.13.0';
      },
      createCapabilities: (key) async {
        navigatorKey = key;
        events.add('capabilities:start');
        await Future<void>.delayed(Duration.zero);
        events.add('capabilities:end');
        return PlatformCapabilities(
          credentialVault: vault,
          photoPicker: picker,
          qrScanner: scanner,
          permissionGateway: permissions,
          locationProvider: locations,
        );
      },
      runApplication: (app) {
        events.add(app is UbaaAppHost ? 'host' : 'splash');
        launched = app;
      },
    );

    expect(events, <String>[
      'binding',
      'splash',
      'sdk:start',
      'sdk:end',
      'hello',
      'capabilities:start',
      'capabilities:end',
      'host',
    ]);
    final host = launched! as UbaaAppHost;
    expect(host.credentialVault, same(vault));
    expect(host.media.photoPicker, same(picker));
    expect(host.media.qrScanner, same(scanner));
    expect(navigatorKey, isNotNull);
    expect(host.navigatorKey, same(navigatorKey));
    expect(host.media.permissionGateway, same(permissions));
    expect(host.media.locationProvider, same(locations));
  });

  test('SDK 初始化失败时不探测 hello、不创建能力并向上传播', () async {
    final events = <String>[];
    final failure = StateError('脱敏 SDK 初始化失败');

    await expectLater(
      bootstrapUbaaHost(
        readThemeMode: () async => ThemeMode.system,
        ensureFlutterInitialized: () => events.add('binding'),
        initializeSdk: () async {
          events.add('sdk');
          throw failure;
        },
        debugHello: () {
          events.add('hello');
          return 'UBAA FRB 2.13.0';
        },
        createCapabilities: (_) async {
          events.add('capabilities');
          return fixtureCapabilities();
        },
        runApplication: (_) => events.add('runApp'),
      ),
      throwsA(same(failure)),
    );
    expect(events, <String>['binding', 'runApp', 'sdk', 'runApp']);
  });

  test('debug hello 失败时不创建能力并向上传播', () async {
    final events = <String>[];

    await expectLater(
      bootstrapUbaaHost(
        readThemeMode: () async => ThemeMode.system,
        ensureFlutterInitialized: () => events.add('binding'),
        initializeSdk: () async => events.add('sdk'),
        debugHello: () {
          events.add('hello');
          return 'unexpected';
        },
        createCapabilities: (_) async {
          events.add('capabilities');
          return fixtureCapabilities();
        },
        runApplication: (_) => events.add('runApp'),
      ),
      throwsA(isA<AssertionError>()),
    );
    expect(events, <String>['binding', 'runApp', 'sdk', 'hello', 'runApp']);
  });
}

void main() {
  _registerBootstrapTests();
  testWidgets('SDK 等待期间启动页可绘制，完成后才装配宿主', (tester) async {
    final gate = Completer<void>();
    Widget? current;
    var capabilities = 0;
    final pending = bootstrapUbaaHost(
      readThemeMode: () async => ThemeMode.system,
      ensureFlutterInitialized: () {},
      initializeSdk: () => gate.future,
      debugHello: () => 'UBAA FRB 2.13.0',
      createCapabilities: (_) async {
        capabilities++;
        return fixtureCapabilities();
      },
      runApplication: (app) => current = app,
    );
    await tester.pump();
    await tester.pumpWidget(current!);
    expect(find.byType(UbaaSplashView), findsOneWidget);
    expect(capabilities, 0);
    gate.complete();
    await pending;
    expect(current, isA<UbaaAppHost>());
    expect(capabilities, 1);
  });
  for (final phase in ['SDK 初始化', 'Bridge 自检', '平台能力初始化']) {
    testWidgets('$phase 失败有安全诊断和重启指引，保留原始错误', (tester) async {
      final failure = StateError('/private/secret=fixture');
      final apps = <Widget>[];
      await expectLater(
        bootstrapUbaaHost(
          readThemeMode: () async => ThemeMode.system,
          ensureFlutterInitialized: () {},
          initializeSdk: () async {
            if (phase == 'SDK 初始化') throw failure;
          },
          debugHello: () {
            if (phase == 'Bridge 自检') throw failure;
            return 'UBAA FRB 2.13.0';
          },
          createCapabilities: (_) async {
            if (phase == '平台能力初始化') throw failure;
            return fixtureCapabilities();
          },
          runApplication: apps.add,
        ),
        throwsA(same(failure)),
      );
      await tester.pumpWidget(apps.last);
      expect(find.text('请关闭应用后重新打开。'), findsOneWidget);
      expect(find.textContaining('诊断编号：UBAA-'), findsOneWidget);
      expect(find.text('失败阶段：$phase'), findsOneWidget);
      expect(find.textContaining('/private'), findsNothing);
      expect(apps.whereType<UbaaAppHost>(), isEmpty);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('材料传输失败时重试启动重新执行平台初始化', (tester) async {
    var sdkCalls = 0;
    var capabilityCalls = 0;
    final apps = <Widget>[];
    await expectLater(
      bootstrapUbaaHost(
        readThemeMode: () async => ThemeMode.system,
        readAccent: () async => UbaaAccent.blue,
        ensureFlutterInitialized: () {},
        initializeSdk: () async => sdkCalls++,
        debugHello: () => 'UBAA FRB 2.13.0',
        createCapabilities: (_) async {
          if (++capabilityCalls == 1) throw const SecureMaterialException();
          final base = fixtureCapabilities();
          return PlatformCapabilities(
            credentialVault: base.credentialVault,
            photoPicker: base.photoPicker,
            permissionGateway: base.permissionGateway,
            locationProvider: base.locationProvider,
            materialRecovery: MaterialTransactionRecovery.reconciled,
          );
        },
        runApplication: apps.add,
      ),
      throwsA(isA<SecureMaterialException>()),
    );
    await tester.pumpWidget(apps.last);
    expect(find.text('本机安全存储不可用'), findsOneWidget);
    await tester.tap(find.text('重试启动'));
    await tester.pump();
    expect(sdkCalls, 1);
    expect(capabilityCalls, 2);
    final host = apps.last as UbaaAppHost;
    expect(host.materialRecovery, MaterialTransactionRecovery.reconciled);
  });

  testWidgets('安全数据不可恢复时停止启动并提示保留原件', (tester) async {
    final apps = <Widget>[];
    await expectLater(
      bootstrapUbaaHost(
        readThemeMode: () async => ThemeMode.system,
        readAccent: () async => UbaaAccent.blue,
        ensureFlutterInitialized: () {},
        initializeSdk: () async {},
        debugHello: () => 'UBAA FRB 2.13.0',
        createCapabilities: (_) async =>
            throw const MaterialTransactionUnrecoverable(),
        runApplication: apps.add,
      ),
      throwsA(isA<MaterialTransactionUnrecoverable>()),
    );
    await tester.pumpWidget(apps.last);
    expect(find.text('无法确认本机账号数据的完整性，请保留应用数据并联系支持'), findsOneWidget);
    expect(find.text('重试启动'), findsNothing);
    expect(apps.whereType<UbaaAppHost>(), isEmpty);
  });

  testWidgets('HostPhaseHome 保持最小启动屏停留并在就绪后平滑淡出至首页，减弱动态时跳过淡出', (tester) async {
    Future<AppSession> createSession() async {
      final session = AppSession(
        configDir: '/tmp/ubaa-splash-transition',
        bridge: FakeBridgeAdapter(
          accountClientFactory: (_, _) => FakeBridgeSessionClient(),
        ),
        localAccountStore: MemoryLocalAccountStore(
          initialAccount: const LocalAccount(id: 'id', username: 'user'),
        ),
      );
      addTearDown(session.dispose);
      return session;
    }

    final session = await createSession();
    final shownAt = clock.now();
    await tester.pumpWidget(
      MaterialApp(
        home: HostPhaseHome(
          session: session,
          splashShownAt: shownAt,
          minimumSplashDuration: const Duration(milliseconds: 450),
          splashTransitionDuration: const Duration(milliseconds: 240),
          buildLogin: () => const Text('login-body'),
          buildShell: () => const Text('home-body'),
        ),
      ),
    );
    expect(find.byType(UbaaSplashView), findsOneWidget);
    expect(find.text('home-body'), findsNothing);

    final splashFade = find.descendant(
      of: find.byType(HostPhaseHome),
      matching: find.byType(FadeTransition),
    );
    await session.bootstrap(triggerStartupRevalidation: false);
    await tester.pump();
    // 首页已准备就绪挂载在底层，启动屏在最短停留期内保持遮盖且尚未开始淡出。
    expect(find.text('home-body'), findsOneWidget);
    expect(find.byType(UbaaSplashView), findsOneWidget);
    expect(splashFade, findsNothing);

    // 到达最短停留时间后进入平滑淡出过渡。
    await tester.pump(const Duration(milliseconds: 450));
    expect(splashFade, findsOneWidget);
    expect(find.byType(UbaaSplashView), findsOneWidget);

    // 淡出完成后彻底移除启动屏覆盖层。
    await tester.pump(const Duration(milliseconds: 250));
    await tester.pump();
    expect(find.byType(UbaaSplashView), findsNothing);
    expect(splashFade, findsNothing);
    expect(find.text('home-body'), findsOneWidget);

    // 减弱动态下，最短停留期满后直接撤下启动屏，不播放淡出动画。
    final reducedSession = await createSession();
    await tester.pumpWidget(
      MediaQuery(
        data: const MediaQueryData(disableAnimations: true),
        child: MaterialApp(
          home: HostPhaseHome(
            session: reducedSession,
            splashShownAt: clock.now(),
            minimumSplashDuration: const Duration(milliseconds: 200),
            splashTransitionDuration: const Duration(milliseconds: 240),
            buildLogin: () => const Text('login-body'),
            buildShell: () => const Text('home-body-reduced'),
          ),
        ),
      ),
    );
    await reducedSession.bootstrap(triggerStartupRevalidation: false);
    await tester.pump();
    expect(find.byType(UbaaSplashView), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 200));
    expect(splashFade, findsNothing);
    expect(find.byType(UbaaSplashView), findsNothing);
    expect(find.text('home-body-reduced'), findsOneWidget);
  });
}
