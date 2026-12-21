import 'package:flutter/foundation.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_domain/ubaa_domain.dart';

/// 将导入槽和显式导入结果按学期投影给课表页。
final class HostScheduleImports {
  HostScheduleImports(this._session) {
    _session.scheduleImportProgress.addListener(_updateProgress);
  }

  final AuthenticatedSession _session;
  final _revision = ValueNotifier<int>(0);
  final _imports = <String, ScheduleImportState>{};
  String? _runningTerm;
  int _generation = 0;
  bool _disposed = false;

  ResourceStore get _store => _session.store;
  late final state = ComputedListenable<Map<String, ScheduleImportState>>(
    dependencies: [
      _revision,
      _store.importedSchedule,
      _store.scheduleTerms,
      _store.scheduleWeeks,
    ],
    compute: _project,
    equals: mapEquals,
  );

  Map<String, ScheduleImportState> _project() {
    final term = _store.activeTermCode;
    final slot = _store.importedSchedule.value;
    return {
      if (term != null && _imports.isEmpty && slot.data?.isNotEmpty == true)
        term: const ScheduleImportState(status: ScheduleImportStatus.saved),
      ..._imports,
    };
  }

  Future<void> save(String term) async {
    term = term.trim();
    _imports.addAll(_project());
    if (_runningTerm case final previous?) cancel(previous);
    final generation = ++_generation;
    _session.scheduleImportProgress.value = null;
    _runningTerm = term;
    _imports[term] = const ScheduleImportState(
      status: ScheduleImportStatus.running,
    );
    _revision.value++;
    bool isCurrent() =>
        !_disposed && _session.isActive && generation == _generation;
    void finish(ScheduleImportState result) {
      if (!isCurrent()) return;
      _imports[term] = result;
      _runningTerm = null;
      _revision.value++;
    }

    try {
      _session.checkCurrent();
      await _store.refreshCoreSlot(
        CoreSlotId.importedSchedule,
        scopeKey: term,
        userInitiated: true,
        forceRefresh: true,
        supersedeInFlight: true,
      );
      if (!isCurrent()) return;
      final slot = _store.importedSchedule.value;
      if (slot.issue case final issue?) throw issue;
      finish(
        ScheduleImportState(
          status: slot.hasData
              ? ScheduleImportStatus.saved
              : ScheduleImportStatus.cancelled,
        ),
      );
    } on Object catch (error) {
      final issue = error is UiError
          ? error
          : UbaaErrorMapper.fromObject(error);
      final previous = _imports[term]?.progress;
      finish(
        ScheduleImportState(
          status: ScheduleImportStatus.failed,
          progress: issue.cacheFailure == null
              ? previous
              : ScheduleImportProgress(
                  term: term,
                  completedWeeks: previous?.completedWeeks ?? 0,
                  totalWeeks: previous?.totalWeeks,
                  finished: true,
                  route: issue.resolvedRoute ?? previous?.route,
                  saveFailure: issue.cacheFailure,
                ),
          error: issue,
        ),
      );
      throw issue;
    }
  }

  void _updateProgress() {
    final progress = _session.scheduleImportProgress.value;
    if (progress == null ||
        progress.term != _runningTerm ||
        !_session.isActive) {
      return;
    }
    _imports[progress.term] = ScheduleImportState(
      status: ScheduleImportStatus.running,
      progress: progress,
    );
    _revision.value++;
  }

  void cancel(String term) {
    if (_runningTerm != term) return;
    _generation++;
    _runningTerm = null;
    _imports[term] = const ScheduleImportState(
      status: ScheduleImportStatus.cancelled,
    );
    _store.importedSchedule.cancelInFlight();
    _revision.value++;
  }

  void dispose() {
    _disposed = true;
    _session.scheduleImportProgress.removeListener(_updateProgress);
    state.dispose();
    _revision.dispose();
  }
}
