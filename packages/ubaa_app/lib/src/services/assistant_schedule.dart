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
    AgendaCacheKind.bykcChosen ||
    AgendaCacheKind.spocSelection ||
    AgendaCacheKind.spocTerm ||
    AgendaCacheKind.judgeSummaries ||
    AgendaCacheKind.cgyyOrders ||
    AgendaCacheKind.signinToday ||
    AgendaCacheKind.ygdkOverviewSelection ||
    AgendaCacheKind.ygdkOverviewPeriod ||
    AgendaCacheKind.importedSchedules ||
    AgendaCacheKind.unknown => null,
  };
  if (ttl == null) return false;
  return !observation.lastAttemptSucceeded ||
      observation.completeness != AgendaCompleteness.complete ||
      clock.now().millisecondsSinceEpoch ~/ 1000 - observation.lastVerifiedAt >
          ttl.inSeconds;
}

List<BridgeAiSource> missingCalendar(AgendaQueryResult result) => [
  for (final feature in [AgendaFeature.schedule, AgendaFeature.exam])
    if (!result.sources.any(
      (s) =>
          s.feature == feature &&
          s.missingScopes.isEmpty &&
          s.unprojectableCount == 0 &&
          s.observations.isNotEmpty &&
          !s.observations.any(scheduleExpired),
    ))
      feature == AgendaFeature.schedule
          ? BridgeAiSource.schedule
          : BridgeAiSource.exam,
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
  Future<AgendaQueryResult> query() {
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
    return selected == null
        ? service.queryLocal(request)
        : service.query(request);
  }

  final result = await query();
  final missing = missingCalendar(result);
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
