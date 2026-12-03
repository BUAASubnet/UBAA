part of 'coordinator.dart';

extension _HomeSources on HomeCoordinator {
  Future<void> _refreshVisibleDay(
    int generation,
    Set<(int, String)> checked,
  ) async {
    while (!_disposed && generation == _generation && _active) {
      final epoch = _epoch;
      final date = _scheduleDates()
          .where(
            (d) => !checked.contains((epoch, d)) || !_dayAttempts.contains(d),
          )
          .firstOrNull;
      if (date == null) return;
      final pending = _dayTasks[date];
      final error = pending != null
          ? await pending
          : _dayAttempts.contains(date)
          ? _days[date]?.error
          : await _loadDay(date, force: true);
      if (_disposed || generation != _generation || !_active) return;
      // 旧刷新在途时，新代次仍需取得一次自己的日期结果。
      if (epoch != _epoch || !_dayAttempts.contains(date)) continue;
      checked.add((epoch, date));
      await _report(Future.value(error));
    }
  }

  Future<void> _restoreVisibleDay() async {
    final read = readCachedDay;
    if (read == null || !_active || !_readDays || _blocked) return;
    for (final date in _scheduleDates().toList()) {
      await _cachedDayTasks.putIfAbsent(date, () async {
        final generation = _generation, revision = _scheduleRevision;
        final result = await read(date);
        if (_disposed ||
            generation != _generation ||
            revision != _scheduleRevision ||
            result == null ||
            result.overview is! HomeScheduleOverview ||
            (result.overview! as HomeScheduleOverview).date != date) {
          return;
        }
        final previous = _days[date];
        final lastRead = previous?.evidence?.fetchedAt ?? previous?.updatedAt;
        final fetchedAt = result.evidence?.fetchedAt;
        if (lastRead != null &&
            (!_weeklySchedule || (fetchedAt?.isBefore(lastRead) ?? false))) {
          return;
        }
        _days[date] = _snapshot(FeatureId.schedule, result, previous);
        _schedule();
      });
    }
    // 补上今日后可能发现需要展示明日。
    if (_scheduleDates().any((date) => !_cachedDayTasks.containsKey(date))) {
      await _restoreVisibleDay();
    }
  }

  Map<FeatureId, FeatureSnapshot> _sources() {
    final sources = <FeatureId, FeatureSnapshot>{
      for (final f in [
        FeatureId.schedule,
        FeatureId.signin,
        FeatureId.spoc,
        FeatureId.judge,
        FeatureId.ygdk,
        FeatureId.exam,
        FeatureId.bykc,
        FeatureId.cgyy,
      ])
        if (featureAudience(f).matches(_accountScope))
          f: f == FeatureId.schedule && _weeklySchedule
              ? _scheduleState().snapshot
              : _snapshots[f] ?? FeatureSnapshot(feature: f),
    };
    for (final (source, feature, view) in [
      (
        HomeSupplement.bykcChosen,
        FeatureId.bykc,
        FeatureQueryView.bykcChosenCourses,
      ),
      (HomeSupplement.cgyyOrders, FeatureId.cgyy, FeatureQueryView.cgyyOrders),
    ]) {
      if (!_supplementEnabled(source)) continue;
      final result = _supplements[source];
      if (result != null)
        sources[feature] = _snapshot(
          feature,
          result,
          sources[feature],
          at: _supplementTimes[source],
          readContext: FeatureReadContext(
            query: FeatureQuery(view: view),
            requestRevision: _epoch,
          ),
        );
      if (_supplementTasks.containsKey(source) &&
          sources[feature]!.status != FeatureLoadStatus.loading) {
        sources[feature] = sources[feature]!.copyWith(
          status: FeatureLoadStatus.loading,
        );
      }
    }
    return sources;
  }

  bool _hasInvalidOrMissingWeek() {
    final result = _supplements[HomeSupplement.currentWeek];
    if (result == null ||
        result.error != null ||
        result.evidence?.complete == false) {
      return true;
    }
    final weeks = result.details
        .map((detail) => detail.presentation)
        .whereType<WeekPresentation>();
    if (weeks.length != 1) return true;
    final week = weeks.single;
    final start = homeParseDate(week.startDate);
    return !week.current || start == null || homeWeekOn([week], start) == null;
  }

