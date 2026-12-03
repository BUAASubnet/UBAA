part of 'sources.dart';

FeatureResult? _liveHomeScheduleDay(ControllerState owner, DateTime day) {
  final live = owner.internalCurrentHomeCache?.liveWeek;
  if (live == null || homeWeekOn([live.week], day) == null) return null;
  return homeProjectScheduleDay(live.schedule, live.week, day);
}

Future<FeatureResult?> _readCachedHomeCalendarQuery(
  ControllerState owner,
  OfflineQueryBackend backend,
  LocalAccount account,
  RoutePolicy policy,
  FeatureQuery query,
  bool Function() current,
) async {
  final homeCache = owner.internalReadCaches.homeFor(
    owner.internalBackend,
    owner.internalLifecycleEpoch,
    owner.internalReadCacheEpoch,
  );
  final key = (policy, query.view, query.term, query.week);
  final pending = homeCache.cachedCalendarQueries[key];
  if (pending != null) {
    final value = await pending;
    return current() ? value : null;
  }
  bool scopeAlive() =>
      !owner.internalDisposed &&
      !owner.internalIsSigningOut &&
      (owner.internalPhase == AppPhase.home ||
          owner.internalPhase == AppPhase.checkingSession) &&
      owner.internalLocalAccount?.id == account.id &&
      identical(owner.internalBackend, homeCache.backend) &&
      owner.internalReadCaches.ownsHome(homeCache);
  late final Future<FeatureResult?> task;
  task = () async {
    try {
      await owner.internalOfflineOpenFuture;
      if (!scopeAlive()) return null;
      final read = await backend.readCachedQuery(
        FeatureId.schedule,
        query,
        policy,
      );
      if (!scopeAlive()) return null;
      if (read.error case final error?)
        owner.internalRecordFailure(
          error,
          DiagnosticOperation.read,
          feature: FeatureId.schedule,
        );
      final p = read.projection;
      if (p == null ||
          !p.complete ||
          p.accountId != account.id ||
          p.feature != FeatureId.schedule ||
          !p.readContext.hasSameQuery(query) ||
          (policy == RoutePolicy.direct && p.route != ConnectionMode.direct) ||
          (policy == RoutePolicy.webvpn && p.route != ConnectionMode.webvpn))
        return null;
      final evidence = p.toSnapshot().evidence;
      return p.details.isEmpty
          ? FeatureResult.empty(
              overview: p.overview,
              evidence: evidence,
              resolvedRoute: p.route,
            )
          : FeatureResult.success(
              details: p.details,
              overview: p.overview,
              evidence: evidence,
              resolvedRoute: p.route,
            );
    } on Object catch (error, stack) {
      if (identical(homeCache.cachedCalendarQueries[key], task)) {
        homeCache.cachedCalendarQueries.remove(key);
      }
      if (scopeAlive())
        owner.internalRecordFailure(
          error,
          DiagnosticOperation.read,
          feature: FeatureId.schedule,
          stackTrace: stack,
        );
      return null;
    }
  }();
  homeCache.cachedCalendarQueries[key] = task;
  final result = await task;
  if (!scopeAlive() && identical(homeCache.cachedCalendarQueries[key], task)) {
    homeCache.cachedCalendarQueries.remove(key);
  }
  return current() ? result : null;
}

Future<FeatureResult?> _cachedHomeCalendar(
  ControllerState owner,
  DateTime day, {
  bool includeCourses = false,
}) async {
  final backend = owner.internalBackend, account = owner.internalLocalAccount;
  if (backend is! OfflineQueryBackend || account == null) return null;
  final scope = owner.internalCaptureReadScope();
  final policy = owner.internalLoginForm.routePolicy;
  bool current() =>
      scope.isCurrent && owner.internalLocalAccount?.id == account.id;
  Future<FeatureResult?> read(FeatureQuery query) =>
      _readCachedHomeCalendarQuery(
        owner,
        backend as OfflineQueryBackend,
        account,
        policy,
        query,
        current,
      );

  try {
    final terms = await read(
      const FeatureQuery(view: FeatureQueryView.scheduleTerms),
    );
    final selected =
        terms?.details
            .map((d) => d.presentation)
            .whereType<TermPresentation>()
            .where((t) => t.selected && t.code.isNotEmpty)
            .toList() ??
        [];
    if (selected.length != 1) return null;
    final term = selected.single.code;
    final weeks = await read(
      FeatureQuery(view: FeatureQueryView.scheduleWeeks, term: term),
    );
    if (weeks == null || weeks.resolvedRoute != terms!.resolvedRoute)
      return null;
    final week = homeWeekOn(
      weeks.details.map((d) => d.presentation).whereType<WeekPresentation>(),
      day,
      term: term,
    );
    final school = owner.internalAgendaSchoolScope;
    if (!includeCourses &&
        (school == null ||
            school.accountId !=
                (owner.internalLocalAccount?.id ??
                    owner.internalUser?.username) ||
            school.routeGeneration != owner.internalRoutePolicyGeneration)) {
      owner.internalAgendaSchoolScope = (
        accountId:
            owner.internalLocalAccount?.id ?? owner.internalUser?.username,
        routeGeneration: owner.internalRoutePolicyGeneration,
        term: term,
        route: weeks.resolvedRoute,
      );
      owner.internalAgendaEpoch++;
      owner.internalNotify();
    }
    if (week == null) return null;
    if (includeCourses) {
      final weekly = await read(
        FeatureQuery(
          view: FeatureQueryView.scheduleWeek,
          term: term,
          week: week.number,
        ),
      );
      if (weekly == null || weekly.resolvedRoute != weeks.resolvedRoute)
        return null;
      final result = homeProjectScheduleDay(weekly, week, day);
      return result.error == null ? result : null;
    }
    return FeatureResult.success(
      details: [FeatureDetail(title: '第${week.number}周', presentation: week)],
      evidence: weeks.evidence,
      resolvedRoute: weeks.resolvedRoute,
    );
  } on Object catch (error, stack) {
    if (current())
      owner.internalRecordFailure(
        error,
        DiagnosticOperation.read,
        feature: FeatureId.schedule,
        stackTrace: stack,
      );
    return null;
  }
}
