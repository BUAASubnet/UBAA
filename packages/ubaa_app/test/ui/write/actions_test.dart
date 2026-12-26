import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/src/ui/features/bykc/page.dart' show BykcTab;
import 'package:ubaa_app/src/ui/features/coursework/signin_qr_sheet.dart';
import 'package:ubaa_app/ubaa_app.dart'
    show BykcChosenDetailKey, BykcCoursesKey, CoreSlotId, ResourceStore;
import 'package:ubaa_app/ui.dart';
import 'package:ubaa_test_support/navigation.dart';
import 'package:ubaa_test_support/ubaa_test_support.dart';

import '../support/write_harness.dart';

void _registerInitialWriteTests() {
  testWidgets('博雅上课下课选课一点即完成，退选先弹窗确认', (tester) async {
    const chosenCourse = BykcChosenCourse(
      id: 901,
      courseId: 42,
      courseName: '课程',
      signEligibility: ActionEligibility.allowed,
      signOutEligibility: ActionEligibility.allowed,
      deselectEligibility: ActionEligibility.allowed,
      signConfig: BykcSignConfig(
        signPoints: <BykcSignPoint>[
          BykcSignPoint(lat: 40.0, lng: 116.3, radius: 50),
        ],
      ),
    );
    const fullDetail = BykcCourseFullDetail(
      course: BykcCourseCatalogItem(
        course: BykcCourse(
          id: 42,
          courseName: '课程',
          status: BykcCourseStatus.selected,
          selected: true,
          selectEligibility: ActionEligibility.denied,
          deselectEligibility: ActionEligibility.allowed,
        ),
        audienceCampuses: <String>[],
        hasSignPoints: true,
      ),
      audienceColleges: <String>[],
      audienceTerms: <String>[],
      audienceGroups: <String>[],
    );
    final client = FakeBridgeSessionClient()
      ..remoteDynamicData[const BykcCoursesKey(
        page: 1,
        size: 20,
        all: true,
      )] = const ReadResult<BykcCourseCatalogPage>(
        resolvedRoute: ConnectionMode.direct,
        pagination: PageInfo(page: 1, size: 20, total: 1, totalPages: 1),
        data: BykcCourseCatalogPage(
          complete: true,
          content: <BykcCourseCatalogItem>[
            BykcCourseCatalogItem(
              course: BykcCourse(
                id: 42,
                courseName: '课程',
                status: BykcCourseStatus.available,
                selected: false,
                selectEligibility: ActionEligibility.allowed,
                deselectEligibility: ActionEligibility.denied,
              ),
              audienceCampuses: <String>[],
              hasSignPoints: true,
            ),
          ],
          totalElements: 1,
          totalPages: 1,
          size: 20,
          number: 1,
        ),
      )
      ..remoteCoreData[CoreSlotId.bykcChosen] =
          const ReadResult<List<BykcChosenCourse>>(
            resolvedRoute: ConnectionMode.direct,
            data: <BykcChosenCourse>[chosenCourse],
          )
      ..remoteDynamicData[const BykcChosenDetailKey(
        42,
      )] = const ReadResult<(BykcChosenCourse?, BykcCourseFullDetail?)>(
        resolvedRoute: ConnectionMode.direct,
        data: (chosenCourse, fullDetail),
      );
    final store = ResourceStore(client: client);
    addTearDown(store.dispose);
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
          store: store,
          snapshots: const {},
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
          onBykcSign: (action) async {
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
          onWriteCompleted: (operation) async {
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
    await tester.tap(find.widgetWithText(FilledButton, '选课'));
    await tester.pumpAndSettle();
    expect(selectCalls, 1);
    expect(find.text('确认博雅选课'), findsNothing);

    await tester.tap(
      find.descendant(
        of: find.byType(SegmentedButton<BykcTab>),
        matching: find.text('已选'),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(Card, '课程'));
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
    '每日课程点二维码打开面板且不触发写入',
    (tester) =>
        withClock(Clock.fixed(DateTime.utc(2026, 10, 29, 0, 10)), () async {
          final store = ResourceStore();
          addTearDown(store.dispose);
          store.signinToday.seed(
            const ReadResult<List<SigninClass>>(
              resolvedRoute: ConnectionMode.direct,
              data: [
                SigninClass(
                  courseId: '展示课程编号',
                  courseName: '每日课程',
                  signinTarget: 'qr-target',
                  classBeginTime: '08:00',
                  classEndTime: '09:40',
                  signStatus: 0,
                  signinEligibility: ActionEligibility.allowed,
                ),
              ],
            ),
            updatedAt: clock.now(),
          );
          var writeCalls = 0;
          final reads = <(String, Duration)>[];
          await tester.pumpWidget(
            MaterialApp(
              theme: UbaaTheme.light(),
              home: coordinatedShell(
                user: const UserSummary(username: 'student'),
                store: store,
                snapshots: const {},
                onRefresh: () async {},
                onRetryFeature: (_) async {},
                onFetchSigninQr: (scheduleId, offset) async {
                  reads.add((scheduleId, offset));
                  return '合成二维码';
                },
                onScanSignin: (_, _) async {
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

void main() {
  _registerInitialWriteTests();
}
