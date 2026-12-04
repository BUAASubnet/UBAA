import 'dart:async';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'backend.dart';
import 'package:ubaa_platform/shared_accounts.dart';
import 'recovery.dart';

/// 一次受控会话恢复可申请的最大期限。
const maxRequiredRecoveryDuration = Duration(minutes: 2);

/// 当前消费者已核实的本机身份与许可。代次由组合根维护。
final class RecoveryScope {
  const RecoveryScope({
    required this.accountAlias,
    required this.expectedUsername,
    required int accountGeneration,
    required this.routeGeneration,
    required this.backendGeneration,
    required this.credentialGeneration,
    required this.routePolicy,
    required this.allowAutomaticLogin,
    this.publishReusedSession = true,
    required bool Function() isCurrent,
    PersistentRecoveryScope? persistent,
  }) : _accountGeneration = accountGeneration,
       _isCurrent = isCurrent,
       _persistent = persistent,
       _currentBinding = null;

  /// 只能从安全索引捕获身份和许可，调用者不能用裸 alias 构造持久作用域。
  static Future<RecoveryScope> capture({
    required SecureLocalAccountStore accounts,
    LocalAccountSnapshot? snapshot,
    required int routeGeneration,
    required int backendGeneration,
    required int credentialGeneration,
    required RoutePolicy routePolicy,
    required bool allowAutomaticLogin,
    bool publishReusedSession = true,
    required bool Function() isCurrent,
  }) async {
    snapshot ??= await accounts.capture();
    if (!isCurrent() ||
        snapshot == null ||
        !snapshot.state.canRestore ||
        snapshot.state.account == null) {
      throw const RecoveryInterrupted(RecoveryStopReason.superseded);
    }
    final account = snapshot.state.account!;
    return RecoveryScope(
      accountAlias: account.id,
      expectedUsername: account.username,
      accountGeneration: snapshot.state.generation,
      routeGeneration: routeGeneration,
      backendGeneration: backendGeneration,
      credentialGeneration: credentialGeneration,
      routePolicy: routePolicy,
      allowAutomaticLogin: allowAutomaticLogin,
      publishReusedSession: publishReusedSession,
      isCurrent: isCurrent,
      persistent: PersistentRecoveryScope._(accounts, snapshot),
    );
  }

  /// 只采用显式登录取得的绑定，不能开启持久恢复。
  static RecoveryScope currentSession({
    required SharedAccountBinding binding,
    required int routeGeneration,
    required int backendGeneration,
    required int credentialGeneration,
    required RoutePolicy routePolicy,
    required bool publishReusedSession,
    required bool Function() isCurrent,
  }) {
    if (binding.isRevocation ||
        binding.snapshot.state.canRestore ||
        !isCurrent()) {
      throw const RecoveryInterrupted(RecoveryStopReason.superseded);
    }
    return RecoveryScope._currentSession(
      binding,
      routeGeneration: routeGeneration,
      backendGeneration: backendGeneration,
      credentialGeneration: credentialGeneration,
      routePolicy: routePolicy,
      publishReusedSession: publishReusedSession,
      isCurrent: isCurrent,
    );
  }

  RecoveryScope._currentSession(
    SharedAccountBinding binding, {
    required this.routeGeneration,
    required this.backendGeneration,
    required this.credentialGeneration,
    required this.routePolicy,
    required this.publishReusedSession,
    required bool Function() isCurrent,
  }) : accountAlias = binding.account.id,
       expectedUsername = binding.account.username,
       _accountGeneration = binding.generation,
       allowAutomaticLogin = false,
       _isCurrent = isCurrent,
       _persistent = null,
       _currentBinding = binding;

  final SharedAccountBinding? _currentBinding;

  Future<void> _validateCurrentBinding(SharedAccountBinding binding) async {
    if (!isCurrent)
      throw const RecoveryInterrupted(RecoveryStopReason.superseded);
    try {
      await binding.validate();
    } on LocalAccountConflict {
      throw const RecoveryInterrupted(RecoveryStopReason.superseded);
    }
    if (!isCurrent)
      throw const RecoveryInterrupted(RecoveryStopReason.superseded);
  }

