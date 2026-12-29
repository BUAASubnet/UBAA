part of 'app_session.dart';

/// 只消费刷新提示。账号、凭据和本地数据库均由各自的权威存储重新核实。
final class _DesktopChanges {
  _DesktopChanges(this.session, this.accounts) {
    session.phase.addListener(_resume);
    session.loginVerification.addListener(_resume);
    try {
      _events = accounts.changes.listen(
        (_) => unawaited(_onChange()),
        onError: _report,
      );
    } on Object catch (error, stack) {
      // 不支持文件事件的文件系统仍会在应用回到前台时核对账号。
      _report(error, stack);
    }
  }

  final AppSession session;
  final DesktopAccountStore accounts;
  StreamSubscription<void>? _events;
  Future<void>? _active;
  bool _pending = false;

  bool get _ready =>
      !session.isDisposed &&
      (session.phase.value == AppPhase.home ||
          session.phase.value == AppPhase.login) &&
      session.loginVerification.value == null &&
      session._activeScope?.reauthenticatingInPlace != true;

  void _report(Object error, StackTrace stack) {
    if (!session.isDisposed) {
      session.diagnostics.capture(
        DiagnosticOperation.initialization,
        error,
        stack,
        background: true,
      );
    }
  }

  void _resume() {
    if (_pending && _ready) unawaited(refresh());
  }

  Future<void> _onChange() async {
    final scope = session._activeScope;
    final snapshot = scope?.sharedSnapshot;
    try {
      if (_ready &&
          scope != null &&
          snapshot != null &&
          await accounts.wasRevoked(snapshot) &&
          _ready &&
          identical(session._activeScope, scope) &&
          identical(scope.sharedSnapshot, snapshot)) {
        await session._closeSession(scope, null);
      }
      if (!session.isDisposed) await refresh();
    } on Object catch (error, stack) {
      _report(error, stack);
    }
  }

  Future<void> refresh() {
    _pending = true;
    return _active ??= _drain().whenComplete(() {
      _active = null;
      _resume();
    });
  }

  Future<void> _drain() async {
    while (_pending && _ready) {
      _pending = false;
      try {
        await _refresh();
      } on Object catch (error, stack) {
        _report(error, stack);
      }
    }
  }

  Future<void> _refresh() async {
    final scope = session._activeScope;
    final snapshot = await accounts.capture();
    if (!_ready || !identical(scope, session._activeScope)) return;
    final state = snapshot?.state;
    if (scope != null) {
      final captured = scope.sharedSnapshot;
      final previous = captured?.state;
      if (previous != null &&
          snapshot != null &&
          previous.generation == snapshot.state.generation &&
          previous.account?.id == snapshot.state.account?.id &&
          previous.canRestore == snapshot.state.canRestore) {
        final campus = snapshot.state.campusPreference;
        if (campus != null &&
            campus != session.accountScope.value.campusPreference) {
          await session.setCampusPreference(campus);
        }
        if (!scope.isActive) return;
        if (previous.mailRevision != snapshot.state.mailRevision) {
          await scope.reloadMailCredential();
        }
        if (!scope.isActive || !identical(scope.sharedSnapshot, captured))
          return;
        scope.sharedSnapshot = snapshot;
        await scope.store.reloadAllLocalAndMarkDynamicStale();
        if (scope.isActive) scope.store.notifyAgendaChanged();
        return;
      }
      // 对方已经撤销旧账号。只关闭当前窗口的句柄，不再发起全局退出。
      await session._closeSession(scope, null);
    }
    if (!_ready) return;
    await session.reconcileDesktopPreferences?.call();
    if (!_ready ||
        state?.canRestore != true ||
        state?.account == null ||
        session.phase.value != AppPhase.login)
      return;
    session._phase.value = AppPhase.checkingSession;
    await session._auth.releaseCandidate();
    if (!session.isDisposed)
      await session.bootstrap(triggerStartupRevalidation: false);
  }

  Future<void> dispose() async {
    session.phase.removeListener(_resume);
    session.loginVerification.removeListener(_resume);
    await _events?.cancel();
    await _active;
  }
}
