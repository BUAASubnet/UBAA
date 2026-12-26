import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/src/ui/features/bykc/chosen_view.dart';
import 'package:ubaa_app/src/ui/features/bykc/course_detail_page.dart';
import 'package:ubaa_app/ubaa_app.dart'
    show BykcChosenDetailKey, CoreSlotId, ResourceStore;
import 'package:ubaa_test_support/ubaa_test_support.dart';

void main() {
  testWidgets('跨过上课时间边界重新读取资格，缓存不自动取得写资格', (tester) async {
    // 时钟给出绝对时刻，边界按北京时间（UTC+8）计算。
    var now = DateTime.utc(2026, 11, 16, 1, 59, 59);
    var detailFetches = 0;
    final course = _chosen(
      signStart: '2026-11-16 10:00:00',
      signEnd: '2026-11-16 10:01:00',
      signOutStart: '2026-11-16 11:00:00',
      signOutEnd: '2026-11-16 11:01:00',
    );
    final full = _fullDetail(42);
    final client = FakeBridgeSessionClient()
      ..onFetchDynamicSlot = (key, _, _) async {
        if (key is BykcChosenDetailKey) {
          detailFetches++;
          return ReadResult<(BykcChosenCourse?, BykcCourseFullDetail?)>(
            resolvedRoute: ConnectionMode.direct,
            data: (course, full),
          );
        }
        return null;
      };
    final store = ResourceStore(client: client, now: () => now);
    addTearDown(store.dispose);
    await withClock(Clock(() => now), () async {
      Future<void> seedDetail(bool online) async {
        store
            .dynamicSlot<
              ReadResult<(BykcChosenCourse?, BykcCourseFullDetail?)>
            >(const BykcChosenDetailKey(42))
            .seed(
              ReadResult<(BykcChosenCourse?, BykcCourseFullDetail?)>(
                resolvedRoute: ConnectionMode.direct,
                evidence: DataEvidence(
                  accountId: 'synthetic',
                  origin: online ? DataOrigin.online : DataOrigin.persisted,
                  fetchedAt: now,
                  complete: true,
                  savedForOffline: !online,
                ),
                data: (course, full),
              ),
              updatedAt: now,
              stale: !online,
              preserveNewer: false,
            );
      }

      await seedDetail(true);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: BykcChosenDetailPage(
              store: store,
              cacheEpoch: 0,
              courseId: 42,
            ),
          ),
        ),
      );
      await tester.pump();
      expect(detailFetches, 0);
      now = DateTime.utc(2026, 11, 16, 2);
      await tester.pump(const Duration(seconds: 5));
      expect(detailFetches, 1);
      await tester.pump(const Duration(seconds: 5));
      expect(detailFetches, 1);
      now = DateTime.utc(2026, 11, 16, 2, 1, 1);
      await tester.pump(const Duration(seconds: 5));
      expect(detailFetches, 2);
      now = DateTime.utc(2026, 11, 16, 3);
      await tester.pump(const Duration(seconds: 5));
      expect(detailFetches, 3);
      now = DateTime.utc(2026, 11, 16, 3, 1);
      await tester.pump(const Duration(seconds: 5));
      expect(detailFetches, 3);
      await seedDetail(false);
      await tester.pump();
      now = DateTime.utc(2026, 11, 16, 3, 1, 1);
      await tester.pump(const Duration(seconds: 5));
      expect(detailFetches, 3);
      await tester.pumpWidget(const SizedBox());
    });
  });

  testWidgets('已选列表也在上课时间边界重新读取当前列表', (tester) async {
    var now = DateTime.utc(2026, 11, 16, 2, 59, 59);
    var coreFetches = 0;
    final course = _chosen(signOut: ActionEligibility.denied);
    final client = FakeBridgeSessionClient()
      ..onFetchCoreSlot = (id, _, _) async {
        if (id == CoreSlotId.bykcChosen) {
          coreFetches++;
          return ReadResult<List<BykcChosenCourse>>(
            resolvedRoute: ConnectionMode.direct,
            data: [course],
          );
        }
        return null;
      };
    final store = ResourceStore(client: client, now: () => now);
    addTearDown(store.dispose);
    store.bykcChosen.seed(
      ReadResult<List<BykcChosenCourse>>(
        resolvedRoute: ConnectionMode.direct,
        data: [course],
      ),
      updatedAt: now,
    );
    await withClock(Clock(() => now), () async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: BykcChosenView(store: store, cacheEpoch: 0)),
        ),
      );
      await tester.pump();
      now = DateTime.utc(2026, 11, 16, 3);
      await tester.pump(const Duration(seconds: 5));
      expect(coreFetches, 1);
      await tester.pumpWidget(const SizedBox());
    });
  });

  for (final kind in BykcSignKind.values) {
    final start = kind == BykcSignKind.signIn;
    final label = start ? '上课' : '下课';
    testWidgets('$label窗口内缺少有效签到点时，已选卡片和详情保留禁用按钮', (tester) async {
      final signed = <BykcSignAction>[];
      for (final detail in [false, true]) {
        for (final missing in [true, false]) {
          signed.clear();
          var opened = 0;
          final row = _chosen(
            deselect: ActionEligibility.allowed,
            signIn: start
                ? ActionEligibility.allowed
                : ActionEligibility.denied,
            signOut: start
                ? ActionEligibility.denied
                : ActionEligibility.allowed,
            requiresCoordinates: missing,
          );
          final store = ResourceStore();
          addTearDown(store.dispose);
          if (detail) {
            store
                .dynamicSlot<
                  ReadResult<(BykcChosenCourse?, BykcCourseFullDetail?)>
                >(const BykcChosenDetailKey(42))
                .seed(
                  ReadResult<(BykcChosenCourse?, BykcCourseFullDetail?)>(
                    resolvedRoute: ConnectionMode.direct,
                    data: (row, _fullDetail(42)),
                  ),
                  updatedAt: DateTime(2026, 11, 16),
                );
          } else {
            store.bykcChosen.seed(
              ReadResult<List<BykcChosenCourse>>(
                resolvedRoute: ConnectionMode.direct,
                data: [row],
              ),
              updatedAt: DateTime(2026, 11, 16),
            );
          }
          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: detail
                    ? BykcChosenDetailPage(
                        store: store,
                        cacheEpoch: 0,
                        courseId: 42,
                        onWrite: (_, _, {refreshAfterWrite}) async =>
                            fail('不能改为退选'),
                        onSign: (action) async => signed.add(action),
                      )
                    : BykcChosenView(
                        store: store,
                        cacheEpoch: 0,
                        onWrite: (_, _, {refreshAfterWrite}) async =>
                            fail('不能改为退选'),
                        onOpenChosenDetail: (_) => opened++,
                        onSign: (action) async => signed.add(action),
                      ),
              ),
            ),
          );
          await tester.pump();
          expect(find.text('退选'), detail ? findsOneWidget : findsNothing);
          final button = find.widgetWithText(
            detail ? OutlinedButton : FilledButton,
            detail ? '博雅$label' : label,
          );
          await tester.ensureVisible(button);
          expect(tester.widget<ButtonStyleButton>(button).enabled, !missing);
          await tester.tap(button);
          await tester.pumpAndSettle();
          expect(signed.map((a) => a.kind), missing ? isEmpty : [kind]);
          expect(opened, 0);
          if (!detail) {
            await tester.tap(find.text(row.courseName));
            await tester.pumpAndSettle();
            expect(opened, 1);
          }
        }
      }
    });
  }
}

