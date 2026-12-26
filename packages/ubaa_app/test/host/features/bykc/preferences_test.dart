import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/platform.dart';
import 'package:ubaa_test_support/async_pause.dart';
import 'package:ubaa_test_support/navigation.dart';
import 'package:ubaa_test_support/privacy.dart';
import 'package:ubaa_test_support/ubaa_test_support.dart';
import 'package:ubaa_app/ui.dart';

import '../../support/host_harness.dart';

void main() {
  testWidgets('损坏筛选可经宿主恢复默认且保留其他账号', (tester) async {
    _largeView(tester);
    await tester.runAsync(() async {
      final values = _PreferenceValues();
      final store = PreferencesBykcCourseFilterStore(
        scope: 'synthetic-corrupt-recovery',
        values: values,
      );
      await store.write('fixture-a', BykcCourseFilters(categories: ['美育']));
      final damagedKey = values.values.keys.single;
      await store.write('fixture-b', BykcCourseFilters(categories: ['德育']));
      values.values[damagedKey] = '{';
      await tester.pumpWidget(
        _host(_bykcAdapter(), store: store, initialAccount: 'fixture-a'),
      );
      await pumpRecoveryUntil(
        tester,
        () => find.byType(UbaaMainShell).evaluate().isNotEmpty,
      );
      await _openBykc(tester);
      await _openFilters(tester);
      await _chip(tester, '美育');
      await _tapTextButton(tester, '恢复默认');
      expect(await store.read('fixture-a'), isNull);
      expect((await store.read('fixture-b'))!.categories, {'德育'});
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    });
  });

  testWidgets('新宿主及新插件存储恢复三维，恢复默认后再次重建保持默认', (tester) async {
    _largeView(tester);
    await tester.runAsync(() async {
      final directory = await Directory.systemTemp.createTemp(
        'ubaa-bykc-host-test-',
      );
      try {
        final preferences = _PreferenceValues();
        var store = PreferencesBykcCourseFilterStore(
          scope: directory.path,
          values: preferences,
        );
        await tester.pumpWidget(
          _host(_bykcAdapter(), store: store, initialAccount: 'fixture-a'),
        );
        await pumpRecoveryUntil(
          tester,
          () => find.byType(UbaaMainShell).evaluate().isNotEmpty,
        );
        await store.read('fixture-a');
        await tester.pumpAndSettle();
        await _openBykc(tester);
        await _openFilters(tester);
        await _tapTextButton(tester, '状态不限');
        await _chip(tester, '美育');
        await _chip(tester, '沙河校区');
        await _closeFilters(tester);
        await tester.pumpWidget(const SizedBox());

        store = PreferencesBykcCourseFilterStore(
          scope: directory.path,
          values: preferences,
        );
        await tester.pumpWidget(
          _host(_bykcAdapter(), store: store, initialAccount: 'fixture-a'),
        );
        await pumpRecoveryUntil(
          tester,
          () => find.byType(UbaaMainShell).evaluate().isNotEmpty,
        );
        await _openBykc(tester);
        expect(find.widgetWithText(Card, '合成美育沙河'), findsOneWidget);
        expect(find.widgetWithText(Card, '合成德育学院路'), findsNothing);

        await _openFilters(tester);
        expect(_selected(tester, '美育'), isTrue);
        expect(_selected(tester, '沙河校区'), isTrue);
        expect(_selected(tester, '可选'), isFalse);
        await _tapTextButton(tester, '恢复默认');
        await _closeFilters(tester);
        expect(find.widgetWithText(Card, '合成美育沙河'), findsOneWidget);
        expect(find.widgetWithText(Card, '合成德育学院路'), findsOneWidget);

        await tester.pumpWidget(const SizedBox());
        store = PreferencesBykcCourseFilterStore(
          scope: directory.path,
          values: preferences,
        );
        await tester.pumpWidget(
          _host(_bykcAdapter(), store: store, initialAccount: 'fixture-a'),
        );
        await pumpRecoveryUntil(
          tester,
          () => find.byType(UbaaMainShell).evaluate().isNotEmpty,
        );
        await _openBykc(tester);
        expect(find.widgetWithText(Card, '合成德育学院路'), findsOneWidget);
        await tester.pumpWidget(const SizedBox());
      } finally {
        await directory.delete(recursive: true);
      }
    });
  });

  testWidgets('同一宿主切换账号只恢复本账号偏好且旧保存回调被拒绝', (tester) async {
    _largeView(tester);
    final store = MemoryBykcCourseFilterStore();
    await store.write('fixture-a', BykcCourseFilters(categories: ['美育']));
    await store.write('fixture-b', BykcCourseFilters(categories: ['德育']));
    await tester.pumpWidget(
      _host(_bykcAdapter(), store: store, initialAccount: 'fixture-a'),
    );
    await tester.pumpAndSettle();
    final oldShell = tester.widget<UbaaMainShell>(find.byType(UbaaMainShell));
    await pumpHostLogout(tester, oldShell.host.logout);
    await tester.pumpAndSettle();
    await _login(tester, 'fixture-b');
    await _openBykc(tester);
    await _openFilters(tester);
    expect(_selected(tester, '美育'), isFalse);
    expect(_selected(tester, '德育'), isTrue);
    await expectLater(
      oldShell.host.saveBykcFilters!(BykcCourseFilters(statuses: const [])),
      throwsA(isA<UiError>()),
    );
    expect((await store.read('fixture-a'))!.categories, {'美育'});
    expect((await store.read('fixture-b'))!.categories, {'德育'});
  });

  for (final saving in [false, true]) {
    testWidgets('退出后旧账号在途筛选${saving ? '保存' : '读取'}结束时拒绝交付', (tester) async {
      _largeView(tester);
      await tester.runAsync(() async {
        const limit = Duration(seconds: 5);
        final values = _PreferenceValues();
        PreferencesBykcCourseFilterStore openStore() =>
            PreferencesBykcCourseFilterStore(
              scope: 'synthetic-switch',
              values: values,
            );
        final store = openStore();
        final oldFilters = BykcCourseFilters(categories: ['美育']);
        final newFilters = BykcCourseFilters(categories: ['德育']);
        final saved = BykcCourseFilters(categories: ['美育'], statuses: const []);
        await store.write('fixture-a', oldFilters);
        await store.write('fixture-b', newFilters);
        await tester.pumpWidget(
          _host(_bykcAdapter(), store: store, initialAccount: 'fixture-a'),
        );
        await pumpRecoveryUntil(
          tester,
          () => find.byType(UbaaMainShell).evaluate().isNotEmpty,
        );

        final pause = AsyncPause();
        var reached = false;
        var completed = false;
        Object? failure;
        Future<void> stop() {
          reached = true;
          return pause.pause();
        }

        final oldShell = tester.widget<UbaaMainShell>(
          find.byType(UbaaMainShell),
        );
        if (saving) {
          values.beforeWrite = stop;
        } else {
          values.beforeRead = stop;
        }
        try {
          final Future<Object?> pending = saving
              ? oldShell.host.saveBykcFilters!(saved).then((_) => null)
              : oldShell.host.loadBykcFilters!();
          unawaited(
            pending.then<void>(
              (_) {
                completed = true;
              },
              onError: (Object error) {
                failure = error;
                completed = true;
              },
            ),
          );
          await tester.pump();
          expect(reached, isTrue);
          final closing = oldShell.host.logout();
          if (saving) {
            await tester.pump();
            expect(find.byType(UbaaLoginView), findsNothing);
            expect(completed, isFalse);
            pause.release();
          }
          await closing.timeout(limit);
          await tester.pumpAndSettle();
          await _login(tester, 'fixture-b').timeout(limit);
          expect(completed, saving);
        } finally {
          if (!saving) pause.release();
          await tester.pumpAndSettle();
        }

        expect(completed, isTrue);
        expect(
          failure,
          saving
              ? isA<UiError>().having(
                  (error) => error.code,
                  '错误码',
                  UbaaErrorCode.operationConflict,
                )
              : isA<BackendException>().having(
                  (error) => error.code,
                  '错误码',
                  UbaaErrorCode.operationConflict,
                ),
        );
        await _openBykc(tester);
        await _openFilters(tester);
        expect(_selected(tester, '德育'), isTrue);
        expect(_selected(tester, '美育'), isFalse);
        final reopened = openStore();
        expect(await reopened.read('fixture-a'), saving ? saved : oldFilters);
        expect(await reopened.read('fixture-b'), newFilters);
        await tester.pumpWidget(const SizedBox());
      });
    });
  }

  testWidgets('保存后明确清除保持顺序，成绩和筛选在途依次完成', (tester) async {
    _largeView(tester);
    await tester.runAsync(() async {
      final grades = _GradeStore()..clearGate = Completer<void>();
      final filters = _FilterStore()
        ..writeGate = Completer<void>()
        ..clearGate = Completer<void>();
      await tester.pumpWidget(
        _host(
          _bykcAdapter(),
          store: filters,
          grades: grades,
          initialAccount: 'fixture-a',
        ),
      );
      await pumpRecoveryUntil(
        tester,
        () => find.byType(UbaaMainShell).evaluate().isNotEmpty,
      );
      await _openBykc(tester);
      await _openFilters(tester);
      await _chip(tester, '美育');
      final clearing = tester
          .widget<UbaaMainShell>(find.byType(UbaaMainShell))
          .host
          .logoutAndClearAccount();
      try {
        await tester.pump();
        expect(grades.cleared, isEmpty);
        expect(filters.cleared, isEmpty);
        expect(find.byType(UbaaLoginView), findsNothing);
        expect(find.byType(UbaaMainShell), findsNothing);
        expect(find.byType(UbaaSigningOutView), findsOneWidget);
        filters.writeGate!.complete();
        await pumpRecoveryUntil(
          tester,
          () => grades.cleared.isNotEmpty,
          settle: false,
        );
        expect(filters.mutations, ['保存完成:fixture-a']);
        expect(grades.cleared, ['fixture-a']);
        expect(filters.cleared, isEmpty);
        grades.clearGate!.complete();
        await pumpRecoveryUntil(
          tester,
          () => filters.cleared.isNotEmpty,
          settle: false,
        );
        expect(filters.cleared, ['fixture-a']);
        filters.clearGate!.complete();
      } finally {
        if (!filters.writeGate!.isCompleted) filters.writeGate!.complete();
        if (!grades.clearGate!.isCompleted) grades.clearGate!.complete();
        if (!filters.clearGate!.isCompleted) filters.clearGate!.complete();
      }
      await clearing;
      await pumpRecoveryUntil(
        tester,
        () => find.byType(UbaaLoginView).evaluate().isNotEmpty,
      );

      expect(filters.mutations, ['保存完成:fixture-a', '清除完成:fixture-a']);
      expect(await filters.memory.read('fixture-a'), isNull);
      expect(find.byType(UbaaLoginView), findsOneWidget);
      await _login(tester, 'fixture-a');
      await _openBykc(tester);
      await _openFilters(tester);
      expect(_selected(tester, '美育'), isFalse);
      expect(tester.takeException(), isNull);
    });
  });
}

