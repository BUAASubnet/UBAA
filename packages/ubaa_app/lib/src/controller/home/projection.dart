part of 'coordinator.dart';

extension _HomeProjection on HomeCoordinator {
  Future<void> _project() async {
    if (_disposed || !_active || _blocked || _projecting) return;
    _projecting = true;
    _dirtyProjection = false;
    final generation = _generation;
    final weeks =
        _supplements[HomeSupplement.currentWeek]?.details
            .map((d) => d.presentation)
            .whereType<WeekPresentation>()
            .toList() ??
        [];
    final request = HomeTodoRequest(
      snapshots: _sources(),
      now: _now,
      currentWeek: weeks.length == 1 ? weeks.single : null,
      currentWeekRoute: _supplements[HomeSupplement.currentWeek]?.resolvedRoute,
      reminder: featureAudience(FeatureId.ygdk).matches(_accountScope)
          ? _reminder
          : const YgdkReminderSettings(enabled: false),
    );
    final done = Completer<void>();
    _projectionDone = done.future;
    try {
      final result = await project(request);
      if (_disposed || generation != _generation || _blocked) return;
      if (_dirtyProjection) return;
      if (!sameTodos(_todos, result.todos)) _todos = result.todos;
      _projected = true;
      _projectionFailure = result.overlayFailure;
    } on Object catch (error) {
      if (_disposed ||
          generation != _generation ||
          _blocked ||
          _dirtyProjection)
        return;
      if (error is AgendaException &&
          error.failure == AgendaFailure.superseded) {
        _projectionRetry?.cancel();
        _projectionRetry = Timer(const Duration(milliseconds: 200), () {
          _dirtyProjection = true;
          _schedule();
        });
      } else {
        _projected = true;
        _projectionFailure = error;
      }
    } finally {
      _projecting = false;
      done.complete();
      if (_dirtyProjection) {
        _schedule();
      } else {
        _publish();
      }
    }
  }

  Future<void> _flushProjection() async {
    await _cachedWeekTask;
    await _restoreVisibleDay();
    while (!_disposed && !_blocked && _active) {
      if (_projecting) {
        await _projectionDone;
      } else if (_dirtyProjection) {
        await _project();
      } else {
        return;
      }
    }
  }
}
