import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_platform/ubaa_platform.dart';
import 'package:ubaa_test_support/materials.dart';
import 'package:ubaa_test_support/privacy.dart';
import 'package:ubaa_test_support/recovery.dart'
    show MemoryMaterials, pumpRecoveryUntil;
import 'package:ubaa_test_support/ubaa_test_support.dart';
import 'package:ubaa_ui/ubaa_ui.dart';

import '../support/host_harness.dart';

void main() {
  testWidgets('启动迁移校区别名并恢复，清理当前账号时保留其他账号', (tester) async {
    await tester.runAsync(() async {
      final values = acceptedPrivacyPreferences();
      final store = _store(values);
      await store.write('fixture-school', CampusPreference.hangzhou);
      await store.write('other-fixture', CampusPreference.beijing);
      final materials = syntheticMaterials(MemoryMaterials(), tester: tester);
      await materials.probe();
      final accounts = MobileAccountStateStore(materials);
      final saved = await accounts.retain('fixture-user', retainSession: true);
      final dataId = saved.owner!.dataId;
      await tester.pumpWidget(
        buildTestHost(
          backend: _schoolBackend(),
          localAccountStore: accounts,
          preferenceValues: values,
          initialDestination: UiDestination.campus,
        ),
      );
      await _waitForCampus(tester, CampusPreference.hangzhou);
      expect(find.text('研讨室预约'), findsNothing);
      expect(await store.read(dataId), CampusPreference.hangzhou);
      expect(await store.read('fixture-user'), CampusPreference.auto);
      expect(await store.read('fixture-school'), CampusPreference.auto);

      await _shell(tester).session.onLogoutAndClearAccount();
      await tester.pumpAndSettle();
      expect(find.byType(UbaaLoginView), findsOneWidget);
      expect(await store.read(dataId), CampusPreference.auto);
      expect(await store.read('fixture-user'), CampusPreference.auto);
      expect(await store.read('fixture-school'), CampusPreference.auto);
      expect(await store.read('other-fixture'), CampusPreference.beijing);
      await tester.pumpWidget(const SizedBox());
    });
  });

  testWidgets('手动切换校区过滤入口，退出保留偏好且换号恢复各自选择', (tester) async {
    await tester.runAsync(() async {
      final values = acceptedPrivacyPreferences();
      final store = _store(values);
      await store.write('other-fixture', CampusPreference.hangzhou);
      await tester.pumpWidget(
        buildTestHost(
          backend: _schoolBackend(
            initialAccount: 'fixture-user',
            otherAccount: 'other-fixture',
          ),
          localAccountStore: MemoryLocalAccountStore(
            initialAccount: const LocalAccount(
              id: 'fixture-user',
              username: 'fixture-user',
            ),
          ),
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
      expect(await store.read('fixture-user'), CampusPreference.auto);
      expect(find.text('研讨室预约'), findsOneWidget);
      await change(CampusPreference.beijing);

      await _shell(tester).session.onLogout();
      await tester.pumpAndSettle();

      final login = tester.widget<UbaaLoginView>(find.byType(UbaaLoginView));
      login.onUsernameChanged('other-fixture');
      login.onPasswordChanged('fixture-password');
      login.onSubmit();
      await _waitForCampus(tester, CampusPreference.hangzhou);
      expect(find.text('研讨室预约'), findsNothing);
      await expectLater(change(CampusPreference.auto), throwsA(isA<UiError>()));
      expect(await store.read('fixture-user'), CampusPreference.beijing);
      expect(await store.read('other-fixture'), CampusPreference.hangzhou);
      await tester.pumpWidget(const SizedBox());
    });
  });

  testWidgets('旧地点偏好格式损坏时仍迁移并恢复校区偏好', (tester) async {
    await tester.runAsync(() async {
      final values = acceptedPrivacyPreferences();
      final store = _store(values);
      await store.write('fixture-school', CampusPreference.hangzhou);
      await AccountPreferences<String>(
        scope: 'synthetic',
        values: values,
        kind: 'places',
        decode: (value) => value as String,
        encode: (value) => value,
      ).write('fixture-school', '合成损坏记录');
      final materials = syntheticMaterials(MemoryMaterials(), tester: tester);
      await materials.probe();
      final accounts = MobileAccountStateStore(materials);
      final saved = await accounts.retain('fixture-user', retainSession: true);
      final dataId = saved.owner!.dataId;
      await tester.pumpWidget(
        buildTestHost(
          backend: _schoolBackend(),
          localAccountStore: accounts,
          preferenceValues: values,
          initialDestination: UiDestination.campus,
        ),
      );
      await pumpRecoveryUntil(
        tester,
        () =>
            find.byType(UbaaMainShell).evaluate().isNotEmpty &&
            _shell(tester).user?.schoolId == 'fixture-school',
      );
      await _shell(tester).home.onLoadRecentFeatures!();
      expect(await store.read(dataId), CampusPreference.hangzhou);
      expect(await store.read('fixture-user'), CampusPreference.auto);
      await _waitForCampus(tester, CampusPreference.hangzhou);
      expect(find.text('研讨室预约'), findsNothing);
      await tester.pumpWidget(const SizedBox());
    });
  });

  testWidgets('启动读取尚未完成时，用户选择优先', (tester) async {
    await tester.runAsync(() async {
      final values = _DelayedPreferences();
      final store = _store(values);
      await store.write('other-fixture', CampusPreference.hangzhou);
      final gate = Completer<void>();
      values.readGate = gate;
      final backend = _schoolBackend(initialAccount: 'other-fixture');
      await tester.pumpWidget(
        buildTestHost(
          backend: backend,
          localAccountStore: MemoryLocalAccountStore(
            initialAccount: const LocalAccount(
              id: 'other-fixture',
              username: 'other-fixture',
            ),
          ),
          preferenceValues: values,
        ),
      );
      await pumpRecoveryUntil(
        tester,
        () =>
            values.readGate == null &&
            _controls(tester)?.onCampusPreferenceChanged != null,
      );

      final change = _controls(tester)!.onCampusPreferenceChanged!;
      final selection = change(CampusPreference.beijing);
      gate.complete();
      await selection;
      await _waitForCampus(tester, CampusPreference.beijing);
      expect(await store.read('other-fixture'), CampusPreference.beijing);
      await tester.pumpWidget(const SizedBox());
    });
  });

  testWidgets('自动识别选择清除账号别名中的旧偏好', (tester) async {
    await tester.runAsync(() async {
      final values = acceptedPrivacyPreferences();
      final store = _store(values);
      await store.write('fixture-user', CampusPreference.beijing);
      await store.write('fixture-school', CampusPreference.hangzhou);
      final materials = syntheticMaterials(MemoryMaterials(), tester: tester);
      await materials.probe();
      final accounts = MobileAccountStateStore(materials);
      final saved = await accounts.retain('fixture-user', retainSession: true);
      final dataId = saved.owner!.dataId;
      await tester.pumpWidget(
        buildTestHost(
          backend: _schoolBackend(),
          localAccountStore: accounts,
          preferenceValues: values,
        ),
      );
      await _waitForCampus(tester, CampusPreference.beijing);
      await _controls(tester)!.onCampusPreferenceChanged!(
        CampusPreference.auto,
      );
      await pumpRecoveryUntil(
        tester,
        () =>
            _controls(tester)?.scope.campusPreference == CampusPreference.auto,
      );
      expect(await store.read('fixture-user'), CampusPreference.auto);
      expect(await store.read('fixture-school'), CampusPreference.auto);
      expect(await store.read(dataId), CampusPreference.auto);
      expect(_controls(tester)!.scope.campusPreference, CampusPreference.auto);
      await tester.pumpWidget(const SizedBox());
    });
  });
}

PreferencesCampusPreferenceStore _store(PreferenceValues values) =>
    PreferencesCampusPreferenceStore(scope: 'synthetic', values: values);

AccountScopeControls? _controls(WidgetTester tester) => tester
    .widgetList<AccountScopeScope>(find.byType(AccountScopeScope))
    .firstOrNull
    ?.controls;

UbaaMainShell _shell(WidgetTester tester) =>
    tester.widget<UbaaMainShell>(find.byType(UbaaMainShell));

Future<void> _waitForCampus(WidgetTester tester, CampusPreference preference) =>
    pumpRecoveryUntil(
      tester,
      () =>
          find.byType(UbaaMainShell).evaluate().isNotEmpty &&
          _controls(tester)?.onCampusPreferenceChanged != null &&
          _controls(tester)?.scope.campusPreference == preference,
    );

FakeBridgeAdapter _schoolBackend({
  String initialAccount = 'fixture-user',
  String otherAccount = 'other-fixture',
}) {
  BootstrapData bootstrapFor(String username, {String? schoolId}) {
    final base = sampleBootstrapData(accountId: username);
    final profile = UserSummary(username: username, schoolId: schoolId);
    return BootstrapData(
      todaySchedule: base.todaySchedule,
      weekSchedule: base.weekSchedule,
      homeTodos: base.homeTodos,
      maskedProfile: profile,
      displayProfile: profile,
      campusProfile: base.campusProfile,
      mutationSeq: base.mutationSeq,
      accountEpoch: base.accountEpoch,
      fetchedAt: base.fetchedAt,
    );
  }

  return FakeBridgeAdapter(
    openClientFactory: () => FakeBridgeSessionClient(accountId: initialAccount),
    accountClientFactory: (accountId, _) =>
        FakeBridgeSessionClient(accountId: accountId),
    bootstrapByAccount: {
      'fixture-user': bootstrapFor('fixture-user', schoolId: 'fixture-school'),
      otherAccount: bootstrapFor(otherAccount),
    },
  );
}

class _DelayedPreferences implements PreferenceValues {
  final _delegate = acceptedPrivacyPreferences();
  Completer<void>? readGate;

  @override
  Future<String?> read(String key) async {
    final value = await _delegate.read(key);
    if (key.startsWith('flutter.ubaa.preferences.v2.campus_preference.')) {
      final gate = readGate;
      readGate = null;
      await gate?.future;
    }
    return value;
  }

  @override
  Future<void> write(String key, String value) => _delegate.write(key, value);

  @override
  Future<void> remove(String key) => _delegate.remove(key);
}
