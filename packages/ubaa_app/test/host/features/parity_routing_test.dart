import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/src/store/resource_keys.dart';
import 'package:ubaa_app/src/store/resource_slot.dart';
import 'package:ubaa_app/src/ui/features/signin/page.dart';

void main() {
  testWidgets('签到分组只筛选当前快照，未知状态保留在总览', (tester) async {
    final slot = ResourceSlot<ReadResult<List<SigninClass>>>(
      staleTime: const Duration(minutes: 4),
      backing: ResourceBacking.memoryOnly,
    );
    addTearDown(slot.dispose);
    slot.seed(
      ReadResult<List<SigninClass>>(
        resolvedRoute: ConnectionMode.direct,
        data: [
          for (final status in [0, 1, null])
            SigninClass(
              courseId: 'course-$status',
              courseName: '合成$status',
              classBeginTime: '08:00',
              classEndTime: '09:35',
              signStatus: status,
              signinEligibility: ActionEligibility.unknown,
            ),
        ],
      ),
      updatedAt: DateTime(2026, 11, 26),
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SigninPage(slot: slot, onRefresh: () async {}),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('合成0'), findsOneWidget);
    expect(find.text('合成1'), findsOneWidget);
    expect(find.text('合成null'), findsOneWidget);

    final filters = find.byType(SegmentedButton<SigninFilter>);
    await tester.tap(find.descendant(of: filters, matching: find.text('未签到')));
    await tester.pumpAndSettle();
    expect(find.text('合成0'), findsOneWidget);
    expect(find.text('合成1'), findsNothing);
    expect(find.text('合成null'), findsNothing);

    await tester.tap(find.descendant(of: filters, matching: find.text('已签到')));
    await tester.pumpAndSettle();
    expect(find.text('合成0'), findsNothing);
    expect(find.text('合成1'), findsOneWidget);
    expect(find.text('合成null'), findsNothing);
  });
}
