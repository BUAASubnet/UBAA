import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_ui/src/features/coursework/signin_qr_sheet.dart';
import 'package:ubaa_ui/ubaa_ui.dart';
import '../support/navigation.dart';
import '../support/write_harness.dart';

void _registerInitialWriteTests() {
  testWidgets('博雅上课下课选课一点即完成，退选先弹窗确认', (tester) async {
    final snapshots = <FeatureId, FeatureSnapshot>{
      for (final feature in FeatureId.values)
        feature: FeatureSnapshot(
          feature: feature,
          status: FeatureLoadStatus.success,
          summary: '已加载',
          details: feature == FeatureId.bykc
              ? const <FeatureDetail>[
                  FeatureDetail(
                    title: '课程',
                    fields: <FeatureField>[
                      FeatureField(label: '课程 ID', value: '42'),
                    ],
                    actions: <FeatureAction>[
                      BykcSelectAction(
                        courseId: 42,
                        eligibility: ActionEligibility.allowed,
                      ),
                      BykcDeselectAction(
                        courseId: 42,
                        eligibility: ActionEligibility.allowed,
                      ),
                      BykcSignAction(
                        courseId: 42,
                        kind: BykcSignKind.signIn,
                        eligibility: ActionEligibility.allowed,
                        requiresCoordinates: false,
                      ),
                      BykcSignAction(
                        courseId: 42,
                        kind: BykcSignKind.signOut,
                        eligibility: ActionEligibility.allowed,
                        requiresCoordinates: true,
                      ),
                    ],
                  ),
                ]
              : const <FeatureDetail>[],
        ),
    };
    var selectCalls = 0;
    var deselectCalls = 0;
    var signCalls = 0;
    final signTypes = <int>[];
    var completedCalls = 0;
    await tester.pumpWidget(
      MaterialApp(
        theme: UbaaTheme.light(),
        home: coordinatedShell(
          user: const UserSummary(username: 'student'),
          snapshots: snapshots,
          onRefresh: () async {},
          onRetryFeature: (_) async {},
          onBykcCourseAction: (operation, courseId) async {
            expect(courseId, 42);
            if (operation == WriteOperation.bykcSelectCourse) {
              selectCalls++;
            } else {
              expect(operation, WriteOperation.bykcDeselectCourse);
              deselectCalls++;
            }
            return ActionResult(
              operation: operation,
              success: true,
              message: operation == WriteOperation.bykcDeselectCourse
                  ? '退选结果已提交，请刷新已选课程确认'
                  : '已提交，请刷新已选课程确认',
            );
          },
          onBykcSign: (action, {double? lat, double? lng}) async {
            signCalls++;
            expect(action.courseId, 42);
            signTypes.add(action.signType);
            expect(action.signType, anyOf(1, 2));
            return const ActionResult(
              operation: WriteOperation.bykcSignCourse,
              success: true,
              message: '已提交，请刷新已选课程确认',
            );
          },
          onWriteCompleted: (operation, _) async {
            expect(operation, WriteOperation.bykcSignCourse);
            completedCalls++;
          },
          onLogout: () async {},
          onLogoutAndClearAccount: () async {},
        ),
      ),
    );
    await openFeature(tester, FeatureId.bykc);
    await tester.pumpAndSettle();
    await tester.tap(find.text('博雅上课'));
    await tester.pumpAndSettle();
    expect(signCalls, 1);
    expect(signTypes, <int>[1]);
    expect(find.text('确认博雅上课'), findsNothing);
    await tester.tap(find.text('博雅下课'));
    await tester.pumpAndSettle();
    expect(signCalls, 2);
    expect(signTypes, <int>[1, 2]);
    expect(completedCalls, 2);
    await tester.tap(find.text('选课'));
    await tester.pumpAndSettle();
    expect(selectCalls, 1);
    expect(find.text('确认博雅选课'), findsNothing);

    await tester.tap(find.text('退选'));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsOneWidget);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(deselectCalls, 0);
    await tester.tap(find.text('退选'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('确认退选'));
    await tester.pumpAndSettle();
    expect(deselectCalls, 1);
    expect(find.text('确认博雅退选'), findsNothing);
  });

  testWidgets(
    '每日课程读取二维码目标，不使用旧 typed 写入目标',
    (tester) =>
        withClock(Clock.fixed(DateTime.utc(2026, 10, 29, 0, 10)), () async {
          const expectedAction = SigninPerformAction(
            scheduleId: 'schedule-7',
            eligibility: ActionEligibility.allowed,
          );
          final snapshots = _signinSnapshots(expectedAction);
          var writeCalls = 0;
          final reads = <String>[];
          await tester.pumpWidget(
            MaterialApp(
              theme: UbaaTheme.light(),
              home: coordinatedShell(
                user: const UserSummary(username: 'student'),
                snapshots: snapshots,
                onRefresh: () async {},
                onRetryFeature: (_) async {},
                onFetchSigninQr: (target, _) async {
                  reads.add(target);
                  return '合成二维码';
                },
                onScanSignin: (_, __) async {
                  writeCalls++;
                  throw StateError('二维码入口不应提交写入');
                },
                onLogout: () async {},
                onLogoutAndClearAccount: () async {},
              ),
            ),
          );
          await tester.tap(find.byIcon(UiDestination.study.icon));
          await tester.pumpAndSettle();
          await openFeature(tester, FeatureId.signin);
          await tester.pumpAndSettle();
          await tester.tap(find.byTooltip('上课二维码'));
          await tester.pumpAndSettle();
          expect(writeCalls, 0);
          expect(reads, ['qr-target']);
        }),
  );

  testWidgets(
    '每日课程点二维码打开面板且不触发写入',
    (tester) =>
        withClock(Clock.fixed(DateTime.utc(2026, 10, 29, 0, 10)), () async {
          final snapshots = _signinSnapshots(
            const SigninPerformAction(
              scheduleId: 'schedule-7',
              eligibility: ActionEligibility.allowed,
            ),
          );
          var writeCalls = 0;
          final reads = <(String, Duration)>[];
          await tester.pumpWidget(
            MaterialApp(
              theme: UbaaTheme.light(),
              home: coordinatedShell(
                user: const UserSummary(username: 'student'),
                snapshots: snapshots,
                onRefresh: () async {},
                onRetryFeature: (_) async {},
                onFetchSigninQr: (scheduleId, offset) async {
                  reads.add((scheduleId, offset));
                  return '合成二维码';
                },
                onScanSignin: (_, __) async {
                  writeCalls++;
                  throw StateError('二维码入口不应提交写入');
                },
                onLogout: () async {},
                onLogoutAndClearAccount: () async {},
              ),
            ),
          );
          await tester.tap(find.byIcon(UiDestination.study.icon));
          await tester.pumpAndSettle();
          await openFeature(tester, FeatureId.signin);
          await tester.pumpAndSettle();
          await tester.tap(find.byTooltip('上课二维码'));
          await tester.pumpAndSettle();
          expect(find.byType(SigninQrSheet), findsWidgets);
          expect(reads, [('qr-target', Duration.zero)]);
          expect(writeCalls, 0);
          await tester.pumpWidget(const SizedBox());
        }),
  );
}

Map<FeatureId, FeatureSnapshot> _signinSnapshots(SigninPerformAction action) =>
    {
      FeatureId.signin: FeatureSnapshot(
        feature: FeatureId.signin,
        status: FeatureLoadStatus.success,
        details: [
          FeatureDetail(
            title: '每日课程',
            presentation: const SigninPresentation(
              courseId: '展示课程编号',
              actionTarget: 'qr-target',
              classBeginTime: '08:00',
              classEndTime: '09:40',
              signStatus: 0,
            ),
            fields: const [
              FeatureField(label: '课程 ID', value: '误导目标'),
              FeatureField(label: '上课状态', value: '已上课'),
            ],
            actions: [action],
          ),
        ],
      ),
    };

void main() {
  _registerInitialWriteTests();
}
