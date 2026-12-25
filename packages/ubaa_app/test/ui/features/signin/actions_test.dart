import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/src/ui/features/coursework/signin_qr_sheet.dart';
import 'package:ubaa_app/ui.dart';
import 'package:ubaa_test_support/navigation.dart';
import '../../support/write_harness.dart';

final _clock = Clock.fixed(DateTime.utc(2026, 11, 26, 7));
final _sheet = find.byType(SigninQrSheet);

void main() {
  testWidgets('已签到课程使用 typed actionTarget 打开二维码且不轮询状态', (tester) async {
    await withClock(_clock, () async {
      final targets = <String>[];
      var checks = 0;
      await _mount(
        tester,
        signed: true,
        fetch: (target, _) async {
          targets.add(target);
          return '合成二维码';
        },
        check: (_) async {
          checks++;
          return true;
        },
      );
      expect(find.text('已签到'), findsOneWidget);
      expect(find.text('上课'), findsNothing);
      await tester.tap(find.byTooltip('上课二维码'));
      await tester.pumpAndSettle();
      expect(_sheet, findsOneWidget);
      expect(targets, ['synthetic-target']);
      await tester.pump(const Duration(seconds: 3));
      expect(checks, 0);
    });
  });

  for (final instant in [
    DateTime.utc(2026, 11, 26, 6, 49),
    DateTime.utc(2026, 11, 26, 9, 1),
  ]) {
    testWidgets('已签到课程在窗口外没有二维码入口（$instant）', (tester) async {
      await withClock(Clock.fixed(instant), () async {
        await _mount(tester, signed: true, fetch: (_, _) async => '合成二维码');
        expect(find.text('已签到'), findsOneWidget);
        expect(find.byTooltip('上课二维码'), findsNothing);
        expect(find.text('上课'), findsNothing);
      });
    });
  }

  testWidgets('每日课程二维码获取失败只显示固定提示且不泄露内部错误', (tester) async {
    await withClock(_clock, () async {
      var fetches = 0;
      await _mount(
        tester,
        fetch: (_, _) async {
          if (++fetches == 1) throw StateError('合成内部错误');
          return '合成二维码';
        },
      );
      await tester.tap(find.byTooltip('上课二维码'));
      await tester.pumpAndSettle();
      expect(find.text('二维码获取失败'), findsOneWidget);
      expect(find.textContaining('合成内部错误'), findsNothing);
      await tester.pump(const Duration(seconds: 2));
      expect(fetches, 1);
    });
  });

  testWidgets(
    '每日课程目标缺失或状态未知时不开二维码',
    (tester) => withClock(Clock.fixed(DateTime.utc(2026, 11, 26)), () async {
      var reads = 0;
      await _mount(
        tester,
        details: const [
          FeatureDetail(
            title: '缺失签到目标',
            presentation: SigninPresentation(
              courseId: 'public-course',
              classBeginTime: '08:00',
              classEndTime: '09:00',
              signStatus: 0,
            ),
            fields: [
              FeatureField(label: '课程 ID', value: 'legacy-target'),
              FeatureField(label: '上课状态', value: '未上课'),
            ],
          ),
          FeatureDetail(
            title: '未知签到状态',
            presentation: SigninPresentation(
              courseId: 'unknown-course',
              actionTarget: 'unknown-target',
              classBeginTime: '08:00',
              classEndTime: '09:00',
            ),
            actions: [
              SigninPerformAction(
                scheduleId: 'unknown-target',
                eligibility: ActionEligibility.unknown,
              ),
            ],
          ),
        ],
        fetch: (_, _) async {
          reads++;
          throw StateError('无可用签到目标');
        },
      );
      final button = tester.widget<FilledButton>(
        find.widgetWithText(FilledButton, '上课'),
      );
      expect(button.onPressed, isNull);
      expect(reads, 0);
    }),
  );
}

Future<void> _mount(
  WidgetTester tester, {
  required SigninCourseQrFetcher fetch,
  SigninStatusChecker? check,
  bool signed = false,
  List<FeatureDetail>? details,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      theme: UbaaTheme.light(),
      home: coordinatedShell(
        user: const UserSummary(username: 'synthetic'),
        snapshots: {
          FeatureId.signin: FeatureSnapshot(
            feature: FeatureId.signin,
            status: FeatureLoadStatus.success,
            details:
                details ??
                [
                  FeatureDetail(
                    title: '合成课程',
                    presentation: SigninPresentation(
                      courseId: 'synthetic-course',
                      actionTarget: 'synthetic-target',
                      classBeginTime: '15:00',
                      classEndTime: '17:00',
                      signStatus: signed ? 1 : 0,
                    ),
                    actions: const [
                      SigninPerformAction(
                        scheduleId: 'legacy-target',
                        eligibility: ActionEligibility.allowed,
                      ),
                    ],
                  ),
                ],
          ),
        },
        onRefresh: () async {},
        onRetryFeature: (_) async {},
        onFetchSigninQr: fetch,
        onCheckSigninStatus: check,
        onLogout: () async {},
        onLogoutAndClearAccount: () async {},
      ),
    ),
  );
  await openFeature(tester, FeatureId.signin);
  await tester.pumpAndSettle();
}
