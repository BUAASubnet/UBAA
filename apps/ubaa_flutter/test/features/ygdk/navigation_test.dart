import 'package:ubaa_test_support/privacy.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_flutter/main.dart';
import 'package:ubaa_platform/ubaa_platform.dart';
import 'package:ubaa_ui/ubaa_ui.dart';
import 'package:ubaa_test_support/navigation.dart';
import 'package:ubaa_test_support/ubaa_test_support.dart';

import '../../support/ygdk/backend.dart';

void main() {
  testWidgets('阳光仅进入可见页面后补记录，隐藏后刷新不自动追加查询', (tester) async {
    final backend = await _mount(tester);
    expect(backend.queries, isEmpty);
    await tapVisible(tester, find.widgetWithText(Card, FeatureId.ygdk.title));
    expect(backend.queries, hasLength(1));
    expect(find.text('合成运动记录 1'), findsOneWidget);
    await tapVisible(tester, find.byTooltip('返回'));
    final shell = tester.widget<UbaaMainShell>(find.byType(UbaaMainShell));
    await shell.reads.onRefresh();
    await tester.pumpAndSettle();
    expect(backend.queries, hasLength(1));
  });
  testWidgets('阳光加载更多追加记录，向上滚动仍保留首批记录', (tester) async {
    final backend = await _mount(tester, state: 'many');
    await tapVisible(tester, find.widgetWithText(Card, FeatureId.ygdk.title));
    final scroll = find
        .descendant(
          of: find.byType(CustomScrollView).last,
          matching: find.byType(Scrollable),
        )
        .first;
    await tester.scrollUntilVisible(
      find.text('加载更多'),
      300,
      scrollable: scroll,
      maxScrolls: 40,
    );
    await tapVisible(tester, find.text('加载更多'));
    expect(backend.queries.last.page, 2);
    await tester.scrollUntilVisible(
      find.text('合成运动记录 40'),
      300,
      scrollable: scroll,
      maxScrolls: 40,
    );
    expect(find.text('合成运动记录 40'), findsOneWidget);
    await tester.drag(scroll, const Offset(0, 30000));
    await tester.pumpAndSettle();
    expect(find.text('合成运动记录 1'), findsOneWidget);
  });
}

Future<SportsBackend> _mount(
  WidgetTester tester, {
  String state = 'normal',
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(402, 874);
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetPhysicalSize);
  final backend = SportsBackend(state: state);
  await tester.pumpWidget(
    UbaaFlutterApp(
      preferenceValues: acceptedPrivacyPreferences(),
      backend: backend,
      localAccountStore: MemoryLocalAccountStore(
        initialAccount: const LocalAccount(
          id: 'synthetic',
          username: 'synthetic',
        ),
      ),
      credentialVault: MemoryCredentialVault(),
      media: UbaaHostMedia(
        photoPicker: MemoryPhotoPicker(),
        permissionGateway: MemoryPermissionGateway(),
      ),
      initialDestination: UiDestination.campus,
    ),
  );
  await tester.pumpAndSettle();
  return backend;
}
