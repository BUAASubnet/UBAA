import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/src/store/resource_keys.dart';
import 'package:ubaa_app/src/store/resource_store.dart';
import 'package:ubaa_app/ui.dart';
import 'package:ubaa_test_support/navigation.dart';
import '../../support/home_shell_harness.dart';

void main() {
  for (final stale in [false, true]) {
    testWidgets('stale=$stale离线学期已确定时直接进入已保存周课表', (tester) async {
      final mounted = await _mountSchedule(tester, stale: stale);
      await openFeature(tester, FeatureId.schedule);
      expect(find.text('合成已保存课程'), findsOneWidget);
      expect(find.text('第 4 周'), findsOneWidget);
      expect(mounted.weekLoads, isEmpty);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('部分离线学期索引不能自动选为当前学期', (tester) async {
    final mounted = await _mountSchedule(
      tester,
      stale: true,
      complete: false,
      loadTerms: (_) async => _terms({'term': true}, complete: false),
    );
    await openFeature(tester, FeatureId.schedule);
    expect(find.text('合成已保存课程'), findsNothing);
    expect(mounted.weekLoads, isEmpty);
  });

  for (final mode in ['same', 'changed', 'failure']) {
    testWidgets('在线学期核对未返回先展示缓存周课表，返回结果=$mode', (tester) async {
      final online = Completer<ReadResult<List<Term>>>();
      final mounted = await _mountSchedule(
        tester,
        stale: true,
        loadTerms: (_) => online.future,
      );
      await openFeature(tester, FeatureId.schedule, settle: false);
      for (var i = 0; i < 6; i++) {
        await tester.pump();
      }
      expect(find.text('合成已保存课程'), findsOneWidget);
      online.complete(switch (mode) {
        'same' => _terms({'term': true}),
        'changed' => _terms({'term': false, '20261': true}),
        _ => const ReadResult<List<Term>>(
          data: [],
          partialError: UiError(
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
        expect(mounted.weekLoads, contains('20261'));
      } else {
        expect(mounted.weekLoads, isEmpty);
        expect(find.text('合成已保存课程'), findsOneWidget);
      }
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('首页刷新推进 readCacheEpoch 后重入已缓存周课表不触发重新加载', (tester) async {
    final mounted = await _mountSchedule(tester, stale: false);
    await openFeature(tester, FeatureId.schedule);
    expect(find.text('合成已保存课程'), findsOneWidget);
    final loadsBefore = mounted.termLoads + mounted.weekLoads.length;

    await tester.tap(find.byTooltip('返回'));
    await tester.pumpAndSettle();
    mounted.bumpEpoch();
    await tester.pumpAndSettle();

    await openFeature(tester, FeatureId.schedule);
    expect(mounted.termLoads + mounted.weekLoads.length, loadsBefore);
    expect(find.text('合成已保存课程'), findsOneWidget);
  });
}

ReadResult<List<Term>> _terms(
  Map<String, bool> selected, {
  bool complete = true,
}) => ReadResult<List<Term>>(
  data: [
    for (final (index, MapEntry(:key, :value)) in selected.entries.indexed)
      Term(itemCode: key, itemName: key, selected: value, itemIndex: index),
  ],
  resolvedRoute: ConnectionMode.direct,
  evidence: DataEvidence(
    accountId: 'synthetic',
    origin: DataOrigin.persisted,
    fetchedAt: DateTime.utc(2026, 9, 7),
    complete: complete,
    savedForOffline: true,
  ),
);

class _MountedSchedule {
  _MountedSchedule(this.bumpEpoch);
  final VoidCallback bumpEpoch;
  int termLoads = 0;
  final weekLoads = <String>[];
}

Future<_MountedSchedule> _mountSchedule(
  WidgetTester tester, {
  required bool stale,
  bool complete = true,
  Future<ReadResult<List<Term>>> Function(bool)? loadTerms,
}) async {
  var epoch = 0;
  final store = ResourceStore();
  addTearDown(store.dispose);
  final now = DateTime.now();
  final evidence = DataEvidence(
    accountId: 'synthetic',
    origin: DataOrigin.persisted,
    fetchedAt: now,
    complete: complete,
    savedForOffline: true,
  );
  store.scheduleTerms.seed(
    ReadResult<List<Term>>(
      data: const [
        Term(itemCode: 'term', itemName: '合成学期', selected: true, itemIndex: 1),
      ],
      resolvedRoute: ConnectionMode.direct,
      evidence: evidence,
    ),
    updatedAt: now,
    stale: stale,
  );
  final weeks = ReadResult<List<Week>>(
    data: const [
      Week(
        term: 'term',
        serialNumber: 4,
        name: '第 4 周',
        curWeek: true,
        startDate: '2026-09-07',
        endDate: '2026-09-13',
      ),
    ],
    resolvedRoute: ConnectionMode.direct,
    evidence: evidence,
  );
  store.scheduleWeeks.seed(weeks, updatedAt: now, stale: stale);
  store
      .dynamicSlot<ReadResult<List<Week>>>(const ScheduleWeeksKey('term'))
      .seed(weeks, updatedAt: now, stale: stale);
  store
      .dynamicSlot<ReadResult<WeeklySchedule>>(
        const ScheduleWeekKey(term: 'term', week: 4),
      )
      .seed(
        ReadResult<WeeklySchedule>(
          data: const WeeklySchedule(
            code: '4',
            name: '第 4 周',
            sectionTimes: [],
            arrangedList: [
              CourseClass(
                courseCode: 'c',
                courseName: '合成已保存课程',
                dayOfWeek: 1,
                beginSection: 1,
                endSection: 2,
              ),
            ],
          ),
          resolvedRoute: ConnectionMode.direct,
          evidence: evidence,
        ),
        updatedAt: now,
        stale: stale,
      );
  late StateSetter update;
  late _MountedSchedule mounted;
  mounted = _MountedSchedule(() => update(() => epoch++));
  await tester.pumpWidget(
    MaterialApp(
      home: StatefulBuilder(
        builder: (context, setState) {
          update = setState;
          return ShellFixture(
            store: store,
            initialDestination: UiDestination.study,
            readCacheEpoch: epoch,
            onLoadScheduleTerms: (force) async {
              mounted.termLoads++;
              if (loadTerms != null) return loadTerms(force);
              return _terms({'term': true}, complete: complete);
            },
            onLoadScheduleWeeks: (term, _) async {
              mounted.weekLoads.add(term);
              return ReadResult<List<Week>>(
                data: [
                  Week(
                    term: term,
                    serialNumber: 4,
                    name: '第 4 周',
                    curWeek: true,
                    startDate: '2026-09-07',
                    endDate: '2026-09-13',
                  ),
                ],
                resolvedRoute: ConnectionMode.direct,
                evidence: evidence,
              );
            },
          ).build();
        },
      ),
    ),
  );
  await tester.pumpAndSettle();
  return mounted;
}
