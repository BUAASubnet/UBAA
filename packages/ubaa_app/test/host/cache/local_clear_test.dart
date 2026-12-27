import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_app/src/host/local_data.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/platform.dart';
import 'package:ubaa_test_support/materials.dart';
import 'package:ubaa_test_support/privacy.dart';
import 'package:ubaa_test_support/recovery.dart' as support;
import 'package:ubaa_test_support/ubaa_test_support.dart';
import 'package:ubaa_app/ui.dart';

import '../support/host_harness.dart';

const _settings = YgdkReminderSettings(
  enabled: false,
  weekDoneKey: 'synthetic-week',
  termDoneKey: 'synthetic-term',
);

void main() {
  test('启动时普通退出保留偏好，外部清除后只移除原数据集的偏好和小组件', () async {
    final materials = syntheticMaterials(_Materials());
    await materials.probe();
    final store = LocalAccountStateStore(materials);
    final saved = await store.retain('fixture-user', retainSession: true);
    final dataId = saved.owner!.id;
    final receipt = AccountPreferences<String>(
      scope: 'synthetic',
      kind: 'account_owner',
      values: MemoryPreferenceValues(),
      decode: (value) => value as String,
      encode: (value) => value,
    );
    final recent = MemoryRecentFeatureStore();
    await recent.write(dataId, [FeatureId.exam]);
    await recent.write('other', [FeatureId.exam]);
    var revoked = 0;
    HostLocalDataStores open() => HostLocalDataStores(
      receipt: receipt,
      gateway: _Widgets(() => revoked++),
      campusPreferenceStore: MemoryCampusPreferenceStore(),
      placeStore: memoryPlacePreferenceStore(allowedKeys: {}),
      recentFeatureStore: recent,
      bykcFilterStore: MemoryBykcCourseFilterStore(),
      reminderStore: _Reminders(),
      cgyyDefaultsStore: MemoryCgyyReservationDefaultsStore(),
      gradeScoreStore: _Grades(),
    );
    await receipt.write('current', dataId);
    await store.signOut();
    await open().reconcilePreferences(store);
    expect(await recent.read(dataId), [FeatureId.exam]);
    expect(revoked, 0);
    await store.removeAccount(dataId);
    await open().reconcilePreferences(store);
    expect(await recent.read(dataId), isEmpty);
    expect(await recent.read('other'), [FeatureId.exam]);
    expect(revoked, 1);
    expect(await receipt.read('current'), isNull);
  });

  late _LogoutClient client;
  late FakeBridgeAdapter backend;
  late _Materials materials;
  late _Grades grades;
  late _Reminders reminders;
  late _Vault vault;
  late MemoryRecentFeatureStore recents;
  late MemoryCgyyReservationDefaultsStore defaults;
  late LocalAccountStateStore accounts;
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
    accounts = LocalAccountStateStore(secure);
    await accounts.retain('fixture-user', retainSession: true);
    preferences = acceptedPrivacyPreferences();
    client = _LogoutClient(accountId: 'fixture-user')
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
                  .host
                  .user
                  ?.schoolId ==
              'fixture-school',
    );
    return tester.widget<UbaaMainShell>(find.byType(UbaaMainShell));
  }

  for (final stage in ['撤销前切号', '撤销后同号重登', '客户端释放时同号重登', '退出失败后同号重登']) {
    testWidgets('$stage：退出事务不清理新登录偏好', (tester) async {
      await tester.runAsync(() async {
        final shell = await mount(tester);
        final cli = LocalAccountStateStore(accounts.materials);
        late LocalAccountState newer;
        Future<void> login() async {
          if (stage == '撤销前切号')
            await cli.removeAccount((await cli.read())!.owner!.id);
          newer = await cli.retain(
            stage == '撤销前切号' ? 'other' : 'fixture-user',
            retainSession: true,
          );
          await defaults.write(
            'fixture-user',
            const CgyyReservationDefaults(theme: '合成主题'),
          );
          await reminders.write('fixture-school', _settings);
          await recents.write('fixture-user', [FeatureId.exam]);
        }

        if (stage == '撤销前切号') {
          await login();
        } else if (stage == '撤销后同号重登') {
          client.duringLogout = login;
        } else {
          if (stage == '退出失败后同号重登') {
            client.duringLogout = () async => throw StateError('合成核心退出失败');
          }
          client.duringDispose = login;
        }
        final closing = shell.host.logoutAndClearAccount();
        if (client.duringDispose != null) {
          if (stage == '退出失败后同号重登') {
            await expectLater(
              closing,
              throwsA(
                isA<UiError>().having(
                  (error) => error.code,
                  '错误码',
                  UbaaErrorCode.internalError,
                ),
              ),
            );
          } else {
            await closing;
          }
          expect(grades.cleared, contains('fixture-user'));
        } else {
          await expectLater(
            closing,
            throwsA(
              isA<UiError>()
                  .having((e) => e.code, '错误码', UbaaErrorCode.operationConflict)
                  .having((e) => e.message, '提示', contains('清除未完成'))
                  .having((e) => e.message, '操作', contains('重新核实')),
            ),
          );
          expect(grades.cleared, isEmpty);
        }
        expect(
          (await reminders.read('fixture-school')).weekDoneKey,
          'synthetic-week',
        );
        expect(await recents.read('fixture-user'), [FeatureId.exam]);
        expect((await defaults.read('fixture-user'))?.theme, '合成主题');
        expect((await accounts.read())?.generation, newer.generation);
        expect((await accounts.read())?.canRestore, isTrue);
        expect(client.logoutCalls, stage == '撤销前切号' ? 0 : 1);
        expect(vault.clears, client.duringDispose == null ? 0 : 1);
        await tester.pumpAndSettle();
        expect(find.byType(UbaaLoginView), findsOneWidget);
        await tester.pumpWidget(const SizedBox());
      });
    });
  }

  testWidgets('退出清除确认框打开后同号重登，登录页仍显示核实提示', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(599, 1000);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.runAsync(() async {
      await mount(tester);
      await tester.tap(find.byKey(const ValueKey('tab-我的')));
      await tester.pumpAndSettle();
      for (final target in [
        find.byKey(const ValueKey('me-settings')),
        find.text('退出并清除本机数据'),
      ]) {
        await tester.scrollUntilVisible(
          target,
          250,
          scrollable: find.byType(Scrollable).last,
        );
        await tester.pumpAndSettle();
        await tester.tap(target);
        await tester.pumpAndSettle();
      }
      await LocalAccountStateStore(
        accounts.materials,
      ).retain('fixture-user', retainSession: true);
      await tester.tap(find.text('退出并清除'));
      await support.pumpRecoveryUntil(
        tester,
        () => find.byType(UbaaLoginView).evaluate().isNotEmpty,
      );
      expect(find.textContaining('重新核实'), findsOneWidget);
      expect(grades.cleared, isEmpty);
      expect(client.logoutCalls, 0);
      await tester.pumpWidget(const SizedBox());
    });
  });

  testWidgets('账号索引无法核实，旧界面不按别名清理本机偏好', (tester) async {
    await tester.runAsync(() async {
      final shell = await mount(tester);
      await LocalAccountStateStore(
        accounts.materials,
      ).retain('fixture-user', retainSession: true);
      materials.failRead = true;
      await expectLater(
        shell.host.logoutAndClearAccount(),
        throwsA(isA<UiError>()),
      );
      materials.failRead = false;
      expect(grades.cleared, isEmpty);
      expect(
        (await reminders.read('fixture-school')).weekDoneKey,
        'synthetic-week',
      );
      expect(vault.clears, 0);
      expect(client.logoutCalls, 0);
      await tester.pumpWidget(const SizedBox());
    });
  });

  testWidgets('清除当前已核实账号各别名的提醒和基线，保留其他账号', (tester) async {
    await tester.runAsync(() async {
      final shell = await mount(tester);
      await shell.host.logoutAndClearAccount();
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
      expect(retained?.owner, isNull);
      expect(retained?.canRestore ?? false, isFalse);
      await tester.pumpWidget(const SizedBox());
    });
  });

  testWidgets('基线清理失败仍尝试提醒清理，错误传回调用方', (tester) async {
    await tester.runAsync(() async {
      final shell = await mount(tester);
      grades.fail = true;
      await expectLater(
        shell.host.logoutAndClearAccount(),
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
        shell.host.logoutAndClearAccount(),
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
          shell.host.logoutAndClearAccount(),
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

  test('核心退出失败仍清理八个偏好库并撤销小组件', () async {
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
    final places = memoryPlacePreferenceStore(allowedKeys: {'fixture-key'});
    final grades = _Grades();
    final reminders = _Reminders();
    final systemCalendar = PreferencesSystemCalendarSyncStore(
      scope: 'test',
      values: MemoryPreferenceValues(),
    );
    final recents = MemoryRecentFeatureStore();
    final defaults = MemoryCgyyReservationDefaultsStore();
    const username = 'fixture-user';
    await bykc.write(username, const BykcCourseFilters.defaults());
    await campus.write(username, CampusPreference.hangzhou);
    await places.write(username, {'fixture-key': 'fixture-place'});
    await reminders.write(username, _settings);
    await systemCalendar.write(
      username,
      const SystemCalendarSyncSettings(enabled: true, calendarId: 'cal-1'),
    );
    await recents.write(username, [FeatureId.exam]);
    await defaults.write(
      username,
      const CgyyReservationDefaults(theme: '合成主题'),
    );
    var revoked = false;
    final local = HostLocalData(
      session: session,
      stores: HostLocalDataStores(
        campusPreferenceStore: campus,
        placeStore: places,
        recentFeatureStore: recents,
        bykcFilterStore: bykc,
        reminderStore: reminders,
        systemCalendarStore: systemCalendar,
        cgyyDefaultsStore: defaults,
        gradeScoreStore: grades,
        gateway: _Widgets(() => revoked = true),
      ),
      isMounted: () => true,
      restorePlaces: (_) async {},
      preferencesChanged: () {},
    );
    await expectLater(
      local.logoutAndClearLocalData(),
      throwsA(
        isA<UiError>().having((error) => error.message, '消息', '部分本机数据未清除，请重试'),
      ),
    );
    expect(grades.cleared, [username]);
    expect((await reminders.read(username)).weekDoneKey, isNull);
    expect(
      await systemCalendar.read(username),
      const SystemCalendarSyncSettings(),
    );
    expect(await recents.read(username), isEmpty);
    expect(await defaults.read(username), isNull);
    expect(await campus.read(username), CampusPreference.auto);
    expect(await bykc.read(username), isNull);
    expect(await places.read(username), isEmpty);
    expect(revoked, isTrue);
    expect(session.phase.value, AppPhase.login);
  });

  test('migratePreferences 覆盖全部可迁移偏好库并保留地点恢复与校区 auto 语义', () async {
    const account = LocalAccount(id: 'fixture-id', username: 'fixture-user');
    final accounts = MemoryLocalAccountStore(initialAccount: account);
    final session = AppSession(
      configDir: '/tmp/ubaa-host-migrate',
      localAccountStore: accounts,
      bridge: FakeBridgeAdapter(),
    );
    addTearDown(session.dispose);
    await session.bootstrap(triggerStartupRevalidation: false);

    final values = MemoryPreferenceValues();
    final campus = PreferencesCampusPreferenceStore(
      scope: 'test',
      values: values,
    );
    final places = PlacePreferenceStore(
      scope: 'test',
      allowedKeys: {'fixture-key'},
      values: values,
    );
    final recents = PreferencesRecentFeatureStore(
      scope: 'test',
      values: values,
    );
    final bykc = PreferencesBykcCourseFilterStore(
      scope: 'test',
      values: values,
    );
    final reminders = PreferencesYgdkReminderStore(
      scope: 'test',
      values: values,
    );
    final systemCalendar = PreferencesSystemCalendarSyncStore(
      scope: 'test',
      values: values,
    );
    final defaults = PreferencesCgyyReservationDefaultsStore(
      scope: 'test',
      values: values,
    );
    final grades = _Grades();

    const alias = 'legacy-school';
    const calendarSettings = SystemCalendarSyncSettings(
      enabled: true,
      sources: {SystemCalendarSource.schedule},
      includeCompleted: true,
      calendarId: 'cal-legacy',
    );
    final bykcFilters = BykcCourseFilters(categories: ['美育']);
    await campus.write(alias, CampusPreference.hangzhou);
    await places.write(alias, {'fixture-key': 'fixture-place'});
    await recents.write(alias, [FeatureId.exam]);
    await bykc.write(alias, bykcFilters);
    await reminders.write(alias, _settings);
    await systemCalendar.write(alias, calendarSettings);
    await defaults.write(alias, const CgyyReservationDefaults(theme: '合成主题'));

    var restorePlacesCalls = 0;
    var preferencesChangedCalls = 0;
    final stores = HostLocalDataStores(
      campusPreferenceStore: campus,
      placeStore: places,
      recentFeatureStore: recents,
      bykcFilterStore: bykc,
      reminderStore: reminders,
      systemCalendarStore: systemCalendar,
      cgyyDefaultsStore: defaults,
      gradeScoreStore: grades,
    );
    final local = HostLocalData(
      session: session,
      stores: stores,
      isMounted: () => true,
      restorePlaces: (_) async {
        restorePlacesCalls++;
      },
      preferencesChanged: () {
        preferencesChangedCalls++;
      },
    );

    final canonical = local.owner.accountKey;
    expect(local.migratePreferences([alias]), isTrue);
    await local.preferenceMigration;

    expect(restorePlacesCalls, 1);
    expect(preferencesChangedCalls, 1);
    expect(await campus.read(canonical), CampusPreference.hangzhou);
    expect(await campus.read(alias), CampusPreference.auto);
    expect(await places.read(canonical), {'fixture-key': 'fixture-place'});
    expect(await places.read(alias), isEmpty);
    expect(await recents.read(canonical), [FeatureId.exam]);
    expect(await recents.read(alias), isEmpty);
    expect((await bykc.read(canonical))?.categories, {'美育'});
    expect(await bykc.read(alias), isNull);
    expect((await reminders.read(canonical)).weekDoneKey, 'synthetic-week');
    expect((await reminders.read(alias)).weekDoneKey, isNull);
    expect(await systemCalendar.read(canonical), calendarSettings);
    expect(
      await systemCalendar.read(alias),
      const SystemCalendarSyncSettings(),
    );
    expect((await defaults.read(canonical))?.theme, '合成主题');
    expect(await defaults.read(alias), isNull);

    // 用户显式选择 auto 后，后续别名应被清除而不是覆盖为旧校区。
    await local.campusPreferenceChanged(CampusPreference.auto);
    await campus.write('legacy-auto', CampusPreference.beijing);
    expect(local.migratePreferences(['legacy-auto']), isTrue);
    await local.preferenceMigration;
    expect(await campus.read(canonical), CampusPreference.auto);
    expect(await campus.read('legacy-auto'), CampusPreference.auto);

    // clearSwitchedAccount 通过同一声明源清理全部八个账号级存储。
    await stores.clearSwitchedAccount(
      LocalAccount(id: canonical, username: alias),
    );
    expect(grades.cleared, containsAll([canonical, alias]));
    expect(await places.read(canonical), isEmpty);
    expect(await recents.read(canonical), isEmpty);
    expect(await bykc.read(canonical), isNull);
    expect((await reminders.read(canonical)).weekDoneKey, isNull);
    expect(
      await systemCalendar.read(canonical),
      const SystemCalendarSyncSettings(),
    );
    expect(await defaults.read(canonical), isNull);
    expect(await campus.read(canonical), CampusPreference.auto);
  });

  testWidgets('普通退出保留提醒，但旧保存和清除回调均失效', (tester) async {
    await tester.runAsync(() async {
      final shell = await mount(tester);
      await shell.host.logout();
      expect((await reminders.read('fixture-school')).enabled, isFalse);
      await expectLater(
        shell.host.saveYgdkReminder!(const YgdkReminderSettings()),
        throwsA(isA<BackendException>()),
      );
      await expectLater(
        shell.host.logoutAndClearAccount(),
        throwsA(
          isA<UiError>().having(
            (e) => e.code,
            '错误码',
            UbaaErrorCode.operationConflict,
          ),
        ),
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
      final reading = shell.host.loadYgdkReminder!();
      final rejected = expectLater(reading, throwsA(isA<BackendException>()));
      await shell.host.logoutAndClearAccount();
      reminders.readGate!.complete();
      await rejected;
      await tester.pumpWidget(const SizedBox());
    });
  });

  testWidgets('退出清除进入过渡页后再失败时，登录页仍可安全展示失败提示', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(599, 1000);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.runAsync(() async {
      await mount(tester);
      grades.gate = Completer<void>();
      grades.fail = true;
      await tester.tap(find.byKey(const ValueKey('tab-我的')));
      await tester.pumpAndSettle();
      for (final target in [
        find.byKey(const ValueKey('me-settings')),
        find.text('退出并清除本机数据'),
      ]) {
        await tester.scrollUntilVisible(
          target,
          250,
          scrollable: find.byType(Scrollable).last,
        );
        await tester.pumpAndSettle();
        await tester.tap(target);
        await tester.pumpAndSettle();
      }
      await tester.tap(find.text('退出并清除'));
      try {
        await support.pumpRecoveryUntil(
          tester,
          () => grades.cleared.isNotEmpty,
          settle: false,
        );
        await tester.pump();
        expect(find.byType(UbaaSigningOutView), findsOneWidget);
        expect(find.byType(UbaaMainShell), findsNothing);
      } finally {
        if (!grades.gate!.isCompleted) grades.gate!.complete();
      }
      await support.pumpRecoveryUntil(
        tester,
        () => find.byType(UbaaLoginView).evaluate().isNotEmpty,
      );
      expect(find.text('部分本机数据未清除，请重试'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    });
  });

  testWidgets('登出清理后旧作用域回调全部失效，重登正常恢复', (tester) async {
    await tester.runAsync(() async {
      final shell = await mount(tester);
      grades.gate = Completer<void>();
      final clearing = shell.host.logoutAndClearAccount();
      try {
        await support.pumpRecoveryUntil(
          tester,
          () => grades.cleared.isNotEmpty,
          settle: false,
        );
        await tester.pump();
        expect(find.byType(UbaaLoginView), findsNothing);
        expect(find.byType(UbaaMainShell), findsNothing);
        expect(find.byType(UbaaSigningOutView), findsOneWidget);
        expect(client.disposeCalls, 0);
      } finally {
        if (!grades.gate!.isCompleted) grades.gate!.complete();
      }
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
      // 旧 owner 普通退出幂等返回，绝不误退新会话。
      await shell.host.logout();
      await tester.pump();
      expect(find.byType(UbaaMainShell), findsOneWidget);
      expect(find.byType(UbaaLoginView), findsNothing);
      await expectLater(
        shell.host.saveRecentFeatures!([FeatureId.spoc]),
        throwsA(isA<BackendException>()),
      );
      await expectLater(
        shell.host.saveYgdkReminder!(_settings),
        throwsA(isA<BackendException>()),
      );
      await expectLater(
        shell.host.logoutAndClearAccount(),
        throwsA(
          isA<UiError>().having(
            (e) => e.code,
            '错误码',
            UbaaErrorCode.operationConflict,
          ),
        ),
      );
      expect(find.byType(UbaaMainShell), findsOneWidget);
      expect(client.logoutCalls, 1);
      await tester.pumpWidget(const SizedBox());
    });
  });
}

class _Materials extends support.MemoryMaterials {
  bool failWrite = false, failDelete = false, failRead = false;
  @override
  Future<String?> read(String key) async {
    if (failRead) throw const SecureMaterialException();
    return super.read(key);
  }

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
  Future<void> clearAccount(String key) async {
    if (failClear) throw StateError('合成提醒清理失败');
    await store.clearAccount(key);
  }
}

class _FailingLogoutClient extends FakeBridgeSessionClient {
  @override
  Future<void> logout() async {
    throw StateError('合成核心清理错误');
  }
}

class _LogoutClient extends FakeBridgeSessionClient {
  _LogoutClient({required super.accountId});
  Future<void> Function()? duringLogout, duringDispose;
  @override
  Future<void> logout() async {
    await super.logout();
    await duringLogout?.call();
  }

  @override
  Future<void> dispose() async {
    await super.dispose();
    await duringDispose?.call();
  }
}

class _Widgets implements ScheduleWidgetGateway {
  _Widgets(this.revoked);
  final VoidCallback revoked;
  @override
  Future<String> begin(String? owner) async {
    if (owner == null) revoked();
    return 'fixture';
  }

  @override
  Future<void> publish(String scope, ScheduleWidgetSnapshot snapshot) async {}
}
