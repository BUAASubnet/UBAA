import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_platform/ubaa_platform.dart';
import 'package:ubaa_test_support/ubaa_test_support.dart';

import '../../support/host_harness.dart';

const _account = 'b1b2c3d4e5f678901234567890abcdef';

FeatureResult _course(String title) => FeatureResult.success(
  summary: '1 门课程',
  evidence: DataEvidence(
    accountId: _account,
    origin: DataOrigin.online,
    fetchedAt: DateTime.now(),
    complete: true,
    savedForOffline: true,
    scopeDate: homeDateKey(homeCampusTime(DateTime.now())),
  ),
  details: [
    FeatureDetail(
      title: title,
      presentation: const TodayCoursePresentation(
        time: '10:00-11:35',
        place: '合成教室',
      ),
    ),
  ],
);

void main() {
  testWidgets('首页下拉期间保留原课程，强制重读今日课表和待办来源后更新课程', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    final client = FakeBridgeSessionClient(accountId: _account)
      ..savedSession = true
      ..remoteCoreData[CoreSlotId.scheduleToday] = _course('合成原课程');
    await tester.pumpWidget(
      buildTestHost(
        backend: FakeBridgeAdapter(
          openClientFactory: () => client,
          accountClientFactory: (_, _) => client,
        ),
        localAccountStore: MemoryLocalAccountStore(
          initialAccount: const LocalAccount(id: _account, username: '合成账号'),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('合成原课程'), findsOneWidget);
    final gate = AsyncPause();
    final forced = <CoreSlotId>[];
    client.onFetchCoreSlot = (id, force, _) async {
      if (force) forced.add(id);
      if (id == CoreSlotId.scheduleToday) {
        await gate.pause();
        return _course('合成新课程');
      }
      return null;
    };
    await tester.drag(
      find.byKey(const ValueKey('home-scroll')),
      const Offset(0, 450),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(
      forced,
      containsAll([
        CoreSlotId.scheduleToday,
        CoreSlotId.exams,
        CoreSlotId.spocAssignments,
      ]),
    );
    expect(find.text('合成原课程'), findsOneWidget);
    expect(find.byKey(const ValueKey('home-schedule-skeleton')), findsNothing);
    gate.release();
    await tester.pumpAndSettle();
    expect(find.text('合成原课程'), findsNothing);
    expect(find.text('合成新课程'), findsOneWidget);
  });
}
