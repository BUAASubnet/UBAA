import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_platform/ubaa_platform.dart';
import 'package:ubaa_test_support/demo_backend.dart';
import 'package:ubaa_test_support/materials.dart';
import 'package:ubaa_test_support/privacy.dart';
import 'package:ubaa_test_support/recovery.dart'
    show MemoryMaterials, pumpRecoveryUntil;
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
      final accounts = SecureLocalAccountStore(materials);
      await accounts.retain('fixture-user', retainSession: true);
      await tester.pumpWidget(
        buildTestHost(
          backend: _Backend(),
          localAccountStore: accounts,
          preferenceValues: values,
          initialDestination: UiDestination.campus,
        ),
      );
      await _waitForCampus(tester, CampusPreference.hangzhou);
      expect(find.text('研讨室预约'), findsNothing);
      expect(await store.read('fixture-user'), CampusPreference.hangzhou);
      expect(await store.read('fixture-school'), CampusPreference.auto);

      await _shell(tester).session.onLogoutAndClearAccount();
      await tester.pumpAndSettle();
      expect(find.byType(UbaaLoginView), findsOneWidget);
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
          backend: _Backend(),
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
      expect(await store.read('fixture-school'), CampusPreference.auto);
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
      expect(await store.read('fixture-school'), CampusPreference.beijing);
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
      final accounts = SecureLocalAccountStore(materials);
      await accounts.retain('fixture-user', retainSession: true);
      await tester.pumpWidget(
        buildTestHost(
          backend: _Backend(),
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
      expect(await store.read('fixture-user'), CampusPreference.hangzhou);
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
      final backend = _Backend(username: 'other-fixture');
      await tester.pumpWidget(
        buildTestHost(backend: backend, preferenceValues: values),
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
      expect(backend.appliedPreferences, [CampusPreference.beijing]);
      expect(await store.read('other-fixture'), CampusPreference.beijing);
      await tester.pumpWidget(const SizedBox());
    });
  });

  testWidgets('自动识别选择清除晚到账号别名中的旧偏好', (tester) async {
    await tester.runAsync(() async {
      final values = acceptedPrivacyPreferences();
      final store = _store(values);
      await store.write('fixture-user', CampusPreference.beijing);
      await store.write('fixture-school', CampusPreference.hangzhou);
      final materials = syntheticMaterials(MemoryMaterials(), tester: tester);
      await materials.probe();
      final accounts = SecureLocalAccountStore(materials);
      await accounts.retain('fixture-user', retainSession: true);
      final profile = Completer<UserSummary?>();
      await tester.pumpWidget(
        buildTestHost(
          backend: _Backend(profile: profile.future),
          localAccountStore: accounts,
          preferenceValues: values,
        ),
      );
      await _waitForCampus(tester, CampusPreference.beijing);
      await _controls(tester)!.onCampusPreferenceChanged!(
        CampusPreference.auto,
      );
      profile.complete(
        const UserSummary(username: 'fixture-user', schoolId: 'fixture-school'),
      );
      await pumpRecoveryUntil(
        tester,
        () => _shell(tester).user?.schoolId == 'fixture-school',
      );
      expect(await store.read('fixture-user'), CampusPreference.auto);
      expect(await store.read('fixture-school'), CampusPreference.auto);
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

class _Backend extends DemoBackend implements AccountScopeBackend {
  _Backend({String username = 'fixture-user', this.profile})
    : _username = username,
      super(loginDelay: Duration.zero);

  String? _username;
  final Future<UserSummary?>? profile;
  AccountScope _scope = AccountScope.initial;
  final appliedPreferences = <CampusPreference>[];

  @override
  Future<AuthStatus> authStatus() async =>
      _username == null ? AuthStatus.signedOut : AuthStatus.signedIn;

  @override
  Future<UserSummary?> userInfo() async {
    if (profile case final pending?) return pending;
    return switch (_username) {
      null => null,
      'fixture-user' => const UserSummary(
        username: 'fixture-user',
        schoolId: 'fixture-school',
      ),
      final username => UserSummary(username: username),
    };
  }

  @override
  Future<void> login(LoginInput input) async {
    _username = input.username;
    _scope = AccountScope.initial;
  }

  @override
  Future<void> logout() async {
    _username = null;
    _scope = AccountScope.initial;
  }

  @override
  Future<FeatureResult> loadFeature(FeatureId feature) async =>
      const FeatureResult.empty();

  @override
  Future<AccountScope> accountScope() async => _scope;

  @override
  Future<AccountScope> setCampusPreference(CampusPreference preference) async {
    appliedPreferences.add(preference);
    return _scope = _scope.copyWith(campusPreference: preference);
  }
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
