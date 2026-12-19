import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/app_service_host.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_domain/ubaa_domain.dart' show bundledPrivacyPolicy;
import 'package:ubaa_host/ubaa_host.dart';
import 'package:ubaa_platform/shared_accounts.dart'
    as shared
    show SecureMaterialStore;
import 'package:ubaa_platform/ubaa_platform.dart';
import 'package:ubaa_test_support/privacy.dart';
import 'package:ubaa_test_support/recovery.dart'
    show MemoryMaterials, pumpRecoveryUntil;
import 'package:ubaa_test_support/ubaa_test_support.dart';

import 'synthetic_file_materials.dart';
import 'rust_sim_lib.dart';
import 'sim_campus_server.dart';

/// 启动 100% 真实生产链路（UI -> Host -> AppSession -> LiveBridgeAdapter ->
/// 真实 Rust ubaa_flutter_bridge 动态库 -> 加密 SQLite -> 本地仿真校园服）的测试上下文。
final class RealStackTestEnv {
  RealStackTestEnv._({
    required this.server,
    required this.configDir,
    required this.localAccountStore,
    required this.credentialVault,
    required this.fixtureMaterials,
    this.desktop,
    required this.appServiceHandle,
    required this.appServiceBackend,
  });

  final SimCampusServer server;
  final Directory configDir;
  final AccountStateStore localAccountStore;
  final CredentialVault credentialVault;
  final shared.SecureMaterialStore fixtureMaterials;
  final BridgeDesktopAccounts? desktop;
  final BridgeAppService appServiceHandle;
  final BridgeAppServiceBackend appServiceBackend;

  static Future<RealStackTestEnv> create({
    Map<String, Object?>? appServiceBootstrap,
    String appVersion = '2.1.0+15',
    String gatewayState = 'campus',
    bool sharedMaterials = false,
  }) async {
    await initializeUxSimRustLibrary();
    final server = await SimCampusServer.start();
    if (appServiceBootstrap != null) {
      server.appServiceBootstrapPayload = appServiceBootstrap;
    }
    final configDir = await Directory.systemTemp.createTemp('ubaa-ux-e2e-');
    await server.bindConfigDir(configDir, gatewayState: gatewayState);

    final materials = sharedMaterials
        ? SecureMaterialStore(
            transport: SyntheticFileMaterials(configDir),
            configDirectory: configDir.path,
          )
        : _StackMaterials(configDir.path);
    await materials.probe();
    final desktop = sharedMaterials
        ? await BridgeDesktopAccounts.open(syntheticRoot: configDir.path)
        : null;
    final session = desktop == null
        ? null
        : await desktopSessionCapabilities(backend: desktop);
    final accountStore = session == null
        ? MobileAccountStateStore(materials)
        : session.accountStore!;
    final vault = session?.credentialVault ?? MemoryCredentialVault();
    final appService = await BridgeAppService.open(
      configDir: configDir.path,
      serviceUrl: server.baseUrl,
      channel: 'github',
      appVersion: appVersion,
      platform: BridgeAppServicePlatform.macos,
      release: false,
      surface: BridgeAppServiceSurface.gui,
      policyVersion: bundledPrivacyPolicy.version,
      pendingHostPrivacy: false,
    );
    return RealStackTestEnv._(
      server: server,
      configDir: configDir,
      localAccountStore: accountStore,
      credentialVault: vault,
      fixtureMaterials: materials,
      desktop: desktop,
      appServiceHandle: appService,
      appServiceBackend: BridgeAppServiceBackend(appService),
    );
  }

  /// 构建完整生产 `UbaaAppHost`（仅替换平台安全存储与偏好为内存实现，其余 100% 为生产代码）。
  Widget buildHost({
    Key? key,
    PreferenceValues? preferenceValues,
    CredentialVault? credentialVault,
    Stream<bool>? networkChanges,
    ScheduleWidgetGateway? scheduleWidgetGateway,
    BhpanFilePicker bhpanFilePicker = const SystemBhpanFilePicker(),
    Future<bool> Function(Uri)? openExternalLink,
  }) => UbaaAppHost(
    key: key,
    backend: LiveBridgeAdapter(
      configDirOverride: configDir.path,
      appServiceOverride: appServiceHandle,
    ),
    preferenceValues: preferenceValues ?? acceptedPrivacyPreferences(),
    localAccountStore: localAccountStore,
    credentialVault: credentialVault ?? this.credentialVault,
    networkChanges: networkChanges,
    scheduleWidgetGateway: scheduleWidgetGateway,
    bhpanFilePicker: bhpanFilePicker,
    urlOpener: openExternalLink ?? (_) async => true,
  );

  /// 等待界面已启动的材料事务释放文件锁。真实 I/O 和虚拟时钟上的锁重试都需要继续推进。
  Future<void> settleMaterials(WidgetTester tester) async {
    final materials = fixtureMaterials;
    if (materials is _StackMaterials && materials.pending != 0) {
      await pumpUntilReal(
        tester,
        () => materials.pending == 0,
        reason: '本机材料事务未结束',
      );
    }
  }

  Future<void> unmount(WidgetTester tester) async {
    server.releaseAll();
    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(() async {
      var drained = false;
      final barrier = fixtureMaterials.coordinate(() async => drained = true);
      await pumpRecoveryUntil(tester, () => drained, settle: false);
      await barrier;
      await dispose();
    });
  }

  /// 释放 Rust 句柄、停止回环服务并清理临时目录。
  Future<void> dispose() async {
    desktop?.dispose();
    appServiceHandle.dispose();
    await server.close();
    for (var attempt = 0; attempt < 5; attempt++) {
      if (!configDir.existsSync()) break;
      try {
        await configDir.delete(recursive: true);
        break;
      } on FileSystemException {
        if (attempt == 4) break;
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
    }
  }
}

// 仅记录测试内存材料的在途事务，不改变协调器、锁超时或错误处理。
final class _StackMaterials extends shared.SecureMaterialStore {
  _StackMaterials(String root)
    : super(transport: MemoryMaterials(), configDirectory: root);

  int pending = 0;

  @override
  Future<T> coordinate<T>(Future<T> Function() action) async {
    pending++;
    try {
      return await super.coordinate(action);
    } finally {
      pending--;
    }
  }
}

/// 在真实异步 I/O（FFI + Loopback HTTP）环境中轮询推进 Flutter 帧直到条件成立。
Future<void> pumpUntilReal(
  WidgetTester tester,
  bool Function() condition, {
  Duration timeout = const Duration(seconds: 15),
  Duration step = const Duration(milliseconds: 50),
  String? reason,
  String Function()? debugInfo,
}) async {
  final deadline = DateTime.now().add(timeout);
  while (DateTime.now().isBefore(deadline)) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 25)),
    );
    await tester.pump(step);
    if (condition()) return;
  }
  await tester.pump();
  final visibleTexts = find
      .byType(Text)
      .evaluate()
      .map((e) => (e.widget as Text).data)
      .whereType<String>()
      .take(25)
      .toList();
  final extra = debugInfo?.call();
  expect(
    condition(),
    isTrue,
    reason:
        '${reason ?? '等待真实跨层条件超时（${timeout.inSeconds}s）'}\n'
        '当前页面文本：$visibleTexts${extra == null ? '' : '\n$extra'}',
  );
}
