import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_platform/ubaa_platform.dart';
import 'package:ubaa_test_support/recovery.dart';
import 'package:ubaa_test_support/ubaa_test_support.dart';
import 'package:ubaa_ui/ubaa_ui.dart';

import '../support/host_harness.dart';

void main() {
  testWidgets('地点偏好挂起时首页已显示并开始恢复', (tester) async {
    final accounts = await widgetAccounts(tester);
    final refreshPause = AsyncPause();
    final client = FakeBridgeSessionClient()
      ..savedSession = true
      ..corePauseFor = (_) => refreshPause;
    final backend = FakeBridgeAdapter(
      openClientFactory: () => client,
      accountClientFactory: (_, _) => client,
    );
    final preferences = _Preferences();
    await tester.pumpWidget(
      buildTestHost(
        backend: backend,
        localAccountStore: accounts,
        preferenceValues: preferences,
      ),
    );
    await accounts.settle(tester);
    await tester.pump();
    expect(find.byType(UbaaMainShell), findsOneWidget);
    expect(preferences.readStarted, isTrue);
    await refreshPause.reached;
    expect(client.fetchedCoreSlots, isNotEmpty);
    refreshPause.release();
    await tester.pumpAndSettle();
    expect(find.byType(UbaaMainShell), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });
}

class _Preferences implements PreferenceValues {
  final _inner = acceptedPrivacyPreferences();
  final gate = Completer<void>();
  bool readStarted = false;

  @override
  Future<String?> read(String key) async {
    if (key.contains('places')) {
      readStarted = true;
      await gate.future;
    }
    return _inner.read(key);
  }

  @override
  Future<void> write(String key, String value) => _inner.write(key, value);

  @override
  Future<void> remove(String key) => _inner.remove(key);
}