BykcChosenCourse _chosen({
  bool requiresCoordinates = false,
  ActionEligibility deselect = ActionEligibility.denied,
  ActionEligibility signIn = ActionEligibility.denied,
  ActionEligibility signOut = ActionEligibility.denied,
  String signStart = '2026-11-16 10:00:00',
  String signEnd = '2026-11-16 10:10:00',
  String signOutStart = '2026-11-16 11:00:00',
  String signOutEnd = '2026-11-16 11:10:00',
}) => BykcChosenCourse(
  id: 7,
  courseId: 42,
  courseName: '合成上课课程',
  signEligibility: signIn,
  signOutEligibility: signOut,
  deselectEligibility: deselect,
  signConfig: BykcSignConfig(
    signStartDate: signStart,
    signEndDate: signEnd,
    signOutStartDate: signOutStart,
    signOutEndDate: signOutEnd,
    signPoints: requiresCoordinates
        ? const <BykcSignPoint>[]
        : const <BykcSignPoint>[
            BykcSignPoint(lat: 40.0, lng: 116.3, radius: 50),
          ],
  ),
);

BykcCourseFullDetail _fullDetail(int id) => BykcCourseFullDetail(
  course: BykcCourseCatalogItem(
    course: BykcCourse(
      id: id,
      courseName: '合成上课课程',
      status: BykcCourseStatus.selected,
      selected: true,
      selectEligibility: ActionEligibility.denied,
      deselectEligibility: ActionEligibility.allowed,
    ),
    audienceCampuses: const <String>[],
    hasSignPoints: true,
  ),
  audienceColleges: const <String>[],
  audienceTerms: const <String>[],
  audienceGroups: const <String>[],
);