void _largeView(WidgetTester tester) {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(980, 1080);
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetPhysicalSize);
}

Widget _host(
  FakeBridgeAdapter backend, {
  BykcCourseFilterStore? store,
  GradeScoreStore? grades,
  String? initialAccount,
}) => buildTestHost(
  backend: backend,
  initialDestination: UiDestination.study,
  localAccountStore: MemoryLocalAccountStore(
    initialAccount: initialAccount == null
        ? null
        : LocalAccount(id: initialAccount, username: initialAccount),
  ),
  preferenceValues: acceptedPrivacyPreferences(),
  credentialVault: MemoryCredentialVault(),
  reminderStore: MemoryYgdkReminderStore(),
  gradeScoreStore: grades ?? MemoryGradeScoreStore(),
  bykcFilterStore: store,
);

Future<void> _login(WidgetTester tester, String account) async {
  final view = tester.widget<UbaaLoginView>(find.byType(UbaaLoginView));
  view.onUsernameChanged(account);
  view.onPasswordChanged('fixture-password');
  view.onSubmit();
  await tester.pumpAndSettle();
  expect(find.byType(UbaaMainShell), findsOneWidget);
}

Future<void> _openBykc(WidgetTester tester) =>
    openFeature(tester, FeatureId.bykc);

Future<void> _openFilters(WidgetTester tester) async {
  await tester.tap(
    find.byKey(const ValueKey<String>('resource-filter-button')),
  );
  await tester.pumpAndSettle();
}

