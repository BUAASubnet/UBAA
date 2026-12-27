import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/src/ui/features/bykc/catalog_view.dart';
import 'package:ubaa_app/ubaa_app.dart' show BykcCoursesKey, ResourceStore;

void main() {
  for (final (selected, full, allowed) in [
    (false, false, true),
    (false, true, false),
    (true, false, true),
    (true, false, false),
  ]) {
    testWidgets('缓存按钮保持卡片高度且在线资格到达前不可写：$selected/$full/$allowed', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(402, 874);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final calls = <(WriteOperation, int)>[];
      final store = ResourceStore();
      addTearDown(store.dispose);
      const key = BykcCoursesKey(page: 1, size: 20, all: true);

      ReadResult<BykcCourseCatalogPage> makeResult({required bool online}) =>
          ReadResult<BykcCourseCatalogPage>(
            resolvedRoute: ConnectionMode.direct,
            pagination: const PageInfo(
              page: 1,
              size: 20,
              total: 1,
              totalPages: 1,
              hasMore: false,
            ),
            evidence: DataEvidence(
              accountId: 'synthetic',
              origin: online ? DataOrigin.online : DataOrigin.persisted,
              fetchedAt: DateTime(2026),
              complete: true,
              savedForOffline: !online,
            ),
            data: BykcCourseCatalogPage(
              complete: true,
              content: <BykcCourseCatalogItem>[
                BykcCourseCatalogItem(
                  course: BykcCourse(
                    id: 42,
                    courseName: '合成课程',
                    selected: selected,
                    status: selected
                        ? BykcCourseStatus.selected
                        : full
                        ? BykcCourseStatus.full
                        : BykcCourseStatus.available,
                    courseCurrentCount: full ? 10 : 3,
                    courseMaxCount: 10,
                    selectEligibility: !selected && allowed
                        ? ActionEligibility.allowed
                        : ActionEligibility.denied,
                    deselectEligibility: selected && allowed
                        ? ActionEligibility.allowed
                        : ActionEligibility.denied,
                  ),
                  audienceCampuses: const <String>[],
                  hasSignPoints: false,
                ),
              ],
              totalElements: 1,
              totalPages: 1,
              size: 20,
              number: 1,
            ),
          );

      Future<void> seedAndMount(bool online) async {
        store
            .dynamicSlot<ReadResult<BykcCourseCatalogPage>>(key)
            .seed(
              makeResult(online: online),
              updatedAt: DateTime(2026),
              stale: !online,
              preserveNewer: false,
            );
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: BykcCatalogView(
                store: store,
                cacheEpoch: 0,
                filters: BykcCourseFilters(),
                onWrite: (op, id, {refreshAfterWrite}) async =>
                    calls.add((op, id)),
              ),
            ),
          ),
        );
      }

      final label = selected
          ? '退选'
          : full
          ? '已满'
          : '选课';
      Finder button() => find.ancestor(
        of: find.text(label),
        matching: find.byWidgetPredicate((w) => w is ButtonStyleButton),
      );
      await seedAndMount(false);
      await tester.pump();
      expect(tester.widget<ButtonStyleButton>(button()).onPressed, isNull);
      await tester.tap(button());
      expect(calls, isEmpty);
      await seedAndMount(true);
      await tester.pumpAndSettle();
      expect(
        tester.widget<ButtonStyleButton>(button()).onPressed,
        allowed ? isNotNull : isNull,
      );
      await tester.tap(button());
      expect(
        calls,
        allowed
            ? [
                (
                  selected
                      ? WriteOperation.bykcDeselectCourse
                      : WriteOperation.bykcSelectCourse,
                  42,
                ),
              ]
            : isEmpty,
      );
    });
  }
}
