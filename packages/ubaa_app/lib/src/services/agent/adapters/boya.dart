part of 'domain_reader.dart';

extension BoyaRead on DomainReader {
  BykcOverview _facts(FeatureResult data) {
    final facts = data.overview;
    if (facts is! BykcOverview) _changed();
    return facts;
  }

  BridgeBoyaFact _course(BykcCourseRecord item, ConnectionMode? route) =>
      BridgeBoyaFact(
        target: BridgeAcademicTarget(
          key: 'boya:${item.id}',
          courseId: '${item.id}',
          recordId: item.recordId,
          route: route?.name ?? '',
          title: item.title,
        ),
        title: item.title,
        category: item.category,
        start: item.start,
        end: item.end,
        campus: item.campus,
        location: item.location,
        status: item.status,
        state: item.recordId == null ? 'available' : 'enrolled',
        checkin: item.checkin,
        capacity: item.capacity,
        selected: item.selected,
        selectable: item.selectable,
        alreadySelected: item.alreadySelected,
      );

  Future<BridgeAcademicPage> boya(BridgeAcademicRequest request) async {
    if (store.effectiveGraduate == true) _changed();
    if (request.scope == BridgeAcademicScope.boyaProgress) {
      final data = await feature(const BykcStatisticsKey());
      return BridgeAcademicPage(
        progress: [
          for (final item in _facts(data).progress)
            BridgeBoyaProgress(
              category: item.category,
              completed: item.completed,
              required_: item.required,
            ),
        ],
        partial: partial,
        stale: stale,
      );
    }
    if (request.scope == BridgeAcademicScope.boyaEnrolled) {
      final data = await core(CoreSlotId.bykcChosen, store.bykcChosen);
      return BridgeAcademicPage(
        boya: [
          for (final item in _facts(data).courses)
            _course(item, data.resolvedRoute),
        ],
        partial: partial,
        stale: stale,
      );
    }
    final rows = <BridgeBoyaFact>[];
    ConnectionMode? route;
    for (var page = 1; ; page++) {
      final data = await feature(BykcCoursesKey(page: page, all: true));
      final paging = data.pagination;
      if (paging != null && paging.page != page ||
          page > 1 && route != data.resolvedRoute) {
        partial = true;
        break;
      }
      route = data.resolvedRoute;
      final courses = _facts(data).courses;
      rows.addAll(courses.map((item) => _course(item, route)));
      if (paging == null ||
          !(paging.hasMore ?? page < paging.effectiveTotalPages))
        break;
      if (courses.isEmpty) {
        partial = true;
        break;
      }
    }
    final selection = selectBoya(rows: rows);
    partial |= selection.duplicate;
    final courses = {
      for (final index in selection.indices.map((value) => value.toInt()))
        int.parse(rows[index].target.courseId): rows[index],
    };
    if (request.fitFree == true) await _fit(courses, route);
    return BridgeAcademicPage(
      boya: courses.values.toList(),
      partial: partial,
      stale: stale,
    );
  }

  Future<bool> _refreshFit(
    AgendaQueryResult data,
    ConnectionMode route,
    Future<bool> Function() active,
  ) async {
    bool needs(AgendaFeature feature) => data.sources.any(
      (s) =>
          s.feature == feature &&
          (s.missingScopes.isNotEmpty || s.observations.any(scheduleExpired)),
    );
    final chosen = needs(AgendaFeature.bykc);
    if (chosen) {
      final previous = store.bykcChosen.value.data;
      await store.refreshCoreSlot(
        CoreSlotId.bykcChosen,
        userInitiated: false,
        forceRefresh: true,
      );
      final slot = store.bykcChosen.value;
      final fresh = slot.data;
      if (!await active() ||
          slot.issue != null ||
          fresh == null ||
          identical(previous, fresh) ||
          fresh.error != null ||
          fresh.resolvedRoute != route) {
        return false;
      }
      if (fresh.evidence case final info?) {
        evidence(info, CoreSlotId.bykcChosen.staleTime);
        if (!info.complete || info.origin != DataOrigin.online) {
          return false;
        }
      }
    }
    if (needs(AgendaFeature.cgyy)) {
      return AssistantCampus.refreshOrders(store, active, route: route);
    }
    return chosen;
  }

  Future<void> _fit(
    Map<int, BridgeBoyaFact> courses,
    ConnectionMode? route,
  ) async {
    final intervals = <int, BykcCourseInterval>{};
    courses.removeWhere((id, c) {
      final span = BykcCourseInterval.parse(c.start, c.end);
      if (span == null) {
        partial = true;
        return true;
      }
      if (!span.start.isAfter(store.currentTimestamp())) return true;
      intervals[id] = span;
      return false;
    });
    if (intervals.isEmpty) return;
    final agenda = store.agendaService;
    final term = store.currentAgendaTerm;
    if (agenda == null || term.isEmpty || route == null) {
      _changed();
    }
    if (agenda.accountId != owner) _changed();
    final generation = agenda.accountGeneration;
    final start = intervals.values
        .map((i) => i.start)
        .reduce((a, b) => a.isBefore(b) ? a : b);
    final end = intervals.values
        .map((i) => i.end)
        .reduce((a, b) => a.isAfter(b) ? a : b);
    Future<bool> active() async {
      await check();
      if (!identical(store.agendaService, agenda) ||
          agenda.accountId != owner ||
          generation != agenda.accountGeneration ||
          term != store.currentAgendaTerm) {
        _changed();
      }
      return true;
    }

    final query = AgendaQuery(
      route: route,
      term: term,
      from: agendaDate(campusDate(start)),
      to: agendaDate(campusDate(end).add(const Duration(days: 1))),
      now: agendaTime(campusDate(store.currentTimestamp())),
      includeHidden: false,
      ygdkEnabled: false,
      ygdkWeekDone: false,
      ygdkTermDone: false,
    );
    await check();
    var data = applicableCalendar(await agenda.query(query), store);
    if (await active() && await _refreshFit(data, route, active)) {
      final updated = await agenda.query(query);
      if (await active()) {
        data = applicableCalendar(updated, store);
      }
    }
    final issue = boyaCalendarIssue(data, store);
    if (issue != null) {
      partial = true;
    }
    courses.removeWhere(
      (id, _) => bykcAgendaConflicts(
        intervals[id]!,
        data.entries,
        courseId: id,
      ).isNotEmpty,
    );
  }
}
