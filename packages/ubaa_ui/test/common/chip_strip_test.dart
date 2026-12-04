import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_ui/src/common/chip_strip.dart';
import 'package:ubaa_ui/src/theme.dart';

void main() {
  testWidgets('UiChipStrip 在触屏出血模式下不使用 IntrinsicHeight 且支持点击选择', (
    tester,
  ) async {
    var selected = 0;
    await tester.pumpWidget(
      MaterialApp(
        theme: UbaaTheme.light().copyWith(platform: TargetPlatform.android),
        home: Scaffold(
          body: StatefulBuilder(
            builder: (context, setState) => Padding(
              padding: UbaaTheme.pageInsets(context),
              child: UiChipStrip(
                bleed: true,
                spacing: 8,
                padding: const EdgeInsets.symmetric(vertical: 8),
                children: [
                  for (var i = 0; i < 6; i++)
                    ChoiceChip(
                      label: Text('选项$i'),
                      selected: selected == i,
                      onSelected: (_) => setState(() => selected = i),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    expect(
      find.descendant(
        of: find.byType(UiChipStrip),
        matching: find.byType(IntrinsicHeight),
      ),
      findsNothing,
    );
    await tester.tap(find.text('选项2'));
    await tester.pumpAndSettle();
    expect(selected, 2);
  });
}
