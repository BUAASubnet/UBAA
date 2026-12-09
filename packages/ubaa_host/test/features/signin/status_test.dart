import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_platform/ubaa_platform.dart';
import 'package:ubaa_test_support/navigation.dart';
import 'package:ubaa_test_support/privacy.dart';
import 'package:ubaa_test_support/ubaa_test_support.dart';
import 'package:ubaa_ui/ubaa_ui.dart';

import '../../support/host_harness.dart';

void main() {
  testWidgets('每日课程通过宿主调用注入的扫码能力并刷新状态', (tester) {
    return withClock(Clock.fixed(DateTime.utc(2026, 11, 19, 0, 10)), () async {
      var committed = false;
      final client = FakeBridgeSessionClient(accountId: 'synthetic')
        ..onFetchCoreSlot = (id, _, _) async {
          if (id != CoreSlotId.signinToday) return const FeatureResult.empty();
          return _signinResult(committed ? 1 : 0);
        };
      client.remoteCoreData[CoreSlotId.signinToday] = _signinResult(0);
      final scanner = MemoryQrScanner(value: '合成的相机识别内容');
      await tester.pumpWidget(
        buildTestHost(
          backend: FakeBridgeAdapter(
            openClientFactory: () => client,
            accountClientFactory: (_, _) => client,
          ),
          localAccountStore: MemoryLocalAccountStore(
            initialAccount: const LocalAccount(
              id: 'synthetic',
              username: 'synthetic',
            ),
          ),
          preferenceValues: acceptedPrivacyPreferences(),
          qrScanner: scanner,
          initialDestination: UiDestination.study,
        ),
      );
      await tester.pumpAndSettle();
      await openFeature(tester, FeatureId.signin);
      await tester.pumpAndSettle();

      committed = true;
      await tester.tap(find.widgetWithText(FilledButton, '上课'));
      await tester.pumpAndSettle();
      if (find.text('课程信息与当前页面不一致，仍要继续上课签到吗？').evaluate().isNotEmpty) {
        await tester.tap(find.widgetWithText(FilledButton, '继续上课'));
        await tester.pumpAndSettle();
      }

      expect(scanner.scanCount, 1);
      final shell = tester.widget<UbaaMainShell>(find.byType(UbaaMainShell));
      final row = shell
          .reads
          .snapshotListenables[FeatureId.signin]!
          .value
          .details
          .single;
      expect((row.presentation as SigninPresentation).signStatus, 1);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  });
}

FeatureResult _signinResult(int signStatus) => FeatureResult.success(
  details: [
    FeatureDetail(
      title: '合成课程',
      presentation: SigninPresentation(
        courseId: '1',
        actionTarget: '1',
        classBeginTime: '08:00',
        classEndTime: '09:40',
        signStatus: signStatus,
      ),
      actions: [
        SigninPerformAction(
          scheduleId: '1',
          eligibility: signStatus == 1
              ? ActionEligibility.denied
              : ActionEligibility.allowed,
        ),
      ],
    ),
  ],
);
