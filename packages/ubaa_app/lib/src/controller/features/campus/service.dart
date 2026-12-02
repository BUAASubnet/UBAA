import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_platform/ubaa_platform.dart' show DiagnosticOperation;
import '../../../contracts/recovery.dart';

/// 绑定创建时的账号代次；账号或会话变化后，旧页面的请求与结果都被拒绝。
class GuardedCampusAccountService implements CampusAccountService {
  GuardedCampusAccountService(
    this.delegate,
    this.current, {
    this.onRejected,
    this.read,
    this.syncAccountScope,
  });
  final ServiceRead? read;
  final Future<void> Function()? syncAccountScope;
  final CampusAccountService delegate;
  final bool Function() current;
  final void Function(Object)? onRejected;

  void _check() {
    if (!current()) {
      throw const UiError(
        code: UbaaErrorCode.operationConflict,
        title: '登录状态已变化',
        message: '登录状态已变化，请下拉刷新',
      );
    }
  }

  Future<T> _run<T>(Future<T> Function() call) async {
    _check();
    try {
      final result = await call();
      _check();
      return result;
    } on Object catch (error) {
      if (current()) onRejected?.call(error);
      rethrow;
    }
  }

  /// 本机快照只在账号代次未变时交给页面，失效时返回空快照。
  @override
  Future<CampusAccountSnapshot> cached() async {
    if (!current()) return const CampusAccountSnapshot();
    final value = await delegate.cached();
    if (current() && value.identity != null) await syncAccountScope?.call();
    return current() ? value : const CampusAccountSnapshot();
  }

  Future<T> _read<T>(
    RecoveryTarget target,
    DiagnosticOperation operation,
    Future<T> Function() call,
  ) async {
    _check();
    return read?.call(target, operation, () => _run(call)) ?? _run(call);
  }

  @override
  Future<PortalIdentity> identity() =>
      _readPortal(DiagnosticOperation.portalIdentity, delegate.identity);
  @override
  Future<CampusMetrics> metrics() =>
      _readPortal(DiagnosticOperation.portalMetrics, delegate.metrics);

  Future<T> _readPortal<T>(
    DiagnosticOperation operation,
    Future<T> Function() call,
  ) async {
    final value = await _read(RecoveryTarget.portal, operation, call);
    if (current()) await syncAccountScope?.call();
    _check();
    return value;
  }

  @override
  Future<NetworkUsage> networkUsage() => _read(
    RecoveryTarget.network,
    DiagnosticOperation.networkUsage,
    delegate.networkUsage,
  );
}
