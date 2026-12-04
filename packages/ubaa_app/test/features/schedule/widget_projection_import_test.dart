import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_domain/ubaa_domain.dart';

void main() {
  test('日程查询失败保留周课表，迟到日程结果丢弃', () async {
    var current = true;
    Future<ScheduleWidgetSnapshot> read(bool supersede) =>
        readScheduleWidgetSnapshot(
          backend: _Cache(),
          owner: 'owner',
          policy: RoutePolicy.webvpn,
          agendaTerm: 'term',
          now: DateTime.utc(2026, 9, 28, 20),
          isCurrent: () => current,
          queryAgenda: (weeks, route, day, at) async {
            expect(weeks.map((week) => week.number), [1, 2]);
            expect(day, DateTime.utc(2026, 9, 29));
            expect(at, DateTime.utc(2026, 9, 29, 4));
            if (supersede) {
              current = false;
              return AgendaQueryResult(entries: [], sources: []);
            }
            throw const AgendaException(AgendaFailure.inactive);
          },
        );
    final data = (await read(false)).toJson();
    expect(data['semesters'], hasLength(1));
    for (final key in ['upNext', 'today', 'todo'])
      expect(data, containsPair(key, null));
    await expectLater(
      read(true),
      throwsA(
        isA<BackendException>().having(
          (e) => e.code,
          'code',
          UbaaErrorCode.operationConflict,
        ),
      ),
    );
  });
  test('组件从完整本地学期读取空周和原课程，不携带秘密或写资格', () async {
    final backend = _Cache();
    final value = await readScheduleWidgetSnapshot(
      backend: backend,
      owner: 'owner',
      policy: RoutePolicy.webvpn,
      isCurrent: () => true,
    );
    expect(value.semesters, hasLength(1));
    expect(value.toJson()['version'], 2);
    for (final name in ['upNext', 'today', 'todo']) {
      expect(value.toJson(), containsPair(name, null));
    }
    expect(value.semesters.single['name'], '合成学期');
    final weeks = value.semesters.single['weeks']! as List;
    expect(weeks, hasLength(2));
    expect((weeks.last as Map)['courses'], isEmpty);
    expect(
      ((weeks.first as Map)['courses'] as List).first['startTime'],
      '09:00',
    );
    for (final week in weeks.cast<Map>()) {
      final times = week['times'] as List;
      expect(times.first['start'], '08:00');
      expect(times.last['end'], '22:15');
      final launch = parseWidgetLaunch(week['link'] as String, owner: 'owner');
      expect(launch?.navigation?.query.term, value.semesters.single['term']);
      expect(launch?.navigation?.query.week, week['number']);
      expect(launch?.navigation?.query.view, FeatureQueryView.scheduleWeek);
    }
    expect(value.toJson().toString(), contains('合成课程'));
    expect(
      ((weeks.first as Map)['courses'] as List).first['weeksAndTeachers'],
      '1–2周 合成教师',
    );
    expect(value.toJson().toString(), isNot(contains('不能导出')));
    expect(backend.queries.every((q) => q.$2 == RoutePolicy.webvpn), isTrue);
  });
  test('不完整周不能把部分学期发布为完整组件', () async {
    final value = await readScheduleWidgetSnapshot(
      backend: _Cache(incomplete: true),
      owner: 'owner',
      policy: RoutePolicy.webvpn,
      isCurrent: () => true,
    );
    expect(value.semesters, isEmpty);
  });
  test('错账号的缓存不能进入当前组件', () async {
    final value = await readScheduleWidgetSnapshot(
      backend: _Cache(account: 'other'),
      owner: 'owner',
      policy: RoutePolicy.webvpn,
      isCurrent: () => true,
    );
    expect(value.semesters, isEmpty);
  });
  test('退出后迟到的本地读取必须取消发布', () async {
    final backend = _Cache()..pending = Completer<void>();
    var current = true;
    final task = readScheduleWidgetSnapshot(
      backend: backend,
      owner: 'owner',
      policy: RoutePolicy.webvpn,
      isCurrent: () => current,
    );
    final result = expectLater(
      task,
      throwsA(
        isA<BackendException>().having(
          (e) => e.code,
          'code',
          UbaaErrorCode.operationConflict,
        ),
      ),
    );
    current = false;
    backend.pending!.complete();
    await result;
  });

  test('多学期 77+ 周只按 14 天时间窗口筛选并并发读取必要周次', () async {
    final backend = _WindowedCache();
    final value = await readScheduleWidgetSnapshot(
      backend: backend,
      owner: 'owner',
      policy: RoutePolicy.direct,
      agendaTerm: 't4',
      now: DateTime.utc(2026, 10, 5, 4), // t4 第 2 周周一
      isCurrent: () => true,
    );
    // 4 个学期 × 20 周 = 80 周；14 天窗口 [2026-10-05, 2026-10-18] 仅覆盖 t4 的第 2、3、4 周（3 周）。
    expect(backend.weekQueries.length, lessThanOrEqualTo(3));
    expect(
      backend.weekQueries.every(
        (q) => q.term == 't4' && q.week! >= 2 && q.week! <= 4,
      ),
      isTrue,
    );
    expect(backend.maxConcurrentWeeks, greaterThan(1));
    expect(value.semesters, hasLength(1));
    expect(value.semesters.single['term'], 't4');
  });
}

