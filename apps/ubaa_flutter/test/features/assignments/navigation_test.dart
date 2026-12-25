import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/domain.dart' show FeatureId;
import 'package:ubaa_app/platform.dart';
import 'package:ubaa_app/src/ui/features/coursework/assignment_content.dart'
    show AssignmentCard;
import 'package:ubaa_flutter/main.dart';
import 'package:ubaa_test_support/navigation.dart';
import 'package:ubaa_test_support/privacy.dart';

import '../../support/assignments/data.dart';

void main() {
  testWidgets('真实App控制器单项返回后换搜索保留其他父作业', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(402, 874);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    Future<void> ensure(Finder finder) async {
      if (finder.evaluate().isEmpty) {
        await tester.scrollUntilVisible(
          finder,
          240,
          scrollable: find
              .byWidgetPredicate(
                (widget) =>
                    widget is Scrollable &&
                    widget.axisDirection == AxisDirection.down,
              )
              .last,
          maxScrolls: 60,
        );
      }
      await tester.ensureVisible(finder);
      await tester.pumpAndSettle();
    }

    Future<void> tap(Finder finder) async {
      await ensure(finder);
      expect(finder.hitTestable(), findsOneWidget);
      await tester.tap(finder);
      await tester.pumpAndSettle();
    }

    Future<void> search(String value) async {
      await ensure(searchField);
      await tester.enterText(searchField, value);
      FocusManager.instance.primaryFocus?.unfocus();
      await tester.pumpAndSettle();
    }

    await tester.pumpWidget(
      UbaaFlutterApp(
        preferenceValues: acceptedPrivacyPreferences(),
        backend: createCourseworkAdapter(),
        credentialVault: MemoryCredentialVault(),
      ),
    );
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byType(TextField).at(0),
      'synthetic-coursework',
    );
    await tester.enterText(find.byType(TextField).at(1), 'synthetic-password');
    FocusManager.instance.primaryFocus?.unfocus();
    await tap(find.widgetWithText(FilledButton, '登录'));
    await openFeature(tester, FeatureId.judge);
    await openQueryPanel(tester);
    await tap(find.text('显示已截止'));
    await closeQueryPanel(tester);
    await search('judge-a');
    await tap(find.byType(AssignmentCard));
    await tap(find.byTooltip('返回'));
    await search('judge-b');
    expect(searchText(tester), 'judge-b');
    await tap(find.byType(AssignmentCard));
    expect(find.textContaining('judge-b'), findsWidgets);
  });
}
