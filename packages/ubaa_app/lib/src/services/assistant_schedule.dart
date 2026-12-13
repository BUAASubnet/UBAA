import 'package:clock/clock.dart';
import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_domain/ubaa_domain.dart';

import '../store/resource_keys.dart';
import '../store/resource_store.dart';
import 'assistant_campus.dart';

typedef CalendarRefresh = ({
  bool Function() current,
  Future<bool> Function() authorize,
});

bool scheduleExpired(AgendaObservation observation) {
  final ttl = switch (observation.scope.kind) {
    AgendaCacheKind.exams => ExamArrangementKey(
      observation.scope.term ?? '',
    ).staleTime,
    AgendaCacheKind.scheduleWeeks ||
    AgendaCacheKind.scheduleWeek => CoreSlotId.scheduleWeek.staleTime,
    AgendaCacheKind.cgyyOrders => CoreSlotId.cgyyOrders.staleTime,
    AgendaCacheKind.bykcChosen ||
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

bool _unknownRoomTime(AgendaEntry entry) {
  if (entry.school?.navigation.feature != AgendaFeature.cgyy ||
      entry.hidden ||
      entry.completed ||
      !entry.school!.homeTodo) {
    return false;
  }
  final start = agendaStart(entry), end = agendaEnd(entry);
  return start == null || end == null || !start.isBefore(end);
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
    if (!result.sources.any(
          (s) =>
              s.feature == feature &&
              s.missingScopes.isEmpty &&
              s.unprojectableCount == 0 &&
              s.observations.isNotEmpty &&
              !s.observations.any(scheduleExpired),
        ) ||
        (feature == AgendaFeature.cgyy && result.entries.any(_unknownRoomTime)))
      source,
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
}) async {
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
      includeHidden: false,
      ygdkEnabled: false,
      ygdkWeekDone: false,
      ygdkTermDone: false,
    );
    final data = selected == null
        ? await service.queryLocal(request)
        : await service.query(request);
    // 与 Rust 空档查询共用 Core 的有效预约标记。取消、驳回和结束的订单仍会出现在日历中。
    final includeOrders = AssistantCampus.includesCgyy(store);
    return AgendaQueryResult(
      sources: data.sources,
      schoolCacheFailure: data.schoolCacheFailure,
      entries: [
        for (final row in data.entries)
          if (row.school?.navigation.feature != AgendaFeature.cgyy ||
              (includeOrders && row.school!.homeTodo))
            row,
      ],
    );
  }

  final result = await query();
  final missing = missingCalendar(result, store);
  if (store == null ||
      refresh == null ||
      missing.isEmpty ||
      !refresh.current() ||
      !await valid() ||
      !await refresh.authorize() ||
      !await valid()) {
    return result;
  }
  await AssistantCampus.refresh(
    store,
    BridgeAiRefresh(
      term: resolved() == null ? '' : store.currentAgendaTerm,
      from: from,
      to: to,
      sources: missing,
    ),
    refresh.current,
  );
  if (!refresh.current() || !await valid()) return result;
  return query();
}