Future<void> _closeFilters(WidgetTester tester) async {
  await tester.tap(find.byTooltip('关闭筛选'));
  await tester.pumpAndSettle();
}

Future<void> _tapTextButton(WidgetTester tester, String label) async {
  final button = find.widgetWithText(TextButton, label);
  await tester.ensureVisible(button);
  await tester.tap(button);
  await tester.pumpAndSettle();
}

Future<void> _chip(WidgetTester tester, String label) async {
  final chip = find.widgetWithText(FilterChip, label);
  await tester.ensureVisible(chip);
  await tester.tap(chip);
  await tester.pumpAndSettle();
}

bool _selected(WidgetTester tester, String label) =>
    tester.widget<FilterChip>(find.widgetWithText(FilterChip, label)).selected;

FakeBridgeAdapter _bykcAdapter() {
  FakeBridgeSessionClient buildClient({String accountId = 'fixture-a'}) {
    late final FakeBridgeSessionClient client;
    client = FakeBridgeSessionClient(accountId: accountId)
      ..onFetchDynamicSlot = (key, _, _) async {
        if (key is! BykcCoursesKey) {
          return client.defaultDynamicValue(key);
        }
        return const ReadResult<BykcCourseCatalogPage>(
          resolvedRoute: ConnectionMode.direct,
          pagination: PageInfo(page: 1, size: 8, total: 2, totalPages: 1),
          data: BykcCourseCatalogPage(
            complete: true,
            content: <BykcCourseCatalogItem>[
              BykcCourseCatalogItem(
                course: BykcCourse(
                  id: 901,
                  courseName: '合成美育沙河',
                  status: BykcCourseStatus.available,
                  selectEligibility: ActionEligibility.unknown,
                  deselectEligibility: ActionEligibility.unknown,
                ),
                subCategory: BykcCourseSubCategory.aesthetic,
                audienceCampuses: <String>['沙河校区'],
                hasSignPoints: false,
              ),
              BykcCourseCatalogItem(
                course: BykcCourse(
                  id: 902,
                  courseName: '合成德育学院路',
                  status: BykcCourseStatus.available,
                  selectEligibility: ActionEligibility.unknown,
                  deselectEligibility: ActionEligibility.unknown,
                ),
                subCategory: BykcCourseSubCategory.moral,
                audienceCampuses: <String>['学院路校区'],
                hasSignPoints: false,
              ),
            ],
            totalElements: 2,
            totalPages: 1,
            size: 8,
            number: 1,
          ),
        );
      };
    return client;
  }

  return FakeBridgeAdapter(
    openClientFactory: buildClient,
    accountClientFactory: (accountId, _) => buildClient(accountId: accountId),
  );
}

