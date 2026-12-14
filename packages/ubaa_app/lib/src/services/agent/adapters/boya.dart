part of 'domain_reader.dart';

extension BoyaRead on DomainReader {
  Future<BridgeAcademicPage> boya(BridgeAcademicRequest request) async {
    if (store.effectiveGraduate == true) _changed();
    if (request.scope == BridgeAcademicScope.boyaProgress) {
      final data = await feature(const BykcStatisticsKey());
      return BridgeAcademicPage(
        progress: [
          for (final row in data.details)
            if (row.presentation case BykcCategoryPresentation item)
              BridgeBoyaProgress(
                category:
                    item.subCategoryName ?? item.categoryName ?? row.title,
                completed: item.passedCount,
                required_: item.requiredCount,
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
          for (final row in data.details)
            if (row.presentation case BykcChosenPresentation item)
              BridgeBoyaFact(
                target: BridgeAcademicTarget(
                  key: 'boya:${item.courseId}',
                  courseId: '${item.courseId}',
                  recordId: item.recordId,
                  route: data.resolvedRoute?.name ?? '',
                  title: item.courseName,
                ),
                title: item.courseName,
                category: item.subCategory ?? item.category,
                start: item.courseStartDate,
                end: item.courseEndDate,
                campus: item.fullDetail?.audienceCampuses ?? const [],
                location: item.coursePosition,
                status: item.fullDetail?.status.name,
                state: 'enrolled',
                checkin: item.checkin,
                capacity: item.fullDetail?.courseMaxCount,
                selected: item.fullDetail?.courseCurrentCount,
              ),
        ],
        partial: partial,
        stale: stale,
      );
    }
    return _available(request);
  }

  Future<BridgeAcademicPage> _available(BridgeAcademicRequest request) async {
    final courses = <int, BykcCoursePresentation>{};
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
      for (final row in data.details) {
        final item = row.presentation;
        if (item is! BykcCoursePresentation ||
            item.status != BykcCourseStatus.available ||
            item.selected == true ||
            bykcDisplayedFull(item))
          continue;
        final action = row.action<BykcSelectAction>();
        if (action != null &&
                (action.eligibility != ActionEligibility.allowed ||
                    action.courseId != item.id) ||
            request.fitFree == true && action == null)
          continue;
        if (courses.containsKey(item.id)) partial = true;
        courses[item.id] = item;
      }
      if (paging == null ||
          !(paging.hasMore ?? page < paging.effectiveTotalPages))
        break;
      if (data.details.isEmpty) {
        partial = true;
        break;
      }
    }
    if (request.fitFree == true) await _fit(courses, route);
    return BridgeAcademicPage(
      boya: [
        for (final item in courses.values)
          BridgeBoyaFact(
            target: BridgeAcademicTarget(
              key: 'boya:${item.id}',
              courseId: '${item.id}',
              route: route?.name ?? '',
              title: item.courseName,
            ),
            title: item.courseName,
            category: item.categoryDisplayName,
            start: item.courseStartDate,
            end: item.courseEndDate,
            campus: item.audienceCampuses,
            location: item.coursePosition,
            status: item.status.name,
            state: 'available',
            capacity: item.courseMaxCount,
            selected: item.courseCurrentCount,
          ),
      ],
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
      // 槽位在空响应时会保留旧值，必须核实本次只读响应本身。
      final fresh = await client.fetchCoreSlot(
        CoreSlotId.bykcChosen,
        forceRefresh: true,
      );
      if (!await active() ||
          fresh is! FeatureResult ||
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
    Map<int, BykcCoursePresentation> courses,
    ConnectionMode? route,
  ) async {
    final intervals = <int, BykcCourseInterval>{};
    courses.removeWhere((id, c) {
      final span = BykcCourseInterval.parse(c.courseStartDate, c.courseEndDate);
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
