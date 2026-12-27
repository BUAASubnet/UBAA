import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/src/ui/features/bykc/catalog_view.dart';
import 'package:ubaa_app/ubaa_app.dart'
    show BackendException, BykcCourseDetailKey, BykcCoursesKey, ResourceStore;
import 'package:ubaa_app/ui.dart';
import 'package:ubaa_test_support/navigation.dart';
import 'package:ubaa_test_support/ubaa_test_support.dart';

import '../support/home_shell_harness.dart';

void main() {
  testWidgets('从详情返回时自动核对已失效的博雅目录', (tester) async {
    final key = GlobalKey<_HarnessState>();
    await tester.pumpWidget(MaterialApp(home: _Harness(key: key)));
    await tester.pumpAndSettle();
    await openFeature(tester, FeatureId.bykc);
    final state = key.currentState!;
    await tester.tap(find.text('项目0'));
    await tester.pumpAndSettle();
    state.epoch++;
    state._store.invalidateDynamicMatching('bykc');
    await tester.tap(find.byTooltip('返回'));
    await tester.pumpAndSettle();
    expect(find.text('新项目0'), findsOneWidget);
    expect(state.requestedPages.where((page) => page == 1), hasLength(2));
  });

  testWidgets('只有在线完整末页才展示已到末尾，缓存、不完整和刷新中不误报', (tester) async {
    for (final kind in ['在线末页', '在线空列表', '缓存', '不完整', '刷新中', '失败']) {
      final client = FakeBridgeSessionClient()
        ..onFetchDynamicSlot = (key, _, _) async {
          if (key is! BykcCoursesKey) return null;
          if (kind == '刷新中') {
            await Completer<void>().future;
          }
          if (kind == '失败') {
            throw const BackendException(UbaaErrorCode.networkError);
          }
          return ReadResult<BykcCourseCatalogPage>(
            resolvedRoute: ConnectionMode.direct,
            pagination: PageInfo(
              page: 1,
              size: 8,
              total: kind == '在线空列表' ? 0 : 8,
              totalPages: 1,
              hasMore: false,
            ),
            evidence: DataEvidence(
              accountId: 'synthetic',
              origin: kind == '缓存' ? DataOrigin.persisted : DataOrigin.online,
              fetchedAt: DateTime(2026),
              complete: kind != '不完整',
              savedForOffline: false,
            ),
            data: BykcCourseCatalogPage(
              complete: kind != '不完整',
              content: kind == '在线空列表'
                  ? const <BykcCourseCatalogItem>[]
                  : const <BykcCourseCatalogItem>[
                      BykcCourseCatalogItem(
                        course: BykcCourse(
                          id: 1,
                          courseName: '合成课程',
                          status: BykcCourseStatus.available,
                          selectEligibility: ActionEligibility.unknown,
                          deselectEligibility: ActionEligibility.unknown,
                        ),
                        audienceCampuses: <String>[],
                        hasSignPoints: false,
                      ),
                    ],
              totalElements: kind == '在线空列表' ? 0 : 1,
              totalPages: 1,
              size: 8,
              number: 1,
            ),
          );
        };
      final store = ResourceStore(client: client);
      addTearDown(store.dispose);
      if (kind == '缓存' || kind == '不完整' || kind == '失败' || kind == '刷新中') {
        store
            .dynamicSlot<ReadResult<BykcCourseCatalogPage>>(
              const BykcCoursesKey(page: 1, size: 8, all: true),
            )
            .seed(
              ReadResult<BykcCourseCatalogPage>(
                resolvedRoute: ConnectionMode.direct,
                pagination: const PageInfo(
                  page: 1,
                  size: 8,
                  total: 1,
                  totalPages: 1,
                  hasMore: false,
                ),
                evidence: DataEvidence(
                  accountId: 'synthetic',
                  origin: kind == '缓存'
                      ? DataOrigin.persisted
                      : DataOrigin.online,
                  fetchedAt: DateTime(2026),
                  complete: kind != '不完整',
                  savedForOffline: false,
                ),
                data: const BykcCourseCatalogPage(
                  complete: true,
                  content: <BykcCourseCatalogItem>[
                    BykcCourseCatalogItem(
                      course: BykcCourse(
                        id: 1,
                        courseName: '合成课程',
                        status: BykcCourseStatus.available,
                        selectEligibility: ActionEligibility.unknown,
                        deselectEligibility: ActionEligibility.unknown,
                      ),
                      audienceCampuses: <String>[],
                      hasSignPoints: false,
                    ),
                  ],
                  totalElements: 1,
                  totalPages: 1,
                  size: 8,
                  number: 1,
                ),
              ),
              updatedAt: DateTime(2026),
              stale: kind == '刷新中' || kind == '失败',
            );
      }
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: BykcCatalogView(
              store: store,
              cacheEpoch: 0,
              pageSize: 8,
              filters: BykcCourseFilters(),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(
        find.text('没有更多课程').hitTestable(),
        kind == '在线末页' ? findsOneWidget : findsNothing,
        reason: kind,
      );
      if (kind == '在线空列表') {
        expect(find.text('暂无博雅课程数据'), findsOneWidget, reason: kind);
      }
    }
  });

  testWidgets('滚动追加保留前页，失败显式重试，详情返回保留位置', (tester) async {
    final key = GlobalKey<_HarnessState>();
    tester.view.physicalSize = const Size(800, 500);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(platform: TargetPlatform.macOS),
        home: _Harness(key: key),
      ),
    );
    await tester.pumpAndSettle();
    await openFeature(tester, FeatureId.bykc);
    final state = key.currentState!;
    final list = find.byType(ListView).last;
    final scroll = find
        .descendant(of: list, matching: find.byType(Scrollable))
        .first;
    state.failNext = true;
    await tester.drag(list, const Offset(0, -4500));
    await tester.pumpAndSettle();
    expect(state.requestedPages.last, 2);
    expect(find.text('重试'), findsOneWidget);
    final position = tester.state<ScrollableState>(scroll).position;
    final beforeRetry = position.pixels;
    await tester.tap(find.text('重试'));
    await tester.pumpAndSettle();
    expect(state.requestedPages.where((p) => p == 2), hasLength(2));
    expect(
      tester.state<ScrollableState>(scroll).position.pixels,
      closeTo(beforeRetry, 1),
    );
    await tester.scrollUntilVisible(find.text('项目22'), 250, scrollable: scroll);
    final beforeDetail = tester.state<ScrollableState>(scroll).position.pixels;
    await tester.tap(find.text('项目22'));
    await tester.pumpAndSettle();
    expect(find.text('合成详情'), findsOneWidget);
    await tester.tap(find.byTooltip('返回'));
    await tester.pumpAndSettle();
    final restored = tester.state<ScrollableState>(scroll).position;
    expect(restored.pixels, closeTo(beforeDetail, 1));
    expect(tester.takeException(), isNull);
  });

  testWidgets('追加在途重复滚动只请求一次，清理缓存拒绝迟到追加并重新加载首页', (tester) async {
    final key = GlobalKey<_HarnessState>();
    tester.view.physicalSize = const Size(800, 500);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(platform: TargetPlatform.macOS),
        home: _Harness(key: key),
      ),
    );
    await tester.pumpAndSettle();
    await openFeature(tester, FeatureId.bykc);
    final state = key.currentState!;
    final pending = state.gate = Completer<void>();
    state.gatedPage = 2;
    final list = find.byType(ListView).last;
    await tester.drag(list, const Offset(0, -4500));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    await tester.drag(list, const Offset(0, -100));
    await tester.pump();
    expect(state.requestedPages.where((p) => p == 2), hasLength(1));

    state.invalidate();
    await tester.pump();
    pending.complete();
    await tester.pumpAndSettle();
    expect(find.text('新项目0'), findsOneWidget);
    expect(find.text('项目20'), findsNothing, reason: '迟到的旧代次不能进入新列表');
    expect(tester.takeException(), isNull);
  });
}

