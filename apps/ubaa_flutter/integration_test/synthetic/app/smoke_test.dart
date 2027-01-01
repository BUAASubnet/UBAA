import 'dart:async';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_bindings/ubaa_bindings.dart' hide SpocSubmitAction;
import 'package:ubaa_flutter/main.dart';
import 'package:ubaa_test_support/delegating_bridge.dart';
import 'package:ubaa_test_support/privacy.dart';
import 'package:ubaa_test_support/recovery.dart' as fixtures;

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
      final account = accounts.activeAccount!;
      final cacheKey = await accounts.accountKey(account.id);
      final observer = _ObservedBridgeAdapter(directory.path);
      try {
        await tester.pumpWidget(
          UbaaFlutterApp(
            preferenceValues: acceptedPrivacyPreferences(),
            backend: observer,
            localAccountStore: accounts,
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
        expect(shell.host.user?.username, account.username);
        expect(shell.host.needsInteractionReason, isNotEmpty);
        expect(shell.host.connectionStatus, shell.host.needsInteractionReason);
        expect(find.byTooltip('完成登录'), findsOneWidget);

        final opened = BridgeClient.openAccount(
          configDir: directory.path,
          accountId: account.id,
          expectedIdentity: account.username,
          accountKey: cacheKey,
        );
        try {
          expect((await opened.$1.cacheUsage()).entryCount, 0);
        } finally {
          await opened.$1.dispose();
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
  @override
  Future<BridgeSessionClient> openEphemeral({
    required String configDir,
    dynamic appService,
  }) => open(configDir: configDir, appService: appService);
  @override
  Future<void> clearAccountData({
    required String configDir,
    required String accountId,
  }) async {
    throw UnsupportedError('测试不应清除账号');
  }

  @override
  Future<void> revokeNotificationStorage({
    required String configDir,
    required String accountId,
  }) => _inner.revokeNotificationStorage(
    configDir: directory,
    accountId: accountId,
  );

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
    required List<int> accountKey,
  }) {
    final opened = _inner.openAccount(
      configDir: directory,
      appService: appService,
      accountId: accountId,
      expectedIdentity: expectedIdentity,
      accountKey: accountKey,
    );
    return (
      client: _ObservedBridgeClient(opened.client, this),
      snapshot: opened.snapshot,
    );
  }
}

final class _ObservedBridgeClient extends DelegatingBridgeSessionClient {
  _ObservedBridgeClient(super.inner, this._observer);
  final _ObservedBridgeAdapter _observer;
  @override
  Stream<AppBridgeEvent> subscribeEvents() => inner.subscribeEvents().map((e) {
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
      return await inner.fetchCoreSlot(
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
}
