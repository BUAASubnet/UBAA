import 'dart:async';
import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_host/src/crash_handlers.dart';
import 'package:ubaa_platform/ubaa_platform.dart';
import 'package:ubaa_test_support/privacy.dart';
import 'package:ubaa_test_support/ubaa_test_support.dart';
import 'package:ubaa_ui/src/app/profile.dart';

import '../support/host_harness.dart';

void main() {
  testWidgets('未配置统计服务的生产接线保持关闭并说明不可用', (tester) async {
    await tester.pumpWidget(
      buildTestHost(
        backend: FakeBridgeAdapter(),
        localAccountStore: MemoryLocalAccountStore(
          initialAccount: const LocalAccount(
            id: 'fixture-user',
            username: 'fixture-user',
          ),
        ),
        preferenceValues: acceptedPrivacyPreferences(),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.settings_outlined));
    await tester.pumpAndSettle();
    final profile = tester.widget<ProfileView>(find.byType(ProfileView));
    expect(profile.appService, isNull);
  });

  test('框架与 root isolate 仍执行原处理，统计异常不重复进入错误链', () async {
    final dispatcher = PlatformDispatcher.instance;
    final originalFlutter = FlutterError.onError;
    final originalPlatform = dispatcher.onError;
    var flutterCalls = 0, platformCalls = 0;
    final seen = <Type>[];
    void priorFlutter(FlutterErrorDetails details) => flutterCalls++;
    bool priorPlatform(Object error, StackTrace stack) {
      platformCalls++;
      return true;
    }

    FlutterError.onError = priorFlutter;
    dispatcher.onError = priorPlatform;
    final handlers = DartCrashHandlers.install((error, _) async {
      seen.add(error.runtimeType);
      throw StateError('合成统计失败');
    });
    try {
      FlutterError.onError!(FlutterErrorDetails(exception: StateError('框架异常')));
      expect(
        dispatcher.onError!(ArgumentError('异步异常'), StackTrace.current),
        isTrue,
      );
      expect((flutterCalls, platformCalls), (1, 1));
      await Future<void>.delayed(Duration.zero);
      expect(seen, [StateError, ArgumentError]);
      expect((flutterCalls, platformCalls), (1, 1));
      handlers.dispose();
      expect(FlutterError.onError, priorFlutter);
      expect(dispatcher.onError, priorPlatform);
    } finally {
      FlutterError.onError = originalFlutter;
      dispatcher.onError = originalPlatform;
    }
  });
}
