import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_app/domain.dart';

import 'package:ubaa_test_support/privacy.dart';
import 'package:ubaa_test_support/recovery.dart' show pumpRecoveryUntil;
import 'package:ubaa_test_support/ubaa_test_support.dart';
import 'package:ubaa_app/ui.dart';

import '../support/host_harness.dart';

void main() {
  testWidgets('手动切换校区过滤入口，退出保留偏好且换号恢复各自选择', (tester) async {
    await tester.runAsync(() async {
      final values = acceptedPrivacyPreferences();
      final store = await savedAccounts();
      await tester.pumpWidget(
        buildTestHost(
          backend: FakeBridgeAdapter(
            bootstrapFactory: (_, username) => sampleBootstrapData(
              accountId: username,
              initialPrefs: username == 'other-fixture'
                  ? {'campus_preference': '"hangzhou"'}
                  : {},
            ),
          ),
          localAccountStore: store,
          preferenceValues: values,
          initialDestination: UiDestination.campus,
        ),
      );
      await _waitForCampus(tester, CampusPreference.auto);
      expect(find.text('研讨室预约'), findsOneWidget);

      final change = _controls(tester)!.onCampusPreferenceChanged!;
      await change(CampusPreference.hangzhou);
      await _waitForCampus(tester, CampusPreference.hangzhou);
      expect(find.text('研讨室预约'), findsNothing);
      await change(CampusPreference.beijing);
      await _waitForCampus(tester, CampusPreference.beijing);
      expect(find.text('研讨室预约'), findsOneWidget);
      await change(CampusPreference.auto);
      await _waitForCampus(tester, CampusPreference.auto);
      expect(await store.readValue('campus_preference'), isNull);
      expect(find.text('研讨室预约'), findsOneWidget);
      await change(CampusPreference.beijing);

      await _shell(tester).host.logout();
      await tester.pumpAndSettle();

      final login = tester.widget<UbaaLoginView>(find.byType(UbaaLoginView));
      login.onUsernameChanged('other-fixture');
      login.onPasswordChanged('fixture-password');
      login.onSubmit();
      await _waitForCampus(tester, CampusPreference.hangzhou);
      expect(find.text('研讨室预约'), findsNothing);
      await expectLater(
        change(CampusPreference.auto),
        throwsA(isA<BackendException>()),
      );
      await _shell(tester).host.logout();
      await store.activate('fixture-user', 'pw');
      expect(
        await store.readValue('campus_preference'),
        CampusPreference.beijing.wireName,
      );
      await tester.pumpWidget(const SizedBox());
    });
  });
}

Future<void> _waitForCampus(WidgetTester tester, CampusPreference preference) =>
    pumpRecoveryUntil(
      tester,
      () =>
          find.byType(UbaaMainShell).evaluate().isNotEmpty &&
          _controls(tester)?.onCampusPreferenceChanged != null &&
          _controls(tester)?.scope.campusPreference == preference,
    );

AccountScopeControls? _controls(WidgetTester tester) => tester
    .widgetList<AccountScopeScope>(find.byType(AccountScopeScope))
    .firstOrNull
    ?.controls;
UbaaMainShell _shell(WidgetTester tester) =>
    tester.widget<UbaaMainShell>(find.byType(UbaaMainShell));
