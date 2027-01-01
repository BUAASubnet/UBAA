import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/app_service_host.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/host.dart';
import 'package:ubaa_app/platform.dart';
import 'package:ubaa_app/src/host/coordinators/app_service_sync.dart';
import 'package:ubaa_test_support/ubaa_test_support.dart';
import 'package:ubaa_app/ui.dart';

import '../support/host_harness.dart';

void main() {
  testWidgets('系统明暗切换与后端等待沿用相同启动页主题', (tester) async {
    final dispatcher = tester.binding.platformDispatcher;
    addTearDown(dispatcher.clearPlatformBrightnessTestValue);
    final gate = Completer<FakeBridgeAdapter>();
    for (final brightness in Brightness.values) {
      dispatcher.platformBrightnessTestValue = brightness;
      await tester.pumpWidget(const UbaaBootSplash());
      await tester.pumpAndSettle();
      final boot = Theme.of(tester.element(find.byType(UbaaSplashView)));
      expect(boot.brightness, brightness);
      await tester.pumpWidget(buildTestHost(backendFactory: () => gate.future));
      await tester.pumpAndSettle();
      final host = Theme.of(tester.element(find.byType(UbaaSplashView)));
      expect(host.brightness, brightness);
      expect(host.colorScheme.surface, boot.colorScheme.surface);
      expect(
        tester
            .widget<MaterialApp>(find.byType(MaterialApp))
            .debugShowCheckedModeBanner,
        isFalse,
      );
    }
    await tester.pumpWidget(const SizedBox.shrink());
    gate.complete(FakeBridgeAdapter());
    await tester.pump();
  });

  testWidgets('打开后端期间可以绘制且销毁后忽略迟到实例', (tester) async {
    final gate = Completer<FakeBridgeAdapter>();
    var openCalls = 0;
    await tester.pumpWidget(buildTestHost(backendFactory: () => gate.future));
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.byType(UbaaSplashView), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    final lateBackend = FakeBridgeAdapter(
      openClientFactory: () {
        openCalls++;
        return FakeBridgeSessionClient();
      },
    );
    gate.complete(lateBackend);
    await tester.pump();
    expect(openCalls, 0);
  });

  for (final failure in InitializationFailure.values) {
    testWidgets('初始化分类 ${failure.name} 安全展示并可重新打开', (tester) async {
      var attempts = 0;
      var openedGood = 0;
      final goodClient = FakeBridgeSessionClient();
      final goodBackend = FakeBridgeAdapter(
        openClientFactory: () {
          openedGood++;
          return goodClient;
        },
      );
      await tester.pumpWidget(
        buildTestHost(
          backendFactory: () async {
            attempts++;
            if (attempts == 1) {
              throw InitializationException(failure);
            }
            return goodBackend;
          },
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('重新打开'), findsOneWidget);
      expect(find.textContaining('诊断编号：UBAA-'), findsOneWidget);
      await tester.tap(find.text('重新打开'));
      await tester.pumpAndSettle();
      expect(attempts, 2);
      expect(openedGood, 1);
      expect(find.text('重新打开'), findsNothing);
      expect(find.byType(UbaaLoginView), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets('工厂失败后显示脱敏故障与重新打开入口', (tester) async {
    await tester.pumpWidget(
      buildTestHost(
        backendFactory: () => throw StateError('/private/secret=fixture'),
      ),
    );
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(find.text('重新打开'), findsOneWidget);
    expect(find.textContaining('/private'), findsNothing);
    expect(find.byType(CircularProgressIndicator), findsNothing);
  });

  testWidgets('D-06: 重新创建 HostAppServiceSync 前释放旧周期定时器，30 分钟只触发一次', (
    tester,
  ) async {
    final uploads = <int>[];
    HostAppServiceSync createSync(int id) => HostAppServiceSync(
      preferences: MemoryPreferenceValues(),
      navigatorKey: GlobalKey<NavigatorState>(),
      isDisposed: () => false,
      isBackgrounded: () => false,
      onChanged: () {},
      appService: _CountingAppService(() => uploads.add(id)),
    );

    final first = createSync(1)..startPeriodic();
    // 模拟启动重试替换：必须先 dispose 旧实例再启动新实例。
    first.dispose();
    final second = createSync(2)..startPeriodic();
    addTearDown(second.dispose);

    await tester.pump(const Duration(minutes: 30));
    expect(uploads, [2]);
  });
}

final class _CountingAppService implements AppBootstrapBackend {
  _CountingAppService(this._onUpload);
  final VoidCallback _onUpload;

  @override
  Future<AppServiceEraseOutcome> uploadAppService({required bool force}) async {
    _onUpload();
    return AppServiceEraseOutcome.unavailable;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}
