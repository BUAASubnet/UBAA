import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/platform.dart';
import 'package:ubaa_test_support/lifecycle.dart';
import 'package:ubaa_test_support/materials.dart';
import 'package:ubaa_test_support/privacy.dart';
import 'package:ubaa_test_support/ubaa_test_support.dart';
import 'package:ubaa_app/ui.dart';

import '../support/host_harness.dart';

void main() {
  testWidgets('地点恢复未完成时保存，重读仍保留其他地点', (tester) async {
    await tester.runAsync(() async {
      final values = _Preferences();
      PlacePreferenceStore openPlaces() => PlacePreferenceStore(
        scope: 'synthetic',
        allowedKeys: UiPlaceKeys.all,
        values: values,
      );
      await openPlaces().write('fixture', {
        UiPlaceKeys.libbookLibrary: '原图书馆',
        UiPlaceKeys.libbookArea: '原分区',
      });
      final restore = Completer<void>();
      values.nextPlaceRead = restore.future;
      await tester.pumpWidget(
        buildTestHost(
          backend: _placeBackend(),
          localAccountStore: MemoryLocalAccountStore(
            initialAccount: const LocalAccount(
              id: 'fixture',
              username: 'fixture',
            ),
          ),
          preferenceValues: values,
        ),
      );
      await tester.pumpAndSettle();
      await pumpRecoveryUntil(tester, () => values.nextPlaceRead == null);
      final shell = tester.widget<UbaaMainShell>(find.byType(UbaaMainShell));
      expect(shell.host.placePreferences, isEmpty);

      final saving = shell.host.savePlacePreference!(
        UiPlaceKeys.libbookArea,
        '新分区',
      );
      restore.complete();
      await saving;
      await tester.pumpAndSettle();
      await tester.pumpWidget(const SizedBox());

      expect(await openPlaces().read('fixture'), {
        UiPlaceKeys.libbookLibrary: '原图书馆',
        UiPlaceKeys.libbookArea: '新分区',
      });
    });
  });

  for (final migrationFails in [false, true]) {
    testWidgets(migrationFails ? '迁移写失败后保存，重启仍合并旧地点' : '激活前保存或迁移旧地点，重启仍合并旧地点', (
      tester,
    ) async {
      await tester.runAsync(() async {
        final values = _Preferences();
        final places = _openPlaces(values);
        const legacy = {
          UiPlaceKeys.libbookLibrary: '原图书馆',
          UiPlaceKeys.libbookArea: '原分区',
        };
        await places.write('fixture-student', legacy);
        final materials = syntheticMaterials(MemoryMaterials(), tester: tester);
        await materials.probe();
        final accounts = LocalAccountStateStore(materials);
        final saved = await accounts.retain('fixture', retainSession: true);
        final dataId = saved.owner!.dataId;

        Future<void> mount() => tester.pumpWidget(
          buildTestHost(
            backend: _placeBackend(schoolId: 'fixture-student'),
            preferenceValues: values,
            localAccountStore: accounts,
          ),
        );
        if (migrationFails) {
          values.rejectPlaceWritesContaining = '原图书馆';
        }
        await mount();
        await pumpRecoveryUntil(
          tester,
          () =>
              find.byType(UbaaMainShell).evaluate().isNotEmpty &&
              _shell(tester).host.user?.schoolId == 'fixture-student',
        );
        await _shell(tester).host.savePlacePreference!(
          UiPlaceKeys.libbookArea,
          '新分区',
        );
        if (migrationFails) {
          expect(values.rejectedPlaceWrites, greaterThan(0));
          expect(await places.read('fixture-student'), legacy);
          expect(await places.read(dataId), {UiPlaceKeys.libbookArea: '新分区'});
        }
        await tester.pumpWidget(const SizedBox());

        values.rejectPlaceWritesContaining = null;
        await mount();
        const expected = {
          UiPlaceKeys.libbookLibrary: '原图书馆',
          UiPlaceKeys.libbookArea: '新分区',
        };
        await pumpRecoveryUntil(
          tester,
          () =>
              find.byType(UbaaMainShell).evaluate().isNotEmpty &&
              _shell(tester).host.user?.schoolId == 'fixture-student' &&
              _shell(tester).host.placePreferences[UiPlaceKeys.libbookArea] ==
                  '新分区',
        );
        expect(_shell(tester).host.placePreferences, expected);
        expect(await places.read(dataId), expected);
        expect(await places.read('fixture-student'), isEmpty);
        await tester.pumpWidget(const SizedBox());
      });
    });
  }

  testWidgets('清理地点旧键失败时立即显示合并值，重试清理后当前会话的地点不变', (tester) async {
    await tester.runAsync(() async {
      final values = _Preferences()..rejectPlaceRemovals = true;
      final places = _openPlaces(values);
      const legacy = {
        UiPlaceKeys.libbookLibrary: '原图书馆',
        UiPlaceKeys.libbookArea: '原分区',
      };
      await places.write('fixture-student', legacy);
      final materials = syntheticMaterials(MemoryMaterials(), tester: tester);
      await materials.probe();
      final accounts = LocalAccountStateStore(materials);
      final saved = await accounts.retain('fixture', retainSession: true);
      final dataId = saved.owner!.dataId;

      await tester.pumpWidget(
        buildTestHost(
          backend: _placeBackend(schoolId: 'fixture-student'),
          preferenceValues: values,
          localAccountStore: accounts,
        ),
      );
      await pumpRecoveryUntil(
        tester,
        () =>
            find.byType(UbaaMainShell).evaluate().isNotEmpty &&
            values.rejectedPlaceRemovals > 0,
      );
      await _shell(tester).host.savePlacePreference!(
        UiPlaceKeys.libbookArea,
        '新分区',
      );
      const expected = {
        UiPlaceKeys.libbookLibrary: '原图书馆',
        UiPlaceKeys.libbookArea: '新分区',
      };
      expect(await places.read(dataId), expected);
      expect(await places.read('fixture-student'), legacy);
      await tester.pumpAndSettle();
      final shownAfterFailure = _shell(tester).host.placePreferences;

      values.rejectPlaceRemovals = false;
      tester.hideApp();
      await tester.pump();
      tester.showApp();
      await pumpRecoveryUntil(tester, () => values.removedPlaces > 0);
      expect(await places.read('fixture-student'), isEmpty);
      expect(await places.read(dataId), expected);
      expect(shownAfterFailure, expected);
      expect(_shell(tester).host.placePreferences, shownAfterFailure);
      await tester.pumpWidget(const SizedBox());
    });
  });

  testWidgets('下次保存成功时也持久化前一次失败的地点改动', (tester) async {
    await tester.runAsync(() async {
      final values = _Preferences();
      Future<void> mount() async {
        await tester.pumpWidget(
          buildTestHost(
            backend: _placeBackend(),
            localAccountStore: MemoryLocalAccountStore(
              initialAccount: const LocalAccount(
                id: 'fixture',
                username: 'fixture',
              ),
            ),
            preferenceValues: values,
          ),
        );
        await pumpRecoveryUntil(
          tester,
          () => find.byType(UbaaMainShell).evaluate().isNotEmpty,
        );
      }

      await mount();
      final save = _shell(tester).host.savePlacePreference!;
      values.fail = true;
      await save(UiPlaceKeys.libbookLibrary, '新图书馆');
      values.fail = false;
      expect(await _openPlaces(values).read('fixture'), isEmpty);
      await save(UiPlaceKeys.libbookArea, '新分区');
      await tester.pumpWidget(const SizedBox());
      await mount();
      expect(_shell(tester).host.placePreferences, {
        UiPlaceKeys.libbookLibrary: '新图书馆',
        UiPlaceKeys.libbookArea: '新分区',
      });
      await tester.pumpWidget(const SizedBox());
    });
  });

  for (final username in ['fixture', 'other']) {
    testWidgets('退出后登录 $username 不接收上次未落盘的地点改动', (tester) async {
      await tester.runAsync(() async {
        final values = _Preferences();
        final places = _openPlaces(values);
        await tester.pumpWidget(
          buildTestHost(
            backend: _placeBackend(),
            localAccountStore: MemoryLocalAccountStore(
              initialAccount: const LocalAccount(
                id: 'fixture',
                username: 'fixture',
              ),
            ),
            preferenceValues: values,
            credentialVault: MemoryCredentialVault(),
          ),
        );
        await pumpRecoveryUntil(
          tester,
          () => find.byType(UbaaMainShell).evaluate().isNotEmpty,
        );
        final oldShell = _shell(tester);
        values.fail = true;
        await oldShell.host.savePlacePreference!(
          UiPlaceKeys.libbookLibrary,
          '退出前选择',
        );
        values.fail = false;
        await oldShell.host.logout();
        await tester.pumpAndSettle();

        final login = tester.widget<UbaaLoginView>(find.byType(UbaaLoginView));
        login.onUsernameChanged(username);
        login.onPasswordChanged('fixture-password');
        login.onSubmit();
        await pumpRecoveryUntil(
          tester,
          () => find.byType(UbaaMainShell).evaluate().isNotEmpty,
        );
        await oldShell.host.savePlacePreference!(
          UiPlaceKeys.libbookLibrary,
          '旧账号回调',
        );
        await _shell(tester).host.savePlacePreference!(
          UiPlaceKeys.libbookArea,
          '登录后选择',
        );
        expect(await places.read(username), {UiPlaceKeys.libbookArea: '登录后选择'});
        if (username != 'fixture') {
          expect(await places.read('fixture'), isEmpty);
        }
        await tester.pumpWidget(const SizedBox());
      });
    });
  }

  testWidgets('宿主恢复地点、保存、清账号并保留设备主题和其他账号', (tester) async {
    await tester.runAsync(() async {
      final values = _Preferences();
      final places = PlacePreferenceStore(
        scope: 'synthetic',
        allowedKeys: UiPlaceKeys.all,
        values: values,
      );
      await places.write('fixture', {UiPlaceKeys.libbookLibrary: '合成馆'});
      await places.write('other', {UiPlaceKeys.libbookLibrary: '其他馆'});
      final theme = ThemePreferenceStore(values: values);
      await theme.write('dark');
      await tester.pumpWidget(
        buildTestHost(
          backend: _placeBackend(),
          localAccountStore: MemoryLocalAccountStore(
            initialAccount: const LocalAccount(
              id: 'fixture',
              username: 'fixture',
            ),
          ),
          preferenceValues: values,
        ),
      );
      await pumpRecoveryUntil(
        tester,
        () => find.byType(UbaaMainShell).evaluate().isNotEmpty,
      );
      final shell = tester.widget<UbaaMainShell>(find.byType(UbaaMainShell));
      expect(shell.host.placePreferences, {UiPlaceKeys.libbookLibrary: '合成馆'});
      expect(shell.host.appearance.themeMode, ThemeMode.dark);
      await shell.host.savePlacePreference!(UiPlaceKeys.libbookArea, '合成分区');
      expect((await places.read('fixture'))[UiPlaceKeys.libbookArea], '合成分区');
      await shell.host.savePlacePreference!('未知键', '拒绝值');
      expect((await places.read('fixture')).containsKey('未知键'), isFalse);
      values.fail = true;
      await shell.host.savePlacePreference!(UiPlaceKeys.libbookArea, '失败保存');
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      values.fail = false;
      await shell.host.logoutAndClearAccount();
      expect(await places.read('fixture'), isEmpty);
      expect(await places.read('other'), {UiPlaceKeys.libbookLibrary: '其他馆'});
      expect(await theme.read(), 'dark');
      await shell.host.savePlacePreference!(UiPlaceKeys.libbookArea, '旧回调');
      expect(await places.read('fixture'), isEmpty);
      await tester.pumpWidget(const SizedBox());
    });
  });

  test('D-07: home.shortcuts 独立键存储，单键损坏不影响其余合法偏好与其他账号', () async {
    final values = _Preferences();
    final places = PlacePreferenceStore(
      scope: 'synthetic',
      allowedKeys: UiPlaceKeys.all,
      values: values,
    );
    await places.mergePlaces('fixture', {
      UiPlaceKeys.libbookLibrary: '学院路馆',
      UiPlaceKeys.homeShortcuts: 'grades,exam',
    });
    final shortcutsKey = values.raw.keys.singleWhere(
      (key) => key.contains('home_shortcuts'),
    );
    final placesKey = values.raw.keys.singleWhere(
      (key) => key.contains('.places.'),
    );
    await places.mergePlaces('other', {
      UiPlaceKeys.libbookLibrary: '沙河馆',
      UiPlaceKeys.homeShortcuts: 'bykc',
    });
    expect(values.raw[placesKey], isNot(contains('home.shortcuts')));
    expect(values.raw[shortcutsKey], contains('grades,exam'));

    // 损坏 places 中单键类型时，仍保留其余合法地点与独立快捷入口。
    values.raw[placesKey] =
        '{"${UiPlaceKeys.libbookLibrary}":"学院路馆","${UiPlaceKeys.libbookArea}":123}';
    expect(await places.read('fixture'), {
      UiPlaceKeys.libbookLibrary: '学院路馆',
      UiPlaceKeys.homeShortcuts: 'grades,exam',
    });

    // 损坏独立 shortcuts 键时，不影响地点读取与其他账号。
    values.raw[shortcutsKey] = '{broken';
    expect(await places.read('fixture'), {UiPlaceKeys.libbookLibrary: '学院路馆'});
    expect(await places.read('other'), {
      UiPlaceKeys.libbookLibrary: '沙河馆',
      UiPlaceKeys.homeShortcuts: 'bykc',
    });
  });
}

