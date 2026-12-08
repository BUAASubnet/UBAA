import 'package:flutter/foundation.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_domain/ubaa_domain.dart';

/// 将导入槽和显式导入结果按学期投影给课表页。
final class HostScheduleImports {
  HostScheduleImports(this._session) {
    _session.scheduleImportProgress.addListener(_updateProgress);
  }

  final AppSession _session;
  final _revision = ValueNotifier<int>(0);
  final _imports = <String, ScheduleImportState>{};
  String? _owner;
  String? _runningTerm;
  int _generation = 0;
  bool _disposed = false;

  ResourceStore get _store => _session.store;
  late final state = ComputedListenable<Map<String, ScheduleImportState>>(
    dependencies: [
      _revision,
      _session.user,
      _session.phase,
      _store.importedSchedule,
      _store.scheduleTerms,
      _store.scheduleWeeks,
    ],
    compute: _project,
    equals: mapEquals,
  );

  Map<String, ScheduleImportState> _project() {
    if (_owner != _session.localAccountId) {
      _owner = _session.localAccountId;
      _imports.clear();
      _generation++;
      _runningTerm = null;
    }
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
    final owner = _session.localAccountId;
    final generation = ++_generation;
    _session.clearScheduleImportProgress();
    _runningTerm = term;
    _imports[term] = const ScheduleImportState(
      status: ScheduleImportStatus.running,
    );
    _revision.value++;
    bool isCurrent() =>
        !_disposed &&
        _session.localAccountId == owner &&
        generation == _generation;
    void finish(ScheduleImportState result) {
      if (!isCurrent()) return;
      _imports[term] = result;
      _runningTerm = null;
      _revision.value++;
    }

    try {
      if (owner == null) {
        throw const BackendException(UbaaErrorCode.authenticationRequired);
      }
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
      finish(
        ScheduleImportState(status: ScheduleImportStatus.failed, error: issue),
      );
      throw issue;
    }
  }

  void _updateProgress() {
    final progress = _session.scheduleImportProgress.value;
    if (progress == null ||
        progress.term != _runningTerm ||
        _owner != _session.localAccountId)
      return;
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
