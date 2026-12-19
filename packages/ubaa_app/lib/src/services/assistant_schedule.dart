import 'package:ubaa_app/src/services/assistant_types.dart';
import 'package:clock/clock.dart';

import 'package:ubaa_domain/ubaa_domain.dart';

import '../store/resource_keys.dart';
import '../store/resource_store.dart';
import 'assistant_campus.dart';

typedef CalendarRefresh = ({
  bool Function() current,
  Future<bool> Function() authorize,
});

CalendarRefresh? agentCalendarRefresh(ResourceStore? store) {
  if (store == null || store.activeBridgeClient == null) return null;
  final generation = store.sessionGeneration;
  bool current() => !store.isDisposed && generation == store.sessionGeneration;
  return (current: current, authorize: () async => current());
}

bool scheduleExpired(AgendaObservation observation) {
  final ttl = switch (observation.scope.kind) {
    AgendaCacheKind.exams => ExamArrangementKey(
      observation.scope.term ?? '',
    ).staleTime,
    AgendaCacheKind.scheduleWeeks ||
    AgendaCacheKind.scheduleWeek => CoreSlotId.scheduleWeek.staleTime,
    AgendaCacheKind.cgyyOrders => CoreSlotId.cgyyOrders.staleTime,
    AgendaCacheKind.bykcChosen => CoreSlotId.bykcChosen.staleTime,
    AgendaCacheKind.spocSelection ||
    AgendaCacheKind.spocTerm ||
    AgendaCacheKind.judgeSummaries ||
    AgendaCacheKind.signinToday ||
    AgendaCacheKind.ygdkOverviewSelection ||
    AgendaCacheKind.ygdkOverviewPeriod ||
    AgendaCacheKind.importedSchedules ||
    AgendaCacheKind.unknown => null,
  };
  if (ttl == null) return false;
  final age =
      clock.now().millisecondsSinceEpoch ~/ 1000 - observation.lastVerifiedAt;
  return !observation.lastAttemptSucceeded ||
      observation.completeness != AgendaCompleteness.complete ||
      observation.lastAttemptAt != observation.lastVerifiedAt ||
      age < 0 ||
      age > ttl.inSeconds;
}

bool _unknownTime(AgendaEntry entry, AgendaFeature feature) {
  if (entry.school?.navigation.feature != feature ||
      entry.hidden ||
      entry.completed ||
      (feature == AgendaFeature.cgyy && !entry.school!.homeTodo)) {
    return false;
  }
  final start = agendaStart(entry), end = agendaEnd(entry);
  return start == null || end == null || !start.isBefore(end);
}

AgendaQueryResult applicableCalendar(
  AgendaQueryResult data,
  ResourceStore? store,
) {
  // 与 Rust 空档查询共用 Core 的有效预约标记。取消、驳回和结束的订单仍会出现在日历中。
  final includeOrders = AssistantCampus.includesCgyy(store);
  return AgendaQueryResult(
    sources: [
      for (final source in data.sources)
        if (includeOrders || source.feature != AgendaFeature.cgyy) source,
    ],
    schoolCacheFailure: data.schoolCacheFailure,
    entries: [
      for (final row in data.entries)
        if (row.school?.navigation.feature != AgendaFeature.cgyy ||
            (includeOrders && row.school!.homeTodo))
          row,
    ],
  );
}

bool _covered(AgendaQueryResult data, AgendaFeature feature) {
  final sources = data.sources.where((s) => s.feature == feature);
  return sources.isNotEmpty &&
      sources.every(
        (s) =>
            s.missingScopes.isEmpty &&
            s.unprojectableCount == 0 &&
            s.observations.isNotEmpty &&
            s.observations.every(
              (o) =>
                  o.lastAttemptSucceeded &&
                  o.completeness == AgendaCompleteness.complete &&
                  !scheduleExpired(o),
            ),
      ) &&
      (feature != AgendaFeature.cgyy && feature != AgendaFeature.bykc ||
          !data.entries.any((entry) => _unknownTime(entry, feature)));
}

/// 可见的冲突仍用于筛选，但缺少任一适用来源时，不能据此自动选课。
String? boyaCalendarIssue(AgendaQueryResult data, ResourceStore store) {
  final missing = [
    if (data.schoolCacheFailure != null) '学校日程缓存',
    if (!_covered(data, AgendaFeature.schedule)) '课表',
    if (!_covered(data, AgendaFeature.exam)) '考试',
    if (!_covered(data, AgendaFeature.bykc)) '已选博雅课程',
    if (AssistantCampus.includesCgyy(store) &&
        !_covered(data, AgendaFeature.cgyy))
      '北京研讨室预约',
  ];
  return missing.isEmpty ? null : '${missing.join('、')}信息不完整';
}

List<BridgeAiSource> missingCalendar(
  AgendaQueryResult result,
  ResourceStore? store,
) => [
  for (final (feature, source) in [
    (AgendaFeature.schedule, BridgeAiSource.schedule),
    (AgendaFeature.exam, BridgeAiSource.exam),
    if (AssistantCampus.includesCgyy(store))
      (AgendaFeature.cgyy, BridgeAiSource.cgyy),
  ])
    if (!_covered(result, feature)) source,
];

/// 只使用本账号课表的实际路线。无路线时先查个人日程，没有本轮校园许可不补读。
Future<AgendaQueryResult> assistantSchedule(
  AgendaService service,
  ResourceStore? store, {
  required ({ConnectionMode? route, String term}) scope,
  required String from,
  required String to,
  required CalendarRefresh? refresh,
  required Future<bool> Function() valid,
}) => loadSchedule(
  service,
  store,
  scope: (route: scope.route, term: scope.term, includeHidden: false),
  range: (from: from, to: to),
  refresh: refresh,
  valid: valid,
);

Future<AgendaQueryResult> loadSchedule(
  AgendaService service,
  ResourceStore? store, {
  required ({ConnectionMode? route, String term, bool includeHidden}) scope,
  required ({String from, String to}) range,
  required CalendarRefresh? refresh,
  Set<BridgeAiSource>? sources,
  required Future<bool> Function() valid,
}) async {
  final (:from, :to) = range;
  ConnectionMode? resolved() =>
      scope.route ??
      store?.scheduleWeeks.value.data?.resolvedRoute ??
      store?.scheduleTerms.value.data?.resolvedRoute;
  Future<AgendaQueryResult> query() async {
    final selected = resolved();
    final request = AgendaQuery(
      route: selected ?? ConnectionMode.direct,
      term: store?.currentAgendaTerm ?? scope.term,
      from: from,
      to: to,
      now: agendaTime(campusDate(clock.now())),
      includeHidden: scope.includeHidden,
      ygdkEnabled: false,
      ygdkWeekDone: false,
      ygdkTermDone: false,
    );
    final data = selected == null
        ? await service.queryLocal(request)
        : await service.query(request);
    return applicableCalendar(data, store);
  }

  final result = await query();
  final missing = missingCalendar(result, store);
  if (sources != null) missing.retainWhere(sources.contains);
  if (store == null ||
      refresh == null ||
      missing.isEmpty ||
      !refresh.current() ||
      !await valid() ||
      !await refresh.authorize() ||
      !await valid()) {
    return result;
  }
  final term = resolved() == null ? '' : store.currentAgendaTerm;
  final load = AssistantCampus.refreshForTurn(
    store,
    term,
    valid,
    refresh.current,
  );
  await load(BridgeAiRefresh(term: term, from: from, to: to, sources: missing));
  if (!refresh.current() || !await valid()) return result;
  return query();
}
