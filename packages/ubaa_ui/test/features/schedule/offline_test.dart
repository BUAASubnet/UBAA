import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_ui/ubaa_ui.dart';
import '../../support/navigation.dart';
import '../../support/home_shell_harness.dart';

void main() {
  for (final status in [FeatureLoadStatus.loading, FeatureLoadStatus.stale]) {
    testWidgets('$status离线学期已确定时直接进入已保存周课表', (tester) async {
      final queries = <FeatureQuery>[];
      await _mountSchedule(tester, queries, status: status);
      await openFeature(
        tester,
        FeatureId.schedule,
        settle: status != FeatureLoadStatus.loading,
      );
      expect(queries.map((q) => q.view), [
        FeatureQueryView.scheduleTerms,
        FeatureQueryView.scheduleWeeks,
        FeatureQueryView.scheduleWeek,
      ]);
      expect(queries.last.term, 'term');
      expect(queries.last.week, 4);
      expect(find.text('合成已保存课程'), findsOneWidget);
      expect(find.text('第 4 周'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('部分离线学期索引不能自动选为当前学期', (tester) async {
    final queries = <FeatureQuery>[];
    await _mountSchedule(
      tester,
      queries,
      status: FeatureLoadStatus.stale,
      complete: false,
    );
    await openFeature(tester, FeatureId.schedule);
    expect(queries.map((q) => q.view), [FeatureQueryView.scheduleTerms]);
  });

  for (final mode in ['same', 'changed', 'failure']) {
    testWidgets('在线学期核对未返回先展示缓存周课表，返回结果=$mode', (tester) async {
      final queries = <FeatureQuery>[];
      final online = Completer<FeatureResult>();
      await _mountSchedule(
        tester,
        queries,
        status: FeatureLoadStatus.loading,
        termsStatus: FeatureLoadStatus.loading,
        loadTerms: (_) => online.future,
      );
      await openFeature(tester, FeatureId.schedule, settle: false);
      for (var i = 0; i < 6; i++) {
        await tester.pump();
      }
      expect(queries.map((q) => q.view), [
        FeatureQueryView.scheduleTerms,
        FeatureQueryView.scheduleWeeks,
        FeatureQueryView.scheduleWeek,
      ]);
      expect(find.text('合成已保存课程'), findsOneWidget);
      online.complete(switch (mode) {
        'same' => _terms({'term': true}),
        'changed' => _terms({'term': false, '20261': true}),
        _ => const FeatureResult.failure(
          UiError(
            code: UbaaErrorCode.networkError,
            title: '网络不可用',
            message: '合成网络失败',
          ),
        ),
      });
      for (var i = 0; i < 8; i++) {
        await tester.pump();
      }
      if (mode == 'changed') {
        expect(
          queries.any(
            (q) =>
                q.view == FeatureQueryView.scheduleWeeks && q.term == '20261',
          ),
          isTrue,
        );
      } else {
        expect(queries, hasLength(3));
        expect(find.text('合成已保存课程'), findsOneWidget);
      }
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('首页刷新推进 readCacheEpoch 后重入已缓存周课表不触发重新加载', (tester) async {
    final queries = <FeatureQuery>[];
    final bumpEpoch = await _mountSchedule(
      tester,
      queries,
      status: FeatureLoadStatus.success,
      termsStatus: FeatureLoadStatus.success,
    );
    await openFeature(tester, FeatureId.schedule);
    expect(queries, hasLength(3));
    expect(find.text('合成已保存课程'), findsOneWidget);

    await tester.tap(find.byTooltip('返回'));
    await tester.pumpAndSettle();
    bumpEpoch();
    await tester.pumpAndSettle();

    await openFeature(tester, FeatureId.schedule);
    expect(queries, hasLength(3));
    expect(find.text('合成已保存课程'), findsOneWidget);
  });
}

FeatureResult _terms(Map<String, bool> selected) => FeatureResult.success(
  details: [
    for (final (index, MapEntry(:key, :value)) in selected.entries.indexed)
      FeatureDetail(
        title: key,
        presentation: TermPresentation(
          code: key,
          selected: value,
          index: index,
        ),
      ),
  ],
  resolvedRoute: ConnectionMode.direct,
);

List<FeatureDetail> _scheduleDetails(FeatureQuery q) => switch (q.view) {
  FeatureQueryView.scheduleTerms => const [
    FeatureDetail(
      title: '合成学期',
      presentation: TermPresentation(code: 'term', selected: true, index: 1),
    ),
  ],
  FeatureQueryView.scheduleWeeks => const [
    FeatureDetail(
      title: '第 4 周',
      presentation: WeekPresentation(
        requestTerm: 'term',
        responseTerm: 'term',
        number: 4,
        current: true,
        startDate: '2026-09-07',
        endDate: '2026-09-13',
      ),
    ),
  ],
  _ => const [
    FeatureDetail(
      title: '合成已保存课程',
      presentation: ScheduleCoursePresentation(
        courseCode: 'c',
        dayOfWeek: 1,
        beginSection: 1,
        endSection: 2,
      ),
    ),
  ],
};

Future<VoidCallback> _mountSchedule(
  WidgetTester tester,
  List<FeatureQuery> queries, {
  required FeatureLoadStatus status,
  bool complete = true,
  FeatureLoadStatus termsStatus = FeatureLoadStatus.stale,
  Future<FeatureResult> Function(bool)? loadTerms,
}) async {
  var epoch = 0;
  FeatureSnapshot snapshot = const FeatureSnapshot(feature: FeatureId.schedule);
  final evidence = DataEvidence(
    accountId: 'synthetic',
    origin: DataOrigin.persisted,
    fetchedAt: DateTime.utc(2026, 9, 7),
    complete: complete,
    savedForOffline: true,
  );
  late StateSetter update;
  await tester.pumpWidget(
    MaterialApp(
      home: StatefulBuilder(
        builder: (context, setState) {
          update = setState;
          return ShellFixture(
            initialDestination: UiDestination.study,
            readCacheEpoch: epoch,
            snapshots: {
              for (final feature in FeatureId.values)
                feature: feature == FeatureId.schedule
                    ? snapshot
                    : FeatureSnapshot(feature: feature),
            },
            scheduleAccess: ScheduleDetailAccess(
              loadTerms: loadTerms,
              loadWeeks: (term, _) async => FeatureResult.success(
                details: _scheduleDetails(
                  FeatureQuery(
                    view: FeatureQueryView.scheduleWeeks,
                    term: term,
                  ),
                ),
                resolvedRoute: ConnectionMode.direct,
                evidence: evidence,
              ),
            ),
            onFeatureQuery: (_, query) async {
              queries.add(query);
              update(
                () => snapshot = FeatureSnapshot(
                  feature: FeatureId.schedule,
                  status: query.view == FeatureQueryView.scheduleTerms
                      ? termsStatus
                      : status,
                  details: _scheduleDetails(query),
                  readContext: FeatureReadContext(
                    query: query,
                    requestRevision: queries.length,
                  ),
                  resolvedRoute: ConnectionMode.direct,
                  evidence: evidence,
                ),
              );
            },
          ).build();
        },
      ),
    ),
  );
  await tester.pumpAndSettle();
  return () => update(() => epoch++);
}
