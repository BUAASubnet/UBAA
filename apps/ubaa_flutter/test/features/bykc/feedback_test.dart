import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/platform.dart';
import 'package:ubaa_app/ubaa_app.dart' show BackendException;
import 'package:ubaa_app/ui.dart';
import 'package:ubaa_flutter/main.dart';
import 'package:ubaa_test_support/navigation.dart';
import 'package:ubaa_test_support/privacy.dart';
import 'package:ubaa_test_support/recovery.dart' as startup;

import '../../support/bykc/data.dart';

final class _Refresh {
  _Refresh({this.state = 'normal'});
  final String state;
  final trace = BoyaTrace();
  final refreshedPages = <int>[];
  final refresh = Completer<void>();
  bool failRefresh = false;
  Future<void> wait(int page) async {
    refreshedPages.add(page);
    await refresh.future;
    if (failRefresh) throw const BackendException(UbaaErrorCode.networkError);
  }
}

void main() {
  testWidgets('第二页选课后更新已加载页并保留原卡片位置', (tester) async {
    final backend = _Refresh(state: 'many');
    await _open(tester, backend);
    final list = find.byType(ListView).last;
    final scrollFinder = find
        .descendant(of: list, matching: find.byType(Scrollable))
        .first;
    final card = find.widgetWithText(Card, '合成课程 22');
    await tester.scrollUntilVisible(
      card,
      350,
      scrollable: scrollFinder,
      maxScrolls: 60,
    );
    final button = find.descendant(
      of: card,
      matching: find.widgetWithText(FilledButton, '选课'),
    );
    await tester.ensureVisible(button);
    await tester.pumpAndSettle();
    final scroll = tester.state<ScrollableState>(scrollFinder);
    final offset = scroll.position.pixels;
    await tester.tap(button);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(card, findsOneWidget);
    expect(scroll.position.pixels, closeTo(offset, 1));
    backend.refresh.complete();
    await tester.pumpAndSettle();
    expect(backend.refreshedPages, [1, 2]);
    expect(scroll.mounted, isTrue);
    expect(scroll.position.pixels, closeTo(offset, 1));
    expect(
      find.descendant(
        of: card,
        matching: find.widgetWithText(OutlinedButton, '退选'),
      ),
      findsOneWidget,
    );
    expect(backend.trace.commitCalls, 1);
  });
  for (final failRefresh in [false, true]) {
    testWidgets('选课回读和刷新${failRefresh ? '失败' : '成功'}期间保留列表与位置', (tester) async {
      final backend = _Refresh()..failRefresh = failRefresh;
      await _open(tester, backend);
      final card = find.widgetWithText(Card, '合成课程 1');
      final button = find.descendant(
        of: card,
        matching: find.widgetWithText(FilledButton, '选课'),
      );
      await tester.ensureVisible(button);
      await tester.pumpAndSettle();
      final scroll = tester.state<ScrollableState>(
        find.ancestor(of: card, matching: find.byType(Scrollable)).first,
      );
      scroll.position.jumpTo(60);
      await tester.pumpAndSettle();
      final offset = scroll.position.pixels;
      await tester.tap(button);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(backend.trace.commitCalls, 1);
      expect(backend.refreshedPages.length, 1);
      expect(card, findsOneWidget);
      expect(scroll.mounted, isTrue);
      expect(scroll.position.pixels, closeTo(offset, 1));
      expect(find.byType(FriendlyErrorCard), findsNothing);
      backend.refresh.complete();
      await tester.pumpAndSettle();
      expect(card, findsOneWidget);
      expect(scroll.mounted, isTrue);
      expect(scroll.position.pixels, closeTo(offset, 1));
      expect(backend.trace.commitCalls, 1);
      if (failRefresh) {
        expect(find.byKey(const Key('resource-status-banner')), findsOneWidget);
        expect(
          tester
              .widgetList<ButtonStyleButton>(
                find.descendant(
                  of: card,
                  matching: find.byWidgetPredicate(
                    (widget) => widget is ButtonStyleButton,
                  ),
                ),
              )
              .every((button) => button.onPressed == null),
          isTrue,
        );
        backend.failRefresh = false;
        await tapVisible(tester, find.widgetWithText(TextButton, '重试'));
      }
      expect(
        find.descendant(
          of: card,
          matching: find.widgetWithText(OutlinedButton, '退选'),
        ),
        findsOneWidget,
      );
      expect(backend.trace.commitCalls, 1);
      expect(tester.takeException(), isNull);
    });
  }
}

Future<void> _open(WidgetTester tester, _Refresh backend) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(402, 874);
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetPhysicalSize);
  final accounts = await startup.widgetAccounts(
    tester,
    username: 'coursework-fixture',
  );
  await tester.pumpWidget(
    UbaaFlutterApp(
      preferenceValues: acceptedPrivacyPreferences(),
      backend: createBoyaAdapter(
        state: backend.state,
        trace: backend.trace,
        beforeRefresh: backend.wait,
      ),
      credentialVault: MemoryCredentialVault(),
      localAccountStore: accounts,
      initialDestination: UiDestination.study,
    ),
  );
  await accounts.settle(tester);
  await tester.pumpAndSettle();
  await tapVisible(tester, find.widgetWithText(Card, FeatureId.bykc.title));
}