UbaaMainShell _shell(WidgetTester tester) =>
    tester.widget<UbaaMainShell>(find.byType(UbaaMainShell));

PlacePreferenceStore _openPlaces(_Preferences values) => PlacePreferenceStore(
  scope: 'synthetic',
  allowedKeys: UiPlaceKeys.all,
  values: values,
);

FakeBridgeAdapter _placeBackend({String? schoolId}) {
  BootstrapData bootstrapFor(String username) {
    final base = sampleBootstrapData(accountId: username);
    final profile = UserSummary(
      username: username,
      schoolId: username == 'fixture' ? schoolId : null,
    );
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
    openClientFactory: () => FakeBridgeSessionClient(accountId: 'fixture'),
    accountClientFactory: (accountId, _) =>
        FakeBridgeSessionClient(accountId: accountId),
    bootstrapByAccount: {
      'fixture': bootstrapFor('fixture'),
      'other': bootstrapFor('other'),
    },
  );
}

class _Preferences implements PreferenceValues {
  final raw = <String, String>{};
  final delegate = acceptedPrivacyPreferences();
  bool fail = false;
  String? rejectPlaceWritesContaining;
  int rejectedPlaceWrites = 0;
  bool rejectPlaceRemovals = false;
  int rejectedPlaceRemovals = 0;
  int removedPlaces = 0;
  Future<void>? nextPlaceRead;
  @override
  Future<String?> read(String key) async {
    if (key.startsWith('flutter.ubaa.preferences.v2.places.')) {
      final delay = nextPlaceRead;
      nextPlaceRead = null;
      await delay;
    }
    return raw.containsKey(key) ? raw[key] : delegate.read(key);
  }

  @override
  Future<void> write(String key, String value) async {
    if (rejectPlaceWritesContaining case final text?
        when key.startsWith('flutter.ubaa.preferences.v2.places.') &&
            value.contains(text)) {
      rejectedPlaceWrites++;
      throw StateError('合成迁移写入失败');
    }
    if (fail) throw StateError('合成存储失败');
    raw[key] = value;
    await delegate.write(key, value);
  }

  @override
  Future<void> remove(String key) async {
    final isPlace = key.startsWith('flutter.ubaa.preferences.v2.places.');
    if (isPlace && rejectPlaceRemovals) {
      rejectedPlaceRemovals++;
      throw StateError('合成地点旧键清理失败');
    }
    raw.remove(key);
    await delegate.remove(key);
    if (isPlace) removedPlaces++;
  }
}
