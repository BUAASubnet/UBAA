import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

Finder fixtureCgyyTextField(String label) => find.byWidgetPredicate(
  (widget) =>
      widget is TextField &&
      widget.decoration?.labelText?.contains(label) == true,
  description: 'label 含“$label”的场馆表单输入框',
);

Future<void> fixtureFillCgyyForm(
  WidgetTester tester, {
  required String joiners,
}) async {
  for (final item in {
    '联系电话': 'phone-placeholder',
    '预约主题': '课程讨论',
    '用途编号': '2',
    '参与人数': '3',
    '活动内容': '讨论',
    '参与人说明': joiners,
  }.entries) {
    if (item.key == '用途编号') {
      final purpose = find.byWidgetPredicate(
        (w) => w is InputDecorator && w.decoration.labelText == '活动类型',
      );
      await tester.ensureVisible(purpose);
      await tester.tap(purpose);
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(ListTile, '合成用途'));
      await tester.pumpAndSettle();
      continue;
    }
    await tester.ensureVisible(fixtureCgyyTextField(item.key));
    await tester.enterText(fixtureCgyyTextField(item.key), item.value);
    await tester.pumpAndSettle();
  }
}