  Future<UiError?> _load(HomeSupplement source, {bool force = false}) {
    if (_supplementTasks[source] case final pending?) return pending;
    final generation = _generation, epoch = _epoch;
    final done = Completer<UiError?>();
    _supplementTasks[source] = done.future;
    _supplementAttempts.add(source);
    if (!_inSchedule) _publish();
    unawaited(() async {
      UiError? outcome;
      try {
        final result = await loadSupplement(source, force);
        if (_disposed || generation != _generation) return;
        if (result.error != null && epoch != _epoch) {
          _supplementAttempts.remove(source);
          if (_active && !_blocked && (_online || _refresh != null)) {
            _supplementTasks.remove(source);
            outcome = await _load(source, force: force || _refresh != null);
          }
          return;
        }
        outcome = result.error;
        final old = _supplements[source];
        final recoveringWeek =
            source == HomeSupplement.currentWeek && _hasInvalidOrMissingWeek();
        _supplements[source] = _retain(result, old);
        if (result.error == null) _supplementTimes[source] = clock();
        _dirtyProjection = true;
        final ygdkStatus = _snapshots[FeatureId.ygdk]?.status;
        if (recoveringWeek &&
            !_hasInvalidOrMissingWeek() &&
            epoch == _epoch &&
            _active &&
            !_blocked &&
            _online &&
            !_ygdkAutoRetriedForWeek &&
            featureAudience(FeatureId.ygdk).matches(_accountScope) &&
            (ygdkStatus == FeatureLoadStatus.failure ||
                ygdkStatus == FeatureLoadStatus.idle)) {
          _ygdkAutoRetriedForWeek = true;
          unawaited(retryMain(FeatureId.ygdk));
        }
      } on Object catch (error) {
        if (!_disposed && generation == _generation) {
          final failure = _failure(error);
          outcome = failure.error;
          _supplements[source] = _retain(failure, _supplements[source]);
        }
      } finally {
        if (identical(_supplementTasks[source], done.future))
          _supplementTasks.remove(source);
        done.complete(outcome);
        _schedule();
      }
    }());
    return done.future;
  }

  void _restoreWeek() {
    final read = readCachedWeek;
    if (read == null || !_active) return;
    final generation = _generation;
    _cachedWeekTask = () async {
      try {
        final result = await read(_now);
        if (_disposed || generation != _generation || result == null) return;
        final previous = _supplements[HomeSupplement.currentWeek];
        if (previous != null &&
            previous.evidence?.origin != DataOrigin.persisted)
          return;
        _supplements[HomeSupplement.currentWeek] = result;
        _dirtyProjection = true;
        _schedule();
      } on Object {
        // 本机读取错误由 Controller 记录，缺失缓存不阻塞在线来源。
      }
    }();
  }

  HomeScheduleState _scheduleState() {
    final now = homeCampusTime(_now), date = homeDateKey(now);
    final today =
        _snapshots[FeatureId.schedule] ??
        const FeatureSnapshot(feature: FeatureId.schedule);
    final matches =
        !_weeklySchedule &&
        (today.evidence?.scopeDate ?? _observedToday) == date;
    final current = matches ? today : _days[date];
    final courses =
        current?.details
            .where((d) => d.presentation is TodayCoursePresentation)
            .toList() ??
        const <FeatureDetail>[];
    final complete =
        current != null &&
        current.evidence?.complete != false &&
        (current.status == FeatureLoadStatus.success ||
            current.status == FeatureLoadStatus.empty ||
            current.updatedAt != null);
    final tomorrow =
        _readDays &&
        complete &&
        (courses.isEmpty || homeCoursesFinished(courses, now, now));
    final target = tomorrow ? DateTime(now.year, now.month, now.day + 1) : now;
    final key = homeDateKey(target), remote = tomorrow || !matches;
    final snapshot = remote
        ? _days[key] ?? const FeatureSnapshot(feature: FeatureId.schedule)
        : today;
    return HomeScheduleState(
      date: key,
      tomorrow: tomorrow,
      remote: remote,
      snapshot:
          _dayTasks.containsKey(key) &&
              snapshot.status != FeatureLoadStatus.loading
          ? snapshot.copyWith(status: FeatureLoadStatus.loading)
          : snapshot,
    );
  }