class _WindowedCache implements OfflineQueryBackend {
  final weekQueries = <FeatureQuery>[];
  int _activeWeeks = 0;
  int maxConcurrentWeeks = 0;

  @override
  Future<OfflineQueryRead> readCachedQuery(
    FeatureId feature,
    FeatureQuery query,
    RoutePolicy policy,
  ) async {
    if (query.view == FeatureQueryView.scheduleTerms) {
      return OfflineQueryRead(
        CachedFeatureProjection(
          feature: feature,
          accountId: 'owner',
          route: ConnectionMode.direct,
          fetchedAt: DateTime.utc(2026, 10, 5),
          complete: true,
          query: query,
          details: [
            for (var t = 1; t <= 4; t++)
              FeatureDetail(
                title: '学期$t',
                presentation: TermPresentation(
                  code: 't$t',
                  selected: t == 4,
                  index: t,
                ),
              ),
          ],
        ),
      );
    }
    if (query.view == FeatureQueryView.scheduleWeeks) {
      final base = switch (query.term) {
        't1' => DateTime.utc(2025, 2, 17),
        't2' => DateTime.utc(2025, 9, 1),
        't3' => DateTime.utc(2026, 2, 23),
        _ => DateTime.utc(2026, 9, 28),
      };
      String day(DateTime d) =>
          '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
      return OfflineQueryRead(
        CachedFeatureProjection(
          feature: feature,
          accountId: 'owner',
          route: ConnectionMode.direct,
          fetchedAt: DateTime.utc(2026, 10, 5),
          complete: true,
          query: query,
          details: [
            for (var w = 1; w <= 20; w++)
              FeatureDetail(
                title: '第$w周',
                presentation: WeekPresentation(
                  requestTerm: query.term!,
                  responseTerm: query.term!,
                  number: w,
                  current: query.term == 't4' && w == 2,
                  startDate: day(base.add(Duration(days: (w - 1) * 7))),
                  endDate: day(base.add(Duration(days: (w - 1) * 7 + 6))),
                ),
              ),
          ],
        ),
      );
    }
    weekQueries.add(query);
    _activeWeeks++;
    if (_activeWeeks > maxConcurrentWeeks) maxConcurrentWeeks = _activeWeeks;
    await Future<void>.delayed(Duration.zero);
    _activeWeeks--;
    return OfflineQueryRead(
      CachedFeatureProjection(
        feature: feature,
        accountId: 'owner',
        route: ConnectionMode.direct,
        fetchedAt: DateTime.utc(2026, 10, 5),
        complete: true,
        query: query,
        details: const [],
      ),
    );
  }
}

class _Cache implements OfflineQueryBackend {
  _Cache({this.incomplete = false, this.account = 'owner'});
  final bool incomplete;
  final String account;
  Completer<void>? pending;
  final queries = <(FeatureQuery, RoutePolicy)>[];
  @override
  Future<OfflineQueryRead> readCachedQuery(
    FeatureId feature,
    FeatureQuery query,
    RoutePolicy policy,
  ) async {
    expect(feature, FeatureId.schedule);
    queries.add((query, policy));
    await pending?.future;
    final details = switch (query.view) {
      FeatureQueryView.scheduleTerms => [
        const FeatureDetail(
          title: '合成学期',
          presentation: TermPresentation(
            code: 'term',
            selected: true,
            index: 0,
          ),
        ),
      ],
      FeatureQueryView.scheduleWeeks => [
        for (var i = 1; i <= 2; i++)
          FeatureDetail(
            title: '第$i周',
            presentation: WeekPresentation(
              requestTerm: 'term',
              responseTerm: 'term',
              number: i,
              current: i == 1,
              startDate: i == 1 ? '2026-09-28' : '2026-10-05',
              endDate: i == 1 ? '2026-10-04' : '2026-10-11',
            ),
          ),
      ],
      FeatureQueryView.scheduleWeek =>
        query.week == 2
            ? <FeatureDetail>[]
            : [
                const FeatureDetail(
                  title: '合成课程',
                  fields: [FeatureField(label: '秘密', value: '不能导出')],
                  presentation: ScheduleCoursePresentation(
                    courseCode: 'code',
                    dayOfWeek: 1,
                    beginSection: 1,
                    endSection: 2,
                    beginTime: '09:00',
                    endTime: '09:35',
                    place: '合成教室',
                    weeksAndTeachers: '1–2周 合成教师',
                  ),
                ),
              ],
      _ => throw StateError('不得在线或读取其他领域'),
    };
    return OfflineQueryRead(
      CachedFeatureProjection(
        feature: feature,
        accountId: account,
        route: ConnectionMode.webvpn,
        fetchedAt: DateTime.utc(2026, 10, 1),
        complete:
            !(incomplete &&
                query.view == FeatureQueryView.scheduleWeek &&
                query.week == 2),
        query: query,
        details: details,
      ),
    );
  }
}