  final PersistentRecoveryScope? _persistent;
  bool get isShared => _persistent != null;
  bool get isCurrentSession => _currentBinding != null;
  LocalAccountSnapshot? get sharedSnapshot =>
      _currentBinding?.snapshot ?? _persistent?.snapshot;
  Future<void> validateSharedState() async {
    if (_currentBinding case final binding?)
      return _validateCurrentBinding(binding);
    final persistent = _persistent;
    if (persistent != null &&
        !await persistent.accounts.validate(
          persistent.snapshot,
          authoritative: true,
        )) {
      throw const RecoveryInterrupted(RecoveryStopReason.superseded);
    }
  }

  Future<void> validatePersistent() async {
    if (_currentBinding case final binding?)
      return _validateCurrentBinding(binding);
    if (!isCurrent ||
        (_persistent != null &&
            !await _persistent.accounts.validate(
              _persistent.snapshot,
              authoritative: true,
            ))) {
      throw const RecoveryInterrupted(RecoveryStopReason.superseded);
    }
    if (!isCurrent)
      throw const RecoveryInterrupted(RecoveryStopReason.superseded);
  }

  Future<T> coordinateRecovery<T>(
    Future<T> Function() action,
    bool Function() active,
  ) async {
    final persistent = _persistent;
    if (persistent == null) return action();
    return persistent.accounts.materials.coordinator.recovery(
      action,
      isCurrent: active,
    );
  }

  /// 仅在恢复操作锁内的客户端重建边界调用。学校写资格不得使用此续接接口。
  Future<bool> adoptRecoverySuccessor() async {
    final persistent = _persistent;
    if (persistent == null) return false;
    final next = await persistent.accounts.recoverySuccessor(
      persistent.snapshot,
    );
    final changed =
        next.state.generation != persistent.snapshot.state.generation;
    persistent.snapshot = next;
    return changed;
  }

  /// 被拒凭据只撤销提交时的快照；旧失败不能取得新快照再撤销许可。
  Future<SharedAccountBinding?> revokeRejectedCredentials() async {
    final persistent = _persistent;
    if (persistent != null) {
      try {
        return await persistent.accounts.revokeBinding(persistent.snapshot);
      } on LocalAccountConflict {
        throw const RecoveryInterrupted(RecoveryStopReason.superseded);
      }
    }
    return null;
  }

  Future<SharedAccountBinding?> sharedBinding() async {
    final persistent = _persistent;
    return persistent == null
        ? null
        : persistent.accounts.bindSnapshot(persistent.snapshot);
  }

  Future<void> publishRecovery() async {
    final persistent = _persistent;
    if (persistent != null)
      persistent.snapshot = await persistent.accounts.refreshIfCurrent(
        persistent.snapshot,
      );
  }

  Future<void> commitDelivery(void Function() deliver) async {
    if (_currentBinding case final binding?) {
      try {
        await binding.commit(() {
          if (!isCurrent)
            throw const RecoveryInterrupted(RecoveryStopReason.superseded);
          deliver();
        });
      } on LocalAccountConflict {
        throw const RecoveryInterrupted(RecoveryStopReason.superseded);
      }
      return;
    }
    final persistent = _persistent;
    if (persistent == null) {
      if (isCurrent)
        deliver();
      else
        throw const RecoveryInterrupted(RecoveryStopReason.superseded);
    } else {
      await persistent.accounts.commitIfCurrent(persistent.snapshot, () {
        if (!isCurrent)
          throw const RecoveryInterrupted(RecoveryStopReason.superseded);
        deliver();
      });
    }
  }

  final String accountAlias;
  final String expectedUsername;
  final int _accountGeneration;
  int get accountGeneration =>
      _persistent?.snapshot.state.generation ?? _accountGeneration;
  final int routeGeneration;
  final int backendGeneration;
  final int credentialGeneration;
  final RoutePolicy routePolicy;
  final bool allowAutomaticLogin;

