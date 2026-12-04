import 'dart:async';
import 'package:meta/meta.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_platform/ubaa_platform.dart';
import 'package:ubaa_app/src/contracts/backend.dart';
import 'package:ubaa_app/src/contracts/lifecycle.dart';
import '../state/read_scope.dart';
import '../state/state.dart';
import '../state/types.dart';

/// 登录完成只由本模块提交终态；验证码清理不会撤销本模块的完成 token。
mixin ControllerAuthenticationCompletion on ControllerState {
  Object? _activeCompletion;

  @internal
  Future<void> internalCompleteAuthenticatedLogin(
    LoginInput input,
    UserSummary? profile,
    int epoch, {
    ConnectionMode? resolvedRoute,
    Future<void> Function(bool)? finishDiagnostics,
  }) async {
    final scope = internalCaptureSessionScope();
    if (!scope.isCurrent || scope.lifecycle != epoch) return;
    final token = Object();
    _activeCompletion = token;
    bool current() => identical(_activeCompletion, token) && scope.isCurrent;
    try {
      final username = _matchingLoginUsername(profile, input.username.trim());
      if (internalLocalAccountStore != null && username == null) {
        // 身份拒绝独立于本机清理结果；先关闭 UI/写资格，再结束旧账号入口。
        _releaseCompletionLoading();
        internalError = internalRecordFailure(
          BackendException(
            UbaaErrorCode.authenticationRequired,
            resolvedRoute: resolvedRoute,
            authStage: AuthFailureStage.identityValidation,
            authReason: profile == null
                ? AuthFailureReason.identityResponseInvalid
                : AuthFailureReason.identityMismatch,
          ),
          DiagnosticOperation.login,
        );
        internalEndAuthTelemetry(error: internalError, route: resolvedRoute);
        await internalRejectMismatchedAccount();
        return;
      }
      await _acceptAuthenticatedLogin(
        input,
        profile,
        scope,
        current,
        username: username ?? input.username.trim(),
        finishDiagnostics: finishDiagnostics,
      );
      if (current()) {
        internalEndAuthTelemetry(
          route: resolvedRoute ?? internalActiveRoutes.singleOrNull,
        );
      }
    } on Object catch (error, stackTrace) {
      if (!current()) return;
      internalError = internalRecordFailure(
        error,
        DiagnosticOperation.login,
        stackTrace: stackTrace,
      );
      internalEndAuthTelemetry(
        error: internalError,
        route: resolvedRoute,
        stackTrace: stackTrace,
      );
      internalSessionRecoveryStatus = SessionRecoveryStatus.needsLogin;
      internalManualAuthenticationRequired = true;
      internalActiveRoutes = const [];
      final preserveHome = internalInPlaceLogin && internalUser != null;
      _releaseCompletionLoading();
      internalSetPhase(preserveHome ? AppPhase.home : AppPhase.login);
    } finally {
      if (identical(_activeCompletion, token)) _activeCompletion = null;
    }
  }

  void _releaseCompletionLoading() {
    internalInteractiveInPlace = false;
    internalInPlaceLogin = false;
    internalReleaseLoginSecret();
  }

  Future<void> _acceptAuthenticatedLogin(
    LoginInput input,
    UserSummary? profile,
    SessionScope scope,
    bool Function() current, {
    required String username,
    required Future<void> Function(bool)? finishDiagnostics,
  }) async {
    if (internalUser?.username != null && internalUser!.username != username ||
        internalLocalAccount != null &&
            internalLocalAccount!.username != username) {
      internalResetAccountScope();
      internalWriteCoordinator.clearLibraryReadbacks();
    }
    if (internalLocalAccount != null &&
        internalLocalAccount!.username != username) {
      internalClearCurrentSessionGrant();
      // 原位换账号不能让旧账号的内容继续挂在新身份下面。
      internalUser = null;
      internalResetFeatureSnapshots(advanceLifecycle: false);
      internalNotify();
      // 已核实新身份，立即关闭旧日程，避免安全存储等待期间交付旧结果。
      final accounts = internalLocalAccountStore;
      final sharedRevocationHandled =
          accounts is SecureLocalAccountStore &&
          scope.backend is SharedAccountReleaseBackend;
      await Future.wait<void>([
        if (!sharedRevocationHandled && accounts != null) accounts.signOut(),
        internalCloseOfflineAccount(),
      ]);
      if (!current()) return;
      internalLocalAccount = null;
    }
    internalUser = profile ?? UserSummary(username: username);
    final retainedState = await _persistLoginCredential(
      input,
      scope,
      current,
      username,
    );
    if (!current()) return;
    final accepted = await internalRetainCurrentAccount(
      username: username,
      retainSession: input.rememberPassword,
      retainedState: retainedState,
    );
    if (!current()) return;
    await internalSyncAccountScope();
    if (!current()) return;
    if (internalError == null) internalAutomaticCredentialBlocked = false;
    internalManualAuthenticationRequired = false;
    internalSessionRecoveryStatus = SessionRecoveryStatus.ready;
    internalScheduleRefreshAttemptedAt = null;
    _releaseCompletionLoading();
    internalSetPhase(AppPhase.home);
    if (finishDiagnostics != null) {
      await finishDiagnostics(accepted && current());
      if (!current()) return;
    }
    unawaited(
      internalAutomaticSchoolAction(
        () => internalQueueProfileRefresh(force: true),
      ),
    );
    if (current())
      unawaited(internalAutomaticSchoolAction(internalRefreshHome));
  }

  Future<LocalAccountState?> _persistLoginCredential(
    LoginInput input,
    SessionScope scope,
    bool Function() current,
    String username,
  ) async {
    LocalAccountState? retainedState;
    try {
      if (input.rememberPassword && internalCredentialVault.isAvailable) {
        final credential = Credential(
          username: username,
          password: input.password,
          autoLogin: input.autoLogin,
        );
        final accounts = internalLocalAccountStore;
        await internalMutateCredential(scope.lifecycle, () async {
          if (accounts is SecureLocalAccountStore) {
            await accounts.materials.coordinate(() async {
              await internalCredentialVault.write(credential);
              retainedState = await accounts.retain(
                username,
                retainSession: true,
              );
            });
          } else {
            await internalCredentialVault.write(credential);
          }
        });
      } else if (!input.rememberPassword) {
        await internalMutateCredential(
          scope.lifecycle,
          internalCredentialVault.clear,
        );
      }
    } on Object catch (error, stackTrace) {
      retainedState = null;
      if (!current()) return null;
      internalRecordFailure(
        error,
        DiagnosticOperation.login,
        stackTrace: stackTrace,
      );
      internalError = UiError(
        code: UbaaErrorCode.internalError,
        kind: UbaaErrorKind.internal,
        title: '本机登录材料未保存',
        message: input.rememberPassword
            ? '已登录，但账号密码未能保存，下次需要重新输入。'
            : '已登录，但之前保存的账号密码未能清除，请稍后重试。',
      );
    }
    return retainedState;
  }
}

// SSO 接受学号的 ASCII 大小写变体，本机保存学校返回的写法。
String? _matchingLoginUsername(UserSummary? profile, String requested) {
  final expected = _foldLoginUsername(requested);
  for (final value in [profile?.username, profile?.schoolId]) {
    if (value != null && _foldLoginUsername(value) == expected) return value;
  }
  return null;
}

String _foldLoginUsername(String value) =>
    value.replaceAllMapped(RegExp('[A-Z]'), (match) => match[0]!.toLowerCase());
