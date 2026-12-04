import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:meta/meta.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_platform/ubaa_platform.dart';
import 'package:ubaa_app/src/contracts/backend.dart';
import 'package:ubaa_app/src/contracts/lifecycle.dart';
import '../state/activity.dart';
import '../state/state.dart' show ControllerState, LocalDataOwnerScope;
import '../state/types.dart'
    show AppPhase, LoginFormState, SessionRecoveryStatus;

mixin ControllerLocalData on ControllerState {
  @internal
  LocalDataOwnerScope get internalLocalDataOwnerScope =>
      LocalDataOwnerScope.capture(this);
}

mixin ControllerLogout on ControllerState {
  @override
  @internal
  Future<void> internalRevokeAccountForLogin(bool Function() current) async {
    final accounts = internalLocalAccountStore;
    final backend = internalBackend;
    if (accounts is SecureLocalAccountStore &&
        backend is SharedAccountReleaseBackend) {
      final snapshot =
          internalSharedAccountSnapshot ?? await accounts.capture();
      if (!current()) return;
      if (snapshot?.state.account != null) {
        final SharedAccountBinding revoked;
        try {
          revoked = await accounts.revokeBinding(snapshot!);
        } on LocalAccountConflict {
          if (current() && identical(internalSharedAccountSnapshot, snapshot)) {
            internalSharedAccountSnapshot = null;
          }
          rethrow;
        }
        if (current()) internalSharedAccountSnapshot = revoked.snapshot;
        await (backend as SharedAccountReleaseBackend).releaseSharedAccount(
          revoked,
        );
        return;
      }
    }
    if (current()) await accounts?.signOut();
  }

  @internal
  Future<void> internalLogoutController({
    required bool clearSavedCredential,
    Future<void> Function()? clearLocalData,
  }) async {
    if (internalDisposed || internalIsSigningOut) {
      if (clearSavedCredential)
        throw const BackendException(UbaaErrorCode.operationConflict);
      return;
    }
    final localBackend = internalBackend;
    if (localBackend is RawDiagnosticsLifecycle) {
      (localBackend as RawDiagnosticsLifecycle).endLocalSession();
    }
    internalClearCurrentSessionGrant();
    internalCancelLoginVerification(notify: false);
    internalSessionLifecycle.beginSignOut();
    internalLocalDataGeneration++;
    internalInPlaceLogin = false;
    internalInteractiveInPlace = false;
    internalCredentialRestoreAllowed = false;
    internalManualAuthenticationRequired = true;
    internalCancelNetworkChange();
    internalCancelDeferredRecovery();
    final activity = internalBeginOperationTransition(
      ControllerActivityKind.signOut,
    );
    internalSessionRecoveryStatus = SessionRecoveryStatus.signedOut;
    internalWriteCoordinator.clearLibraryReadbacks();
    internalUser = null;
    internalActiveRoutes = const <ConnectionMode>[];
    internalLoginForm = internalLoginForm.copyWith(password: '', captcha: '');
    internalResetFeatureSnapshots();
    internalSetPhase(AppPhase.login);
    (Object, StackTrace)? failure;
    Future<void> attempt(Future<void> Function() action) async {
      try {
        await action();
      } on Object catch (error, stackTrace) {
        failure ??= (error, stackTrace);
        if (internalDisposed) return;
        internalError = internalRecordFailure(
          error,
          DiagnosticOperation.logout,
          stackTrace: stackTrace,
        );
      }
    }

    // 先同步撤销日程代次，不能等待安全索引或后端工厂后才拒绝旧结果。
    final agendaClosed = attempt(internalCloseAgenda);
    var ownsCleanup = true;
    SharedAccountBinding? revokedBinding;
    final indexClosed = attempt(() async {
      final accounts = internalLocalAccountStore;
      final backend = internalBackend;
      final snapshot = internalSharedAccountSnapshot;
      if (accounts is SecureLocalAccountStore &&
          backend is SharedAccountBackend) {
        ownsCleanup = false;
        if (snapshot == null) throw const LocalAccountConflict();
        final revoked = await accounts.revokeBinding(snapshot);
        revokedBinding = revoked;
        internalSharedAccountSnapshot = revoked.snapshot;
        ownsCleanup = true;
      } else {
        await accounts?.signOut();
      }
    });
    try {
      await indexClosed;
      await internalBackendRebuildCompletion?.future;
      if (internalDisposed) {
        if (clearSavedCredential)
          throw const CredentialVaultException(
            CredentialVaultErrorCode.storageFailure,
          );
        return;
      }
      await agendaClosed;
      final backend = internalBackend;
      final revoked = revokedBinding;
      if (ownsCleanup &&
          revoked != null &&
          backend is SharedAccountLogoutBackend) {
        await attempt(
          () => (backend as SharedAccountLogoutBackend).logoutSharedAccount(
            revoked,
            clearCache: clearSavedCredential,
          ),
        );
      } else {
        await attempt(
          () => internalCloseOfflineAccount(
            remove: clearSavedCredential && ownsCleanup,
          ),
        );
        if (ownsCleanup) await attempt(internalBackend.logout);
      }
      if (clearSavedCredential && ownsCleanup) {
        if (internalDisposed)
          throw const CredentialVaultException(
            CredentialVaultErrorCode.storageFailure,
          );
        final cleanupSnapshot = await _clearSavedCredential(
          revokedBinding?.snapshot,
          attempt,
        );
        if (internalDisposed)
          throw const CredentialVaultException(
            CredentialVaultErrorCode.storageFailure,
          );
        if (clearLocalData != null) {
          await _runLocalDataCleanup(cleanupSnapshot, clearLocalData, attempt);
        }
      }
      if (!internalDisposed) {
        internalUser = null;
        internalActiveRoutes = const <ConnectionMode>[];
        internalLoginForm = clearSavedCredential && failure == null
            ? LoginFormState(routePolicy: internalLoginForm.routePolicy)
            : internalLoginForm.copyWith(password: '', captcha: '');
        if (!clearSavedCredential &&
            ownsCleanup &&
            internalCredentialVault.isAvailable) {
          await attempt(() async {
            final saved = await internalCredentialVault.read();
            if (internalDisposed || saved == null || !saved.isUsable) return;
            internalLoginForm = internalLoginForm.copyWith(
              username: saved.username,
              password: saved.password,
              rememberPassword: true,
              autoLogin: saved.autoLogin,
            );
          });
        }
        if (internalDisposed) return;
        internalResetFeatureSnapshots();
        internalSetPhase(AppPhase.login);
      }
      if (clearSavedCredential && failure != null) {
        Error.throwWithStackTrace(failure!.$1, failure!.$2);
      }
    } finally {
      await agendaClosed;
      internalSessionLifecycle.endSignOut();
      internalEndOperationTransition(activity);
    }
  }

  Future<LocalAccountSnapshot?> _clearSavedCredential(
    LocalAccountSnapshot? snapshot,
    Future<void> Function(Future<void> Function()) attempt,
  ) async {
    LocalAccountSnapshot? cleanupSnapshot;
    await attempt(
      () => internalMutateCredential(internalLifecycleEpoch, () async {
        final accounts = internalLocalAccountStore;
        if (accounts is SecureLocalAccountStore &&
            internalBackend is SharedAccountBackend) {
          if (snapshot == null) throw const LocalAccountConflict();
          await accounts.materials.coordinate(() async {
            if (!await accounts.validate(snapshot, requireRestore: false))
              throw const LocalAccountConflict();
            await internalCredentialVault.clear();
            cleanupSnapshot = await accounts.capture();
          });
        } else {
          await internalCredentialVault.clear();
        }
      }),
    );
    return cleanupSnapshot;
  }

  Future<void> _runLocalDataCleanup(
    LocalAccountSnapshot? cleanupSnapshot,
    Future<void> Function() clearLocalData,
    Future<void> Function(Future<void> Function()) attempt,
  ) => attempt(() async {
    final accounts = internalLocalAccountStore;
    if (accounts is SecureLocalAccountStore &&
        internalBackend is SharedAccountBackend) {
      if (cleanupSnapshot == null) throw const LocalAccountConflict();
      // Core 缓存已在前段清理；这里仅执行账号固定的本机偏好回调。
      await accounts.materials.coordinate(() async {
        if (!await accounts.validate(cleanupSnapshot, requireRestore: false))
          throw const LocalAccountConflict();
        await clearLocalData();
      });
    } else {
      await clearLocalData();
    }
  });
}
