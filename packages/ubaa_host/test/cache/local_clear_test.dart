import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_bindings/ubaa_bindings.dart' show BridgeSharedAccount;
import 'package:ubaa_host/src/local_data.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_platform/ubaa_platform.dart';
import 'package:ubaa_test_support/materials.dart';
import 'package:ubaa_test_support/privacy.dart';
import 'package:ubaa_test_support/recovery.dart' as support;
import 'package:ubaa_test_support/ubaa_test_support.dart';
import 'package:ubaa_ui/ubaa_ui.dart';

import '../support/host_harness.dart';

const _settings = YgdkReminderSettings(
  enabled: false,
  weekDoneKey: 'synthetic-week',
  termDoneKey: 'synthetic-term',
);

void main() {
  late FakeBridgeSessionClient client;
  late FakeBridgeAdapter backend;
  late _Materials materials;
  late _Grades grades;
  late _Reminders reminders;
  late _Vault vault;
  late MemoryRecentFeatureStore recents;
  late MemoryCgyyReservationDefaultsStore defaults;
  late SecureLocalAccountStore accounts;
  late PreferenceValues preferences;

  BootstrapData fixtureBootstrap() {
    final base = sampleBootstrapData(accountId: 'fixture-user');
    return BootstrapData(
      todaySchedule: base.todaySchedule,
      weekSchedule: base.weekSchedule,
      homeTodos: base.homeTodos,
      maskedProfile: const UserSummary(
        username: 'fixture-user',
        schoolId: 'fixture-school',
      ),
      displayProfile: const UserSummary(
        username: 'fixture-user',
        schoolId: 'fixture-school',
      ),
      campusProfile: base.campusProfile,
      mutationSeq: base.mutationSeq,
      accountEpoch: base.accountEpoch,
      fetchedAt: base.fetchedAt,
    );
  }

  Future<UbaaMainShell> mount(WidgetTester tester) async {
    materials = _Materials();
    final secure = syntheticMaterials(materials, tester: tester);
    await secure.probe();
    accounts = SecureLocalAccountStore(secure);
    await accounts.retain('fixture-user', retainSession: true);
    preferences = acceptedPrivacyPreferences();
    client = FakeBridgeSessionClient(accountId: 'fixture-user')
      ..savedSession = true
      ..activateSnapshot = fixtureBootstrap();
    backend = FakeBridgeAdapter(
      openClientFactory: () => client.disposeCalls == 0
          ? client
          : (FakeBridgeSessionClient(accountId: 'fixture-user')
              ..activateSnapshot = fixtureBootstrap()),
      accountClientFactory: (_, _) => client.disposeCalls == 0
          ? client
          : (FakeBridgeSessionClient(accountId: 'fixture-user')
              ..activateSnapshot = fixtureBootstrap()),
      bootstrapByAccount: {'fixture-user': fixtureBootstrap()},
    );
    grades = _Grades();
    reminders = _Reminders();
    vault = _Vault();
    recents = MemoryRecentFeatureStore();
    defaults = MemoryCgyyReservationDefaultsStore();
    for (final key in ['fixture-user', 'fixture-school', 'other']) {
      await defaults.write(key, const CgyyReservationDefaults(theme: '合成主题'));
      await reminders.write(key, _settings);
      await recents.write(key, [FeatureId.exam]);
    }
    await tester.pumpWidget(
      buildTestHost(
        backend: backend,
        localAccountStore: accounts,
        preferenceValues: preferences,
        credentialVault: vault,
        gradeScoreStore: grades,
        reminderStore: reminders,
        recentFeatureStore: recents,
        cgyyDefaultsStore: defaults,
      ),
    );
    await support.pumpRecoveryUntil(
      tester,
      () =>
          find.byType(UbaaMainShell).evaluate().isNotEmpty &&
          tester
                  .widget<UbaaMainShell>(find.byType(UbaaMainShell))
                  .user
                  ?.schoolId ==
              'fixture-school',
    );
    return tester.widget<UbaaMainShell>(find.byType(UbaaMainShell));
  }

  testWidgets('清除当前已核实账号各别名的提醒和基线，保留其他账号', (tester) async {
    await tester.runAsync(() async {
      final shell = await mount(tester);
      await shell.session.onLogoutAndClearAccount();
      expect(grades.cleared, containsAll(['fixture-user', 'fixture-school']));
      for (final key in ['fixture-user', 'fixture-school']) {
        final saved = await reminders.read(key);
        expect(await recents.read(key), isEmpty);
        expect(await defaults.read(key), isNull);
        expect(saved.enabled, isTrue);
        expect(saved.weekDoneKey, isNull);
        expect(saved.termDoneKey, isNull);
      }
      expect((await reminders.read('other')).weekDoneKey, 'synthetic-week');
      expect(await recents.read('other'), [FeatureId.exam]);
      expect((await defaults.read('other'))?.theme, '合成主题');
      expect(grades.cleared, isNot(contains('other')));
      final retained = await accounts.read();
      expect(retained?.account?.username, 'fixture-user');
      expect(retained?.canRestore ?? false, isFalse);
      await tester.pumpWidget(const SizedBox());
    });
  });

  testWidgets('基线清理失败仍尝试提醒清理，错误传回调用方', (tester) async {
    await tester.runAsync(() async {
      final shell = await mount(tester);
      grades.fail = true;
      await expectLater(
        shell.session.onLogoutAndClearAccount(),
        throwsA(isA<UiError>()),
      );
      expect((await reminders.read('fixture-school')).enabled, isTrue);
      expect((await reminders.read('fixture-user')).enabled, isTrue);
      expect(vault.clears, 1);
      await tester.pumpWidget(const SizedBox());
    });
  });

  testWidgets('提醒清理失败不能完成，其他本机清理仍执行', (tester) async {
    await tester.runAsync(() async {
      final shell = await mount(tester);
      reminders.failClear = true;
      await expectLater(
        shell.session.onLogoutAndClearAccount(),
        throwsA(isA<UiError>()),
      );
      expect(grades.cleared, containsAll(['fixture-user', 'fixture-school']));
      expect(client.logoutCalls, 1);
      expect(vault.clears, 1);
      await tester.pumpWidget(const SizedBox());
    });
  });

  for (final failure in ['index', 'credential', 'key']) {
    testWidgets('$failure清理失败时不阻塞退出并继续清理本地偏好', (tester) async {
      await tester.runAsync(() async {
        final shell = await mount(tester);
        materials.failWrite = failure == 'index';
        materials.failDelete = failure == 'key';
        vault.fail = failure == 'credential';
        await expectLater(
          shell.session.onLogoutAndClearAccount(),
          throwsA(
            isA<UiError>().having(
              (error) => error.message,
              '消息',
              '部分本机数据未清除，请重试',
            ),
          ),
        );
        expect((await reminders.read('fixture-school')).enabled, isTrue);
        expect(grades.cleared, contains('fixture-user'));
        expect(vault.clears, failure == 'index' ? 0 : 1);
        await tester.pumpAndSettle();
        expect(find.byType(UbaaLoginView), findsOneWidget);
        await tester.pumpWidget(const SizedBox());
      });
    });
  }

  test('核心退出失败仍清理七个偏好库并撤销小组件', () async {
    const account = LocalAccount(id: 'fixture-id', username: 'fixture-user');
    final accounts = MemoryLocalAccountStore(initialAccount: account);
    final client = _FailingLogoutClient();
    final session = AppSession(
      configDir: '/tmp/ubaa-host-cleanup',
      localAccountStore: accounts,
      bridge: FakeBridgeAdapter(accountClientFactory: (_, _) => client),
    );
    addTearDown(session.dispose);
    await session.bootstrap(triggerStartupRevalidation: false);
    final bykc = MemoryBykcCourseFilterStore();
    final campus = MemoryCampusPreferenceStore();
    final places = PlacePreferenceStore.memory(allowedKeys: {'fixture-key'});
    final grades = _Grades();
    final reminders = _Reminders();
    final recents = MemoryRecentFeatureStore();
    final defaults = MemoryCgyyReservationDefaultsStore();
    const username = 'fixture-user';
    await bykc.write(username, const BykcCourseFilters.defaults());
    await campus.write(username, CampusPreference.hangzhou);
    await places.write(username, {'fixture-key': 'fixture-place'});
    await reminders.write(username, _settings);
    await recents.write(username, [FeatureId.exam]);
    await defaults.write(
      username,
      const CgyyReservationDefaults(theme: '合成主题'),
    );
    var revoked = false;
    final local = HostLocalData(
      session: () => session,
      stores: HostLocalDataStores(
        campusPreferenceStore: campus,
        placeStore: places,
        recentFeatureStore: recents,
        bykcFilterStore: bykc,
        reminderStore: reminders,
        cgyyDefaultsStore: defaults,
        gradeScoreStore: grades,
      ),
      isMounted: () => true,
      restorePlaces: (_) async {},
      preferencesChanged: () {},
      revokeScheduleWidgets: () async => revoked = true,
    );
    await expectLater(
      local.logoutAndClearLocalData(
        LocalDataOwnerScope(accountKey: username, isCurrent: () => true),
      ),
      throwsA(
        isA<UiError>().having((error) => error.message, '消息', '部分本机数据未清除，请重试'),
      ),
    );
    expect(grades.cleared, [username]);
    expect((await reminders.read(username)).weekDoneKey, isNull);
    expect(await recents.read(username), isEmpty);
    expect(await defaults.read(username), isNull);
    expect(await campus.read(username), CampusPreference.auto);
    expect(await bykc.read(username), isNull);
    expect(await places.read(username), isEmpty);
    expect(revoked, isTrue);
    expect(session.phase.value, AppPhase.login);
  });

  testWidgets('普通退出保留提醒，但旧保存和清除回调均失效', (tester) async {
    await tester.runAsync(() async {
      final shell = await mount(tester);
      await shell.session.onLogout();
      expect((await reminders.read('fixture-school')).enabled, isFalse);
      await expectLater(
        shell.details.ygdkAccess.saveReminder!(const YgdkReminderSettings()),
        throwsA(isA<BackendException>()),
      );
      await expectLater(
        shell.session.onLogoutAndClearAccount(),
        throwsA(isA<BackendException>()),
      );
      expect((await reminders.read('fixture-school')).enabled, isFalse);
      expect(grades.cleared, isEmpty);
      await tester.pumpWidget(const SizedBox());
    });
  });

  testWidgets('提醒读取在退出后返回时不交付旧值', (tester) async {
    await tester.runAsync(() async {
      final shell = await mount(tester);
      reminders.readGate = Completer<void>();
      final reading = shell.details.ygdkAccess.loadReminder!();
      final rejected = expectLater(reading, throwsA(isA<BackendException>()));
      await shell.session.onLogoutAndClearAccount();
      reminders.readGate!.complete();
      await rejected;
      await tester.pumpWidget(const SizedBox());
    });
  });

  testWidgets('登出清理后旧作用域回调全部失效，重登正常恢复', (tester) async {
    await tester.runAsync(() async {
      final shell = await mount(tester);
      grades.gate = Completer<void>();
      final clearing = shell.session.onLogoutAndClearAccount();
      await support.pumpRecoveryUntil(
        tester,
        () => find.byType(UbaaLoginView).evaluate().isNotEmpty,
      );
      grades.gate!.complete();
      await clearing;
      await tester.pumpAndSettle();
      final next = tester.widget<UbaaLoginView>(find.byType(UbaaLoginView));
      next.onUsernameChanged('fixture-user');
      next.onPasswordChanged('synthetic');
      next.onSubmit();
      await support.pumpRecoveryUntil(
        tester,
        () => find.byType(UbaaMainShell).evaluate().isNotEmpty,
      );
      expect(find.byType(UbaaMainShell), findsOneWidget);
      await expectLater(
        shell.session.onLogout(),
        throwsA(isA<BackendException>()),
      );
      await expectLater(
        shell.home.onSaveRecentFeatures!([FeatureId.spoc]),
        throwsA(isA<BackendException>()),
      );
      await expectLater(
        shell.details.ygdkAccess.saveReminder!(_settings),
        throwsA(isA<BackendException>()),
      );
      await expectLater(
        shell.session.onLogoutAndClearAccount(),
        throwsA(isA<BackendException>()),
      );
      expect(client.logoutCalls, 1);
      await tester.pumpWidget(const SizedBox());
    });
  });
}