class _Harness extends StatefulWidget {
  const _Harness({super.key});
  @override
  State<_Harness> createState() => _HarnessState();
}

class _HarnessState extends State<_Harness> {
  final requestedPages = <int>[];
  Completer<void>? gate;
  int? gatedPage;
  bool failNext = false;
  int total = 40;
  int epoch = 0;
  int contentEpoch = 0;
  late final FakeBridgeSessionClient _client = FakeBridgeSessionClient()
    ..onFetchDynamicSlot = (key, _, _) async {
      if (key is BykcCourseDetailKey) {
        return const ReadResult<BykcCourseFullDetail>(
          resolvedRoute: ConnectionMode.direct,
          data: BykcCourseFullDetail(
            course: BykcCourseCatalogItem(
              course: BykcCourse(
                id: 23,
                courseName: '合成详情',
                status: BykcCourseStatus.available,
                selectEligibility: ActionEligibility.unknown,
                deselectEligibility: ActionEligibility.unknown,
              ),
              audienceCampuses: <String>[],
              hasSignPoints: false,
            ),
            audienceColleges: <String>[],
            audienceTerms: <String>[],
            audienceGroups: <String>[],
          ),
        );
      }
      if (key is! BykcCoursesKey) return _client.defaultDynamicValue(key);
      requestedPages.add(key.page);
      final currentEpoch = epoch;
      final waiting = gate;
      if (waiting != null && (gatedPage == null || gatedPage == key.page)) {
        gate = null;
        await waiting.future.timeout(const Duration(seconds: 5));
      }
      if (failNext) {
        failNext = false;
        throw const BackendException(UbaaErrorCode.networkError);
      }
      final start = (key.page - 1) * key.size;
      final items = <BykcCourseCatalogItem>[
        for (var i = start; i < start + key.size && i < total; i++)
          BykcCourseCatalogItem(
            course: BykcCourse(
              id: i + 1,
              courseName: '${currentEpoch == 0 ? '' : '新'}项目$i',
              status: BykcCourseStatus.available,
              selectEligibility: ActionEligibility.unknown,
              deselectEligibility: ActionEligibility.unknown,
            ),
            audienceCampuses: const <String>[],
            hasSignPoints: false,
          ),
      ];
      return ReadResult<BykcCourseCatalogPage>(
        resolvedRoute: ConnectionMode.direct,
        pagination: PageInfo(
          page: key.page,
          size: key.size,
          total: total,
          totalPages: (total / key.size).ceil(),
          hasMore: start + key.size < total,
        ),
        evidence: DataEvidence(
          accountId: 'synthetic',
          origin: DataOrigin.online,
          fetchedAt: DateTime(2026),
          complete: true,
          savedForOffline: false,
        ),
        data: BykcCourseCatalogPage(
          complete: true,
          content: items,
          totalElements: total,
          totalPages: (total / key.size).ceil(),
          size: key.size,
          number: key.page,
        ),
      );
    };
  late final ResourceStore _store = ResourceStore(client: _client);

  void invalidate() => setState(() {
    epoch++;
    contentEpoch++;
    _store.clearBusinessSlots();
  });

  @override
  void dispose() {
    _store.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ShellFixture(
    store: _store,
    initialDestination: UiDestination.study,
    businessCacheEpoch: contentEpoch,
  ).build();
}