  /// 单项目标校验沿用主会话代次；真正重新登录仍须发布新代次。
  final bool publishReusedSession;
  final bool Function() _isCurrent;
  bool get isCurrent => _isCurrent();

  Object get key => (
    accountAlias,
    expectedUsername,
    _accountGeneration,
    routeGeneration,
    backendGeneration,
    credentialGeneration,
    routePolicy,
    allowAutomaticLogin,
    publishReusedSession,
    _currentBinding != null,
  );
  Object get credentialKey =>
      (accountAlias, _accountGeneration, credentialGeneration);
  bool accepts(UserSummary profile) =>
      profile.username == expectedUsername ||
      profile.schoolId == expectedUsername;
  bool acceptsRoute(ConnectionMode route) => switch (routePolicy) {
    RoutePolicy.auto => true,
    RoutePolicy.direct => route == ConnectionMode.direct,
    RoutePolicy.webvpn => route == ConnectionMode.webvpn,
  };
  @override
  String toString() => 'RecoveryScope([REDACTED])';
}

enum RecoveryDisposition { reused, reauthenticated }

final class RecoveryResult {
  const RecoveryResult(
    this.session,
    this.disposition, {
    this.scope,
    this.backend,
    this.sharedBindingRebound = false,
  });
  final RecoveryScope? scope;
  final RequiredSessionBackend? backend;
  final RecoveredRouteSession session;
  final RecoveryDisposition disposition;
  final bool sharedBindingRebound;
}

enum RecoveryStopReason { cancelled, deadline, superseded, closed }

final class RecoveryInterrupted extends BackendException {
  const RecoveryInterrupted(this.reason)
    : super(
        reason == RecoveryStopReason.deadline
            ? UbaaErrorCode.timeout
            : UbaaErrorCode.operationConflict,
        retryable: false,
      );
  final RecoveryStopReason reason;
}

/// 取消只属于一个消费者，不代表注销共享账号。
final class RecoveryCancellation {
  bool _cancelled = false;
  final _listeners = <void Function()>{};
  bool get isCancelled => _cancelled;
  void cancel() {
    if (_cancelled) return;
    _cancelled = true;
    for (final listener in _listeners.toList()) {
      listener();
    }
    _listeners.clear();
  }

  void Function() listen(void Function() listener) {
    if (_cancelled) {
      listener();
      return () {};
    }
    _listeners.add(listener);
    return () => _listeners.remove(listener);
  }
}

/// 一个底层操作的管理柄。完成后释放，取消与释放分别表达。
abstract interface class RequiredRecoveryOperation {
  Future<RecoveredRouteSession> get result;
  void cancel();
  void dispose();
}

abstract interface class ControlledRequiredSessionBackend
    implements RequiredSessionBackend {
  RequiredRecoveryOperation startRequiredRecovery(
    FeatureId feature,
    Duration limit,
  );
  RequiredRecoveryOperation startRequiredLogin(
    ConnectionMode route,
    LoginInput input,
    Duration limit,
  );
}

/// 关闭的有界等待结果；尚未返回的材料或同步 I/O 继续由服务保管。
final class RecoveryCloseResult {
  const RecoveryCloseResult(this.pendingOperations);
  final int pendingOperations;
  bool get settled => pendingOperations == 0;
}

/// 持久绑定只由 RecoveryScope.capture 创建，代次变更只用于恢复继任。
final class PersistentRecoveryScope {
  PersistentRecoveryScope._(this.accounts, this.snapshot);
  final SecureLocalAccountStore accounts;
  LocalAccountSnapshot snapshot;
}

/// 完整恢复目标沿用相同的期限、取消和单次控制柄。
abstract interface class ControlledRequiredTargetSessionBackend
    implements ControlledRequiredSessionBackend, RequiredTargetSessionBackend {
  RequiredRecoveryOperation startTargetRecovery(
    RecoveryTarget target,
    Duration limit,
  );
}
