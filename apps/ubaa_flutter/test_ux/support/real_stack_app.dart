import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/app_service_host.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_host/ubaa_host.dart';
import 'package:ubaa_platform/ubaa_platform.dart';
import 'package:ubaa_test_support/privacy.dart';
import 'package:ubaa_test_support/ubaa_test_support.dart';

import 'rust_sim_lib.dart';
import 'sim_campus_server.dart';

/// 与生产 `SecureLocalAccountStore` 保持一致的 32 位十六进制账号 ID 与 32 字节密钥内存仓储。
final class SimLocalAccountStore implements LocalAccountStore {
  LocalAccount? _account;
  bool _canRestore = false;
  int _generation = 1;
  int _counter = 1;
  final Map<String, String> _idsByUser = <String, String>{};
  final Map<String, Uint8List> _keysById = <String, Uint8List>{};

  @override
  Future<LocalAccountState?> read() async => LocalAccountState(
    account: _account,
    canRestore: _canRestore,
    generation: _generation,
  );

  @override
  Future<LocalAccountState> retain(
    String username, {
    required bool retainSession,
  }) async {
    final trimmed = username.trim();
    final id = _idsByUser.putIfAbsent(
      trimmed,
      () => (_counter++).toRadixString(16).padLeft(32, '0'),
    );
    _keysById.putIfAbsent(
      id,
      () => Uint8List.fromList(List<int>.filled(32, (_counter % 200) + 7)),
    );
    _account = LocalAccount(id: id, username: trimmed);
    _canRestore = retainSession;
    _generation++;
    return LocalAccountState(
      account: _account,
      canRestore: _canRestore,
      generation: _generation,
    );
  }

  @override
  Future<Uint8List> cacheKey(LocalAccount account) async {
    final saved = _keysById[account.id];
    if (saved == null) throw StateError('缺少账号 ${account.id} 的缓存密钥');
    return Uint8List.fromList(saved);
  }

  @override
  Future<void> signOut() async {
    _canRestore = false;
    _generation++;
  }

  @override
  Future<void> removeAccount(String accountId) async {
    if (_account?.id == accountId) {
      _account = null;
      _canRestore = false;
      _generation++;
    }
    _keysById.remove(accountId);
  }
}

/// 启动 100% 真实生产链路（UI -> Host -> AppSession -> LiveBridgeAdapter ->
/// 真实 Rust ubaa_flutter_bridge 动态库 -> 加密 SQLite -> 本地仿真校园服）的测试上下文。
final class RealStackTestEnv {
  RealStackTestEnv._({
    required this.server,
    required this.configDir,
    required this.localAccountStore,
    required this.credentialVault,
    required this.appServiceHandle,
    required this.appServiceBackend,
  });

  final SimCampusServer server;
  final Directory configDir;
  final SimLocalAccountStore localAccountStore;
  final MemoryCredentialVault credentialVault;
  final BridgeAppService appServiceHandle;
  final BridgeAppServiceBackend appServiceBackend;

  static Future<RealStackTestEnv> create({
    Map<String, Object?>? appServiceBootstrap,
    String appVersion = '2.1.0+15',
    String gatewayState = 'campus',
  }) async {
    await initializeUxSimRustLibrary();
    final server = await SimCampusServer.start();
    if (appServiceBootstrap != null) {
      server.appServiceBootstrapPayload = appServiceBootstrap;
    }
    final configDir = await Directory.systemTemp.createTemp('ubaa-ux-e2e-');
    await server.bindConfigDir(configDir, gatewayState: gatewayState);
    final accountStore = SimLocalAccountStore();
    final vault = MemoryCredentialVault();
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
      appServiceHandle: appService,
      appServiceBackend: BridgeAppServiceBackend(appService),
    );
  }

  /// 构建完整生产 `UbaaAppHost`（仅替换平台安全存储与偏好为内存实现，其余 100% 为生产代码）。
  Widget buildHost({
    Key? key,
    PreferenceValues? preferenceValues,
    Stream<bool>? networkChanges,
    Future<bool> Function(Uri)? openExternalLink,
  }) => UbaaAppHost(
    key: key,
    backend: LiveBridgeAdapter(
      configDirOverride: configDir.path,
      appServiceOverride: appServiceHandle,
    ),
    preferenceValues: preferenceValues ?? acceptedPrivacyPreferences(),
    localAccountStore: localAccountStore,
    credentialVault: credentialVault,
    networkChanges: networkChanges,
    urlOpener: openExternalLink ?? (_) async => true,
  );

  /// 释放 Rust 句柄、停止回环服务并清理临时目录。
  Future<void> dispose() async {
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
