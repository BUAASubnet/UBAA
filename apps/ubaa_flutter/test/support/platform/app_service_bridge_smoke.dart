import 'dart:async';
import 'dart:io';

import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart'
    show ExternalLibrary;
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/app_service_host.dart';
import 'package:ubaa_bindings/ubaa_bindings.dart';

void main() {
  final directory = Platform.environment['UBAA_CONFIG_DIR'];
  const library = String.fromEnvironment('UBAA_APP_SERVICE_TEST_LIBRARY');
  const reopened = bool.fromEnvironment('UBAA_APP_SERVICE_TEST_REOPEN');
  test(reopened ? '基础模式重启后只重试删除' : '刷新门控和公告、上传并清理待重试数据', () async {
    if (directory == null || directory.isEmpty || library.isEmpty) {
      fail('请从 just app-service-e2e 执行本地联调');
    }
    await RustLib.init(externalLibrary: ExternalLibrary.open(library));
    Future<String> readVersion() async => '2.1.0-rc.1+15';
    final gui = (await openConfiguredAppService(
      configDirectory: directory,
      surface: BridgeAppServiceSurface.gui,
      release: false,
      readVersion: readVersion,
    ))!;
    final command = (await openConfiguredAppService(
      configDirectory: directory,
      surface: BridgeAppServiceSurface.command,
      release: false,
      readVersion: readVersion,
    ))!;
    try {
      if (reopened) {
        final reopenedState = await gui.state();
        expect(reopenedState.erasePending, isTrue);
        expect(reopenedState.telemetryEnabled, isFalse);
        expect(reopenedState.consent, BridgeAppServiceConsent.basic);
        expect(reopenedState.update, isNull);
        expect(reopenedState.announcements, isEmpty);
        expect((await command.state()).erasePending, isTrue);
        await Future.wait([
          gui.upload(force: true, budgetMillis: 2000),
          uploadConfiguredCommandAppService(
            resolveDirectory: () async => directory,
            budget: const Duration(seconds: 2),
            release: false,
            readVersion: readVersion,
          ),
        ]);
        expect((await gui.state()).erasePending, isFalse);
        expect((await command.state()).erasePending, isFalse);
        // 只恢复 SQLite 中的同意，读取上次启动配置，不触发控制器重新拉取。
        await gui.agree();
        final restored = await command.state();
        expect(restored.update?.gateActive, isTrue);
        expect(restored.announcements, isEmpty);
        return;
      }

      expect((await gui.state()).consent, BridgeAppServiceConsent.unasked);
      expect((await command.state()).consent, BridgeAppServiceConsent.unasked);
      final agreed = await gui.agree();
      expect(agreed.consent, BridgeAppServiceConsent.agreed);
      expect(agreed.telemetryEnabled, isTrue);
      expect((await command.state()).consent, BridgeAppServiceConsent.agreed);
      var guiState = await gui.refreshBootstrap(force: true);
      expect(
        await gui.enqueueCounter(
          event: BridgeTelemetryCounter.appStarted,
          feature: BridgeTelemetryFeature.app,
          route: BridgeTelemetryRoute.none,
          result: BridgeTelemetryResult.success,
        ),
        isTrue,
      );
      expect(
        await gui.enqueueCounter(
          event: BridgeTelemetryCounter.featureOpened,
          feature: BridgeTelemetryFeature.finance,
          route: BridgeTelemetryRoute.none,
          result: BridgeTelemetryResult.success,
        ),
        isTrue,
      );
      expect(
        await command.enqueueCounter(
          event: BridgeTelemetryCounter.writeCompleted,
          feature: BridgeTelemetryFeature.cloudPrint,
          route: BridgeTelemetryRoute.webvpn,
          result: BridgeTelemetryResult.failure,
        ),
        isTrue,
      );
      expect(
        await command.enqueueError(
          event: BridgeTelemetryError.writeFailed,
          feature: BridgeTelemetryFeature.cloudPrint,
          route: BridgeTelemetryRoute.webvpn,
          errorCode: 'business_rejected',
          errorKind: BridgeErrorKind.upstream,
          retryable: false,
          diagnosticJson:
              '{"source":"crates/ubaa_core/src/features/cloud_print/mod.rs:25",'
              '"stage":"response","reason":"business_rejected",'
              '"status":200,"upstream_code":16781313}',
        ),
        isTrue,
      );
      await gui.upload(force: true);
      guiState = await gui.state();
      if (guiState.update == null) {
        guiState = await gui.refreshBootstrap(force: true);
      }
      expect(guiState.update?.status, BridgeAppUpdateStatus.updateRequired);
      expect(guiState.update?.latestVersion, '2.2.0+17');
      expect(guiState.update?.gateActive, isTrue);
      final notice = guiState.announcements.single;
      expect(notice.level, BridgeAppAnnouncementLevel.popup);
      expect(notice.body, '合成公告正文');
      final commandState = await command.refreshBootstrap(force: true);
      expect(commandState.update?.status, BridgeAppUpdateStatus.updateRequired);
      expect(commandState.update?.gateActive, isTrue);
      expect(commandState.announcements.single.id, notice.id);
      // 隔离目录从未登录。即使门控失效，无本机会话的状态检查也不会访问学校。
      final schoolClient = await openConfiguredCommandClient(
        configDirectory: directory,
        release: false,
        readVersion: readVersion,
      );
      try {
        await expectLater(
          schoolClient.authStatus(),
          throwsA(
            isA<BridgeError>()
                .having(
                  (error) => error.code,
                  '错误码',
                  BridgeErrorCode.updateRequired,
                )
                .having((error) => error.retryable, '可重试', isFalse),
          ),
        );
      } finally {
        await schoolClient.dispose();
      }
      final afterRead = await gui.markAnnouncementRead(id: notice.id);
      expect(afterRead.announcements, isEmpty);
      expect((await command.state()).announcements, isEmpty);
      await gui.enqueueError(
        event: BridgeTelemetryError.crash,
        feature: BridgeTelemetryFeature.app,
        route: BridgeTelemetryRoute.none,
        errorCode: 'StateError',
        errorKind: BridgeErrorKind.internal,
        retryable: false,
        diagnosticJson: '{"error":"合成错误消息"}',
      );
      await gui.upload(force: true);
      expect(
        (await gui.setTelemetry(enabled: false)).telemetryEnabled,
        isFalse,
      );
      expect((await command.state()).telemetryEnabled, isFalse);
      expect(
        await command.enqueueCounter(
          event: BridgeTelemetryCounter.featureLoaded,
          feature: BridgeTelemetryFeature.schedule,
          route: BridgeTelemetryRoute.none,
          result: BridgeTelemetryResult.success,
        ),
        isFalse,
      );
      expect((await command.upload(force: false)).batchesSent, 0);
      expect((await gui.setTelemetry(enabled: true)).telemetryEnabled, isTrue);
      await gui.upload(force: true);
      await gui.setTelemetry(enabled: false);
      expect((await gui.enterBasic()).consent, BridgeAppServiceConsent.basic);
      expect(await gui.erase(), BridgeAppServiceEraseOutcome.pending);
      expect((await gui.state()).erasePending, isTrue);
    } finally {
      gui.dispose();
      command.dispose();
    }
  });
}
