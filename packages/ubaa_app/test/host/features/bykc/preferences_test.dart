import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/platform.dart';

import 'package:ubaa_test_support/navigation.dart';
import 'package:ubaa_test_support/privacy.dart';
import 'package:ubaa_test_support/ubaa_test_support.dart';
import 'package:ubaa_app/ui.dart';

import '../../support/host_harness.dart';

void main() {
  testWidgets('新宿主从账号库恢复三维，恢复默认后再次重建保持默认', (tester) async {
    _largeView(tester);
    await tester.runAsync(() async {
      final store = MemoryLocalAccountStore(
        initialAccount: const LocalAccount(
          id: 'fixture-a',
          username: 'fixture-a',
        ),
      );
      await tester.pumpWidget(_host(_bykcAdapter(), store: store));
      await pumpRecoveryUntil(
        tester,
        () => find.byType(UbaaMainShell).evaluate().isNotEmpty,
      );

      await tester.pumpAndSettle();
      await _openBykc(tester);
      await _openFilters(tester);
      await _tapTextButton(tester, '状态不限');
      await _chip(tester, '美育');
      await _chip(tester, '沙河校区');
      await _closeFilters(tester);
      await tester.pumpWidget(const SizedBox());

      await tester.pumpWidget(_host(_bykcAdapter(), store: store));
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

      await tester.pumpWidget(_host(_bykcAdapter(), store: store));
      await pumpRecoveryUntil(
        tester,
        () => find.byType(UbaaMainShell).evaluate().isNotEmpty,
      );
      await _openBykc(tester);
      expect(find.widgetWithText(Card, '合成德育学院路'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    });
  });
}

void _largeView(WidgetTester tester) {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(980, 1080);
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetPhysicalSize);
}

Widget _host(FakeBridgeAdapter backend, {required LocalAccountStore store}) =>
    buildTestHost(
      backend: backend,
      initialDestination: UiDestination.study,
      localAccountStore: store,
      preferenceValues: acceptedPrivacyPreferences(),
    );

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
