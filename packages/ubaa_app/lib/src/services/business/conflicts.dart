part of 'job.dart';

extension BusinessConflicts on BusinessJob {
  /// 代选时使用与博雅列表相同的日程发生项，排除时间不明、与已有安排冲突的课程。
  Future<Set<int>> conflicts(FeatureResult data) async {
    final blocked = <int>{};
    final intervals = <int, BykcCourseInterval>{};
    for (final row in data.details) {
      final course = row.presentation;
      final action = row.action<BykcSelectAction>();
      if (course is! BykcCoursePresentation ||
          action?.eligibility != ActionEligibility.allowed ||
          course.status != BykcCourseStatus.available ||
          course.id != action?.courseId ||
          course.selected == true ||
          !inTime(start: course.courseStartDate, end: course.courseEndDate) ||
          bykcDisplayedFull(course))
        continue;
      final time = BykcCourseInterval.parse(
        course.courseStartDate,
        course.courseEndDate,
      );
      if (time == null || !time.start.isAfter(clock.now())) {
        blocked.add(course.id);
      } else {
        intervals[course.id] = time;
      }
    }
    if (intervals.isEmpty) return blocked;
    final store = resources;
    final service = store?.agendaService;
    const incomplete = AiException('日程信息不完整，无法自动排除冲突。请刷新课表和考试后重试。');
    if (store == null ||
        service == null ||
        !identical(client, store.activeBridgeClient))
      throw incomplete;
    if (store.currentAgendaTerm.isEmpty) {
      if (!await current()) throw const AiException(businessCancelled);
      await store.refreshCoreSlot(
        CoreSlotId.scheduleTerms,
        userInitiated: false,
      );
      if (!await current() || !identical(client, store.activeBridgeClient))
        throw const AiException(businessCancelled);
      if (store.currentAgendaTerm.isEmpty ||
          store.scheduleTerms.value.data?.resolvedRoute != data.resolvedRoute)
        throw incomplete;
    }
    final first = intervals.values
        .map((i) => i.start)
        .reduce((a, b) => a.isBefore(b) ? a : b);
    final last = intervals.values
        .map((i) => i.end)
        .reduce((a, b) => a.isAfter(b) ? a : b);
    final query = AgendaQuery(
      route: data.resolvedRoute!,
      term: store.currentAgendaTerm,
      from: agendaDate(campusDate(first)),
      to: agendaDate(campusDate(last).add(const Duration(days: 1))),
      now: agendaTime(campusDate(clock.now())),
      includeHidden: false,
      ygdkEnabled: false,
      ygdkWeekDone: false,
      ygdkTermDone: false,
    );
    final result = await _withSchedule(service, query);
    if (!await current() || !identical(service, store.agendaService))
      throw const AiException(businessCancelled);
    final sources = result.sources.where(_calendarSource);
    if (result.schoolCacheFailure != null ||
        !sources.any((s) => s.feature == AgendaFeature.schedule) ||
        sources.any(
          (s) =>
              s.observations.isEmpty ||
              s.missingScopes.isNotEmpty ||
              s.unprojectableCount > 0 ||
              s.observations.any(
                (o) =>
                    scheduleExpired(o) ||
                    o.completeness == AgendaCompleteness.partial ||
                    !o.lastAttemptSucceeded,
              ),
        ))
      throw incomplete;
    for (final entry in intervals.entries) {
      if (bykcAgendaConflicts(
        entry.value,
        result.entries,
        courseId: entry.key,
      ).isNotEmpty)
        blocked.add(entry.key);
    }
    return blocked;
  }

  bool _calendarSource(AgendaSource source) => const {
    AgendaFeature.schedule,
    AgendaFeature.exam,
    AgendaFeature.bykc,
    AgendaFeature.cgyy,
  }.contains(source.feature);

  /// 周次和订单首页读回后才能知道还缺哪些周课表、哪些订单页。每个只读范围最多补读一次。
  Future<AgendaQueryResult> _withSchedule(
    AgendaService service,
    AgendaQuery query,
  ) async {
    final fetched = <Object>{};
    final catalogMore = more;
    try {
      while (true) {
        if (!await current() || !identical(service, resources?.agendaService))
          throw const AiException(businessCancelled);
        final result = await service.query(query);
        final pending = <Object>{};
        for (final source in result.sources.where(_calendarSource)) {
          for (final scope in [
            ...source.missingScopes,
            for (final o in source.observations)
              if (scheduleExpired(o)) o.scope,
          ]) {
            if (scope.route != query.route ||
                (scope.term != null && scope.term != query.term))
              throw const AiException(businessChanged);
            final key = _missingKey(scope, query.term);
            if (key != null && fetched.add(key)) pending.add(key);
          }
        }
        if (pending.isEmpty) return result;
        for (final key in pending) {
          final fresh = await read(key);
          if (fresh.resolvedRoute != query.route)
            throw const AiException(businessChanged);
        }
      }
    } finally {
      more = catalogMore;
    }
  }

  Object? _missingKey(AgendaCacheScope scope, String selectedTerm) {
    final term = scope.term ?? selectedTerm;
    if (scope.kind == AgendaCacheKind.bykcChosen) return CoreSlotId.bykcChosen;
    if (scope.kind == AgendaCacheKind.cgyyOrders &&
        scope.page != null &&
        scope.size != null)
      return CgyyOrdersKey(page: scope.page!, size: scope.size!);
    if (term.isEmpty) return null;
    if (scope.kind == AgendaCacheKind.exams) return ExamArrangementKey(term);
    if (scope.kind == AgendaCacheKind.scheduleWeeks)
      return ScheduleWeeksKey(term);
    if (scope.kind == AgendaCacheKind.scheduleWeek && scope.week != null)
      return ScheduleWeekKey(term: term, week: scope.week!);
    return null;
  }
}
