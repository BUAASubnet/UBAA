import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_test_support/recovery.dart';

void main() {
  testWidgets('等到恢复条件满足时仍允许界面继续动画', (tester) async {
    final animation = AnimationController(
      vsync: tester,
      duration: const Duration(seconds: 1),
    )..repeat();
    try {
      await tester.pumpWidget(
        RotationTransition(turns: animation, child: const SizedBox()),
      );
      final rotation = find.byType(RotationTransition);
      await pumpRecoveryUntil(
        tester,
        () => rotation.evaluate().isNotEmpty,
        settle: false,
      );
      expect(rotation, findsOneWidget);
      expect(tester.binding.hasScheduledFrame, isTrue);
    } finally {
      animation.dispose();
    }
  });
}