class _GradeStore implements GradeScoreStore {
  final cleared = <String>[];
  Completer<void>? clearGate;
  @override
  Future<GradeScoreBaseline?> update(
    String account,
    ConnectionMode route,
    GradeScoreBaseline value,
  ) async => null;
  @override
  Future<void> clearAccount(String account) async {
    cleared.add(account);
    await clearGate?.future;
  }
}

class _FilterStore implements BykcCourseFilterStore {
  final memory = MemoryBykcCourseFilterStore();
  final cleared = <String>[], mutations = <String>[];
  Completer<void>? writeGate, clearGate;
  Future<void> _tail = Future.value();
  Future<T> _serial<T>(Future<T> Function() action) {
    final next = _tail.then((_) => action());
    _tail = next.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return next;
  }

  @override
  Future<BykcCourseFilters?> read(String account) =>
      _serial(() => memory.read(account));
  @override
  Future<void> write(String account, BykcCourseFilters value) =>
      _serial(() async {
        await writeGate?.future;
        await memory.write(account, value);
        mutations.add('保存完成:$account');
      });
  @override
  Future<void> clearAccount(String account) {
    cleared.add(account);
    return _serial(() async {
      await clearGate?.future;
      await memory.clearAccount(account);
      mutations.add('清除完成:$account');
    });
  }
}

class _PreferenceValues implements PreferenceValues {
  final values = <String, String>{};
  Future<void> Function()? beforeRead, beforeWrite;
  @override
  Future<String?> read(String key) async {
    final pause = beforeRead;
    beforeRead = null;
    await pause?.call();
    return values[key];
  }

  @override
  Future<void> write(String key, String value) async {
    final pause = beforeWrite;
    beforeWrite = null;
    await pause?.call();
    values[key] = value;
  }

  @override
  Future<void> remove(String key) async {
    values.remove(key);
  }
}
