import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_ui/src/features/bykc/chosen_card.dart';

void main() {
  for (final points in [true, false, null]) {
    testWidgets('已选缓存展示保留自主上课标签且不附带动作：$points', (tester) async {
      final course = BykcChosenPresentation(
        recordId: 1,
        courseId: 2,
        courseName: '合成课程',
        hasSignPoints: points,
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: BykcChosenCard(course: course, onTap: null)),
        ),
      );
      expect(find.text('自主上课'), points == true ? findsOneWidget : findsNothing);
    });
  }
}
