import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/ui.dart';
import 'package:ubaa_app/src/ui/features/libbook/reservation_flow.dart';
import 'package:ubaa_test_support/navigation.dart';
import '../../support/home_shell_harness.dart';

void main() {
  testWidgets('分区刷新期间不使用缓存日期查询座位，刷新成功后使用新日程', (tester) async {
    final queries = <FeatureQuery>[];
    await tester.pumpWidget(_schedulePage(FeatureLoadStatus.loading, queries));
    await tester.pump();
    expect(queries, isEmpty);

    await tester.pumpWidget(_schedulePage(FeatureLoadStatus.success, queries));
    await tester.pumpAndSettle();
    expect(queries, hasLength(1));
    expect(queries.single.view, FeatureQueryView.libbookSeats);
    expect(queries.single.date, DateTime(2026, 11, 16));
    expect(queries.single.segment, 'current-slot');
  });

  testWidgets('分区刷新失败后保留缓存日程但不自动查询旧日期座位', (tester) async {
    final queries = <FeatureQuery>[];
    await tester.pumpWidget(_schedulePage(FeatureLoadStatus.stale, queries));
    await tester.pumpAndSettle();
    expect(queries, isEmpty);
  });

  testWidgets('图书馆已保存座位在恢复期间仍可阅读且不能准备预约', (tester) async {
    await tester.pumpWidget(_page(FeatureLoadStatus.stale));
    await tester.pumpAndSettle();
    await openFeature(tester, FeatureId.libbook);
    expect(find.text('合成座位甲'), findsOneWidget);
    expect(find.text('资格未确认'), findsNothing);
    expect(find.text('预约此座位'), findsNothing);
    await tester.pumpWidget(_page(FeatureLoadStatus.loading));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('合成座位甲'), findsOneWidget);
    expect(find.text('预约此座位'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('图书馆座位退出再进后仍可选择校区、楼层与分区，切到预约记录清除楼馆选择', (tester) async {
    final notifier = ValueNotifier<FeatureSnapshot>(
      const FeatureSnapshot(feature: FeatureId.libbook),
    );
    addTearDown(notifier.dispose);
    var revision = 0;
    final queries = <FeatureQuery>[];

    void respond(FeatureQuery query, {bool recordQuery = true}) {
      queries.add(query);
      revision++;
      final details = switch (query.view) {
        FeatureQueryView.summary => [
          const FeatureDetail(
            title: '学院路校区图书馆',
            space: LibbookLibraryRecord(
              id: 'lib1',
              name: '学院路校区图书馆',
              queryDate: '2026-12-22',
              freeNum: 2,
              totalNum: 4,
              storeys: [
                LibbookStoreyPresentation(
                  id: 'f1',
                  name: '一层',
                  freeNum: 1,
                  totalNum: 2,
                ),
                LibbookStoreyPresentation(
                  id: 'f2',
                  name: '二层',
                  freeNum: 1,
                  totalNum: 2,
                ),
              ],
            ),
          ),
          const FeatureDetail(
            title: '沙河校区图书馆',
            space: LibbookLibraryRecord(
              id: 'lib2',
              name: '沙河校区图书馆',
              queryDate: '2026-12-22',
              freeNum: 3,
              totalNum: 5,
              storeys: [
                LibbookStoreyPresentation(
                  id: 'sf1',
                  name: '东区一层',
                  freeNum: 3,
                  totalNum: 5,
                ),
              ],
            ),
          ),
        ],
        FeatureQueryView.libbookAreas => [
          FeatureDetail(
            title: '${query.premisesId}-${query.storeyId}-区A',
            space: LibbookAreaRecord(
              id: 'area-${query.premisesId}-${query.storeyId}',
              name: '自习区',
              areaName: '自习区',
              premisesId: query.premisesId ?? 'lib1',
              storeyId: query.storeyId ?? 'f1',
              queryDate: '2026-12-22',
              freeNum: 1,
              totalNum: 2,
            ),
          ),
        ],
        FeatureQueryView.libbookAreaDetail => [
          FeatureDetail(
            title: '自习区',
            space: LibbookAreaScheduleRecord(
              id: query.areaId ?? 'area-lib1-f1',
              name: '自习区',
              days: const [
                LibbookDaySchedulePresentation(
                  bookStart: '00:00',
                  bookEnd: '23:59',
                  bookClose: '23:59',
                  day: '2026-12-22',
                  timeSlots: [
                    LibbookTimeSlotPresentation(
                      id: 'slot1',
                      start: '08:00',
                      end: '22:00',
                      label: '全天',
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
        FeatureQueryView.libbookSeats => [
          FeatureDetail(
            title: '001',
            space: LibbookSeatRecord(
              id: 'seat-1',
              name: '001',
              number: '001',
              status: 1,
              statusName: '空闲',
              areaId: query.areaId ?? 'area-lib1-f1',
              queryDate: '2026-12-22',
              segment: query.segment ?? 'slot1',
              startTime: query.startTime ?? '08:00',
              endTime: query.endTime ?? '22:00',
            ),
          ),
        ],
        FeatureQueryView.libbookBookings => const <FeatureDetail>[],
        _ => const <FeatureDetail>[],
      };
      notifier.value = FeatureSnapshot(
        feature: FeatureId.libbook,
        status: details.isEmpty
            ? FeatureLoadStatus.empty
            : FeatureLoadStatus.success,
        readContext: FeatureReadContext(
          requestRevision: revision,
          query: recordQuery ? query : null,
        ),
        details: details,
      );
    }

    await tester.pumpWidget(
      MaterialApp(
        home: ShellFixture(
          initialDestination: UiDestination.campus,
          snapshots: resolvedHomeSnapshots({FeatureId.libbook: notifier.value}),
          snapshotListenables: {FeatureId.libbook: notifier},
          onRetryFeature: (feature) async {
            if (feature == FeatureId.libbook) {
              respond(const FeatureQuery(), recordQuery: false);
            }
          },
          onFeatureQuery: (feature, query) async {
            if (feature == FeatureId.libbook) respond(query);
          },
        ).build(),
      ),
    );
    await tester.pumpAndSettle();

    // 首次进入并加载完整级联链：summary -> areas -> areaDetail -> seats。
    await openFeature(tester, FeatureId.libbook);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('libbook-library')), findsOneWidget);
    expect(find.text('一层 · 空 1/2'), findsOneWidget);
    expect(find.text('二层 · 空 1/2'), findsOneWidget);
    expect(find.text('自习区 · 空 1/2'), findsOneWidget);
    expect(find.text('001'), findsOneWidget);

    // 退出后再次进入，校区、楼层、分区与座位应全部可用。
    await tester.tap(find.byTooltip('返回'));
    await tester.pumpAndSettle();
    await openFeature(tester, FeatureId.libbook);
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('libbook-library')), findsOneWidget);
    expect(find.text('一层 · 空 1/2'), findsOneWidget);
    expect(find.text('二层 · 空 1/2'), findsOneWidget);
    expect(find.text('自习区 · 空 1/2'), findsOneWidget);
    expect(find.text('001'), findsOneWidget);

    // 再次进入后切换楼层。
    queries.clear();
    await tester.tap(find.text('二层 · 空 1/2'));
    await tester.pumpAndSettle();
    expect(
      queries.any(
        (q) =>
            q.view == FeatureQueryView.libbookAreas &&
            q.premisesId == 'lib1' &&
            q.storeyId == 'f2',
      ),
      isTrue,
    );

    // 再次进入后切换顶栏校区。
    queries.clear();
    await tester.tap(find.byKey(const ValueKey('libbook-library')));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(CheckedPopupMenuItem<String>, '沙河'));
    await tester.pumpAndSettle();
    expect(
      queries.any(
        (q) =>
            q.view == FeatureQueryView.libbookAreas &&
            q.premisesId == 'lib2' &&
            q.storeyId == 'sf1',
      ),
      isTrue,
    );
    expect(find.text('东区一层 · 空 3/5'), findsOneWidget);

    // 切到“我的预约”时顶栏不再残留楼馆选择。
    await tester.tap(find.text('我的预约'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('libbook-library')), findsNothing);
  });
}

Widget _schedulePage(FeatureLoadStatus status, List<FeatureQuery> queries) {
  final online = status == FeatureLoadStatus.success;
  final query = FeatureQuery(
    view: FeatureQueryView.libbookAreaDetail,
    areaId: 'a1',
    date: DateTime(2026, 11, 16),
  );
  return MaterialApp(
    home: Scaffold(
      body: LibbookReservationFlow(
        cacheEpoch: 0,
        query: query,
        fallback: const SizedBox(),
        onQuery: (query) async => queries.add(query),
        snapshot: FeatureSnapshot(
          feature: FeatureId.libbook,
          status: status,
          error: status == FeatureLoadStatus.stale
              ? const UiError(
                  code: UbaaErrorCode.networkError,
                  title: '读取失败',
                  message: '合成网络错误',
                )
              : null,
          readContext: FeatureReadContext(requestRevision: 1, query: query),
          evidence: DataEvidence(
            accountId: 'synthetic',
            origin: online ? DataOrigin.online : DataOrigin.persisted,
            fetchedAt: DateTime(2026, 11, online ? 16 : 14),
            complete: true,
            savedForOffline: true,
          ),
          details: [
            FeatureDetail(
              title: '合成分区',
              space: LibbookAreaScheduleRecord(
                id: 'a1',
                name: '合成分区',
                days: [
                  LibbookDaySchedulePresentation(
                    bookStart: '00:00',
                    bookEnd: '23:59',
                    bookClose: '23:59',
                    day: online ? '2026-11-16' : '2026-11-14',
                    timeSlots: [
                      LibbookTimeSlotPresentation(
                        id: online ? 'current-slot' : 'old-slot',
                        start: '08:00',
                        end: '23:00',
                        label: '全天',
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    ),
  );
}

Widget _page(FeatureLoadStatus status) => MaterialApp(
  home: ShellFixture(
    initialDestination: UiDestination.campus,
    snapshots: {
      for (final feature in FeatureId.values)
        feature: FeatureSnapshot(
          feature: feature,
          status: feature == FeatureId.libbook
              ? status
              : FeatureLoadStatus.success,
          readContext: feature == FeatureId.libbook
              ? FeatureReadContext(
                  requestRevision: 1,
                  query: FeatureQuery(
                    view: FeatureQueryView.libbookSeats,
                    areaId: 'a1',
                    date: DateTime(2026, 9, 22),
                    segment: 'segment',
                    startTime: '08:00',
                    endTime: '09:00',
                  ),
                )
              : null,
          evidence: feature == FeatureId.libbook
              ? DataEvidence(
                  accountId: 'synthetic',
                  origin: DataOrigin.persisted,
                  fetchedAt: DateTime(2026, 9, 22),
                  complete: true,
                  savedForOffline: true,
                  scopeDate: '2026-09-22',
                )
              : null,
          details: feature == FeatureId.libbook
              ? [
                  FeatureDetail(
                    title: '合成座位甲',
                    space: LibbookSeatRecord(
                      id: 's1',
                      name: '合成座位甲',
                      number: '',
                      status: 1,
                      statusName: '空闲',
                      areaId: 'a1',
                      queryDate: '2026-09-22',
                      segment: 'segment',
                      startTime: '08:00',
                      endTime: '09:00',
                    ),
                  ),
                ]
              : const [],
        ),
    },
  ).build(),
);
