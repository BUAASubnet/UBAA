import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/platform.dart';
import 'package:ubaa_test_support/privacy.dart';
import 'package:ubaa_test_support/ubaa_test_support.dart';
import 'package:ubaa_app/ui.dart';

import '../../support/host_harness.dart';

void main() {
  testWidgets('生产宿主按学期聚合读取多学期成绩并报告增量进度', (tester) async {
    const term1 = '2025-2026-2';
    const term2 = '2026-2027-1';
    final client = FakeBridgeSessionClient(accountId: 'fixture')
      ..remoteCoreData[CoreSlotId.scheduleTerms] = const ReadResult<List<Term>>(
        resolvedRoute: ConnectionMode.direct,
        data: <Term>[
          Term(
            itemCode: term1,
            itemName: '2025-2026 春季',
            selected: false,
            itemIndex: 0,
          ),
          Term(
            itemCode: term2,
            itemName: '2026-2027 秋季',
            selected: true,
            itemIndex: 1,
          ),
        ],
      )
      ..remoteDynamicData[const GradesTermKey(
        term1,
      )] = const ReadResult<GradeData>(
        resolvedRoute: ConnectionMode.direct,
        data: GradeData(
          termCode: term1,
          grades: [
            Grade(
              courseName: '数据结构',
              courseCode: 'CS101',
              score: '92',
              termCode: term1,
            ),
          ],
        ),
      )
      ..remoteDynamicData[const GradesTermKey(
        term2,
      )] = const ReadResult<GradeData>(
        resolvedRoute: ConnectionMode.direct,
        data: GradeData(
          termCode: term2,
          grades: [
            Grade(
              courseName: '编译原理',
              courseCode: 'CS202',
              score: '95',
              termCode: term2,
            ),
          ],
        ),
      );
    await tester.pumpWidget(
      buildTestHost(
        backend: FakeBridgeAdapter(
          openClientFactory: () => client,
          accountClientFactory: (_, _) => client,
        ),
        localAccountStore: MemoryLocalAccountStore(
          initialAccount: const LocalAccount(
            id: 'fixture',
            username: 'fixture',
          ),
        ),
        preferenceValues: acceptedPrivacyPreferences(),
        credentialVault: MemoryCredentialVault(),
      ),
    );
    await tester.pumpAndSettle();
    final shell = tester.widget<UbaaMainShell>(find.byType(UbaaMainShell));
    final updates = <GradesAggregate>[];
    final aggregate = await shell.host.loadAllGrades!(true, updates.add);
    expect(aggregate.currentTermCode, term2);
    expect(aggregate.terms.map((t) => t.code), [term1, term2]);
    expect(updates, isNotEmpty);

    final slot = shell.host.store!.dynamicSlot<ReadResult<GradeData>>(
      const GradesTermKey(term1),
    );
    slot.markStale();
    client.fetchedDynamicSlots.clear();
    updates.clear();
    await shell.host.loadAllGrades!(false, updates.add);
    expect(
      updates.first.terms.first.displayData?.grades.single.courseName,
      '数据结构',
    );
    expect(client.fetchedDynamicSlots, [const GradesTermKey(term1)]);
    expect(slot.value.stale, isFalse);
  });
}