class _Materials extends support.MemoryMaterials {
  bool failWrite = false, failDelete = false;
  @override
  Future<void> write(String key, String value) async {
    if (failWrite) throw const SecureMaterialException();
    await super.write(key, value);
  }

  @override
  Future<void> delete(String key) async {
    if (failDelete) throw const SecureMaterialException();
    await super.delete(key);
  }
}

class _Vault extends MemoryCredentialVault {
  bool fail = false;
  int clears = 0;
  @override
  Future<void> clear() async {
    clears++;
    if (fail) throw StateError('合成凭据清理失败');
    await super.clear();
  }
}

class _Grades implements GradeScoreStore {
  final cleared = <String>[];
  bool fail = false;
  Completer<void>? gate;
  @override
  Future<GradeScoreBaseline?> update(
    String account,
    ConnectionMode route,
    GradeScoreBaseline latest,
  ) async => null;
  @override
  Future<void> clearAccount(String account) async {
    cleared.add(account);
    await gate?.future;
    if (fail) throw StateError('合成基线清理失败');
  }
}

class _Reminders implements YgdkReminderStore {
  final store = MemoryYgdkReminderStore();
  bool failClear = false;
  Completer<void>? readGate;
  @override
  Future<YgdkReminderSettings> read(String key) async {
    final value = await store.read(key);
    await readGate?.future;
    return value;
  }

  @override
  Future<void> write(String key, YgdkReminderSettings value) =>
      store.write(key, value);
  @override
  Future<void> clear(String key) async {
    if (failClear) throw StateError('合成提醒清理失败');
    await store.clear(key);
  }
}

class _FailingLogoutClient extends FakeBridgeSessionClient {
  @override
  Future<void> logout({BridgeSharedAccount? sharedScope}) async {
    throw StateError('合成核心清理错误');
  }
}