  Iterable<String> _scheduleDates() sync* {
    final schedule = _scheduleState();
    // 已展示明日也需核对今日，新增的实验课可能让首页切回今日。
    if (_weeklySchedule && schedule.tomorrow) {
      yield homeDateKey(homeCampusTime(_now));
    }
    if (schedule.remote) yield schedule.date;
  }

  Future<UiError?> _loadDay(String date, {bool force = false}) {
    if (_dayTasks[date] case final pending?) return pending;
    final generation = _generation, epoch = _epoch;
    final revision = _scheduleRevision;
    final done = Completer<UiError?>();
    _dayTasks[date] = done.future;
    _dayAttempts.add(date);
    if (!_inSchedule) _publish();
    unawaited(() async {
      UiError? outcome;
      try {
        var result = await loadDay(date, force);
        if (_disposed || generation != _generation) return;
        if (epoch != _epoch || revision != _scheduleRevision) {
          _dayAttempts.remove(date);
          return;
        }
        if (result.error == null &&
            (result.overview is! HomeScheduleOverview ||
                (result.overview! as HomeScheduleOverview).date != date)) {
          result = const FeatureResult.failure(
            UiError(
              code: UbaaErrorCode.invalidInput,
              title: '课表暂不可用',
              message: '课表日期未确认',
              retryable: true,
            ),
          );
        }
        outcome = result.error;
        _days[date] = _snapshot(FeatureId.schedule, result, _days[date]);
      } on Object catch (error) {
        if (!_disposed && generation == _generation) {
          if (epoch != _epoch || revision != _scheduleRevision) {
            _dayAttempts.remove(date);
            return;
          }
          final failure = _failure(error);
          outcome = failure.error;
          _days[date] = _snapshot(FeatureId.schedule, failure, _days[date]);
        }
      } finally {
        if (identical(_dayTasks[date], done.future)) _dayTasks.remove(date);
        done.complete(outcome);
        _schedule();
      }
    }());
    return done.future;
  }
}

FeatureResult _failure(Object error) => FeatureResult.failure(
  error is UiError
      ? error
      : const UiError(
          code: UbaaErrorCode.internalError,
          title: '读取失败',
          message: '暂时无法更新，请稍后重试',
          retryable: true,
        ),
);

FeatureResult _retain(FeatureResult result, FeatureResult? previous) =>
    result.error != null &&
        result.details.isEmpty &&
        result.overview == null &&
        previous != null &&
        (previous.details.isNotEmpty ||
            previous.overview != null ||
            previous.evidence != null)
    ? FeatureResult.partial(
        error: result.error!,
        details: previous.details,
        overview: previous.overview,
        evidence: previous.evidence,
        resolvedRoute: previous.resolvedRoute,
        pagination: previous.pagination,
      )
    : result;

FeatureSnapshot _snapshot(
  FeatureId feature,
  FeatureResult result,
  FeatureSnapshot? previous, {
  DateTime? at,
  FeatureReadContext? readContext,
}) {
  if (result.error != null &&
      result.evidence == null &&
      result.details.isEmpty &&
      result.overview == null &&
      previous != null &&
      (previous.updatedAt != null || previous.evidence != null)) {
    return previous.copyWith(
      status: FeatureLoadStatus.stale,
      error: result.error,
    );
  }
  return FeatureSnapshot(
    feature: feature,
    readContext: readContext,
    status: result.error != null
        ? (result.evidence != null ||
                  result.details.isNotEmpty ||
                  result.overview != null
              ? FeatureLoadStatus.stale
              : FeatureLoadStatus.failure)
        : result.evidence?.complete == false ||
              result.evidence?.origin == DataOrigin.persisted
        ? FeatureLoadStatus.stale
        : result.isEmpty
        ? FeatureLoadStatus.empty
        : FeatureLoadStatus.success,
    details: result.details,
    overview: result.overview,
    summary: result.summary,
    error: result.error,
    evidence: result.evidence,
    resolvedRoute: result.resolvedRoute,
    pagination: result.pagination,
    updatedAt:
        result.evidence?.fetchedAt ??
        (result.error == null ? at ?? DateTime.now() : previous?.updatedAt),
  );
}
