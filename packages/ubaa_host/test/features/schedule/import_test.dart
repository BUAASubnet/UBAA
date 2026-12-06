import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_test_support/navigation.dart';
import 'package:ubaa_test_support/privacy.dart';
import 'package:ubaa_test_support/recovery.dart' as startup;
import 'package:ubaa_test_support/ubaa_test_support.dart';
import 'package:ubaa_ui/src/features/schedule/detail_view.dart';
import 'package:ubaa_ui/src/features/schedule/flow.dart';
import 'package:ubaa_ui/ubaa_ui.dart';

import '../../support/host_harness.dart';

void main() {
  testWidgets('生产宿主将课表读取和导入能力接到课表页', (tester) async {
    final accounts = await startup.widgetAccounts(tester);
    final client = FakeBridgeSessionClient()..savedSession = true;
    client.remoteCoreData[CoreSlotId.scheduleTerms] =
        const FeatureResult.success(
          details: [
            FeatureDetail(
              title: '合成学期',
              presentation: TermPresentation(
                code: 'selected',
                selected: true,
                index: 0,
              ),
            ),
          ],
        );
    const weeksResult = FeatureResult.success(
      details: [
        FeatureDetail(
          title: '合成第3周',
          presentation: WeekPresentation(
            requestTerm: 'selected',
            responseTerm: 'selected',
            number: 3,
            current: true,
            startDate: '2026-09-21',
            endDate: '2026-09-27',
          ),
        ),
      ],
    );
    client.remoteCoreData[CoreSlotId.scheduleWeeks] = weeksResult;
    client.remoteDynamicData[const ScheduleWeeksKey('selected')] = weeksResult;
    await tester.pumpWidget(
      buildTestHost(
        backend: FakeBridgeAdapter(
          openClientFactory: () => client,
          accountClientFactory: (_, _) => client,
        ),
        localAccountStore: accounts,
        preferenceValues: acceptedPrivacyPreferences(),
        initialDestination: UiDestination.study,
      ),
    );
    await accounts.settle(tester);
    await tester.pumpAndSettle();
    await openFeature(tester, FeatureId.schedule);

    final shell = tester.widget<UbaaMainShell>(find.byType(UbaaMainShell));
    final page = tester.widget<ScheduleDetailView>(
      find.byType(ScheduleDetailView),
    );
    final flow = tester.widget<ScheduleFlow>(find.byType(ScheduleFlow));
    expect(page.access, same(shell.details.scheduleAccess));
    expect(page.access.loadTerms, isNotNull, reason: 'loadTerms');
    expect(flow.loadTerms, same(page.access.loadTerms));
    expect(page.access.loadWeeks, isNotNull, reason: 'loadWeeks');
    expect(flow.loadWeeks, same(page.access.loadWeeks));
    expect(page.access.onSave, isNotNull, reason: 'onSave');
    expect(flow.onSave, same(page.access.onSave));
    expect(page.access.onCancelImport, isNotNull, reason: 'onCancelImport');
    expect(flow.onCancelImport, same(page.access.onCancelImport));

    final terms = await page.access.loadTerms!(true);
    expect(terms.details.single.title, '合成学期');
    final weeks = await page.access.loadWeeks!('selected', true);
    expect(weeks.details.single.title, '合成第3周');
    client.fetchedCoreSlots.clear();
    await page.access.onSave!('selected');
    expect(client.fetchedCoreSlots, [CoreSlotId.importedSchedule]);
    await tester.pumpWidget(const SizedBox());
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));
}
