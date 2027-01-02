import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/shared_accounts.dart';
import 'package:ubaa_app/platform.dart'
    show LocalDiagnostics, DiagnosticOperation;

import '../controller/diagnostic_calls.dart';

import '../host/coordinators/telemetry_recorder.dart';
import '../bridge/bridge_adapter.dart';
import '../bridge/live_bridge_adapter.dart';
import '../bridge/bridge_exceptions.dart';
import '../bridge/support/mapping.dart';
import '../controller/error_mapper.dart';

import 'authenticated_session.dart';
import 'app_session_helpers.dart';
import 'interactive_login_flow.dart';

/// 管理交互式登录、验证码与当前账号的原地重认证。
final class LoginContext {
  LoginContext({
    required this.diagnostics,
    this.telemetry,
    required ({
      ValueNotifier<AppPhase> phase,
      ValueNotifier<UiError?> error,
      ValueNotifier<String?> needsInteraction,
      ValueNotifier<UserSummary?> user,
    })
    signals,
    required bool Function() isDisposed,
    required AuthenticatedSession? Function() activeScope,
    required BridgeSessionClient Function() requireActiveClient,
    required Future<BridgeSessionClient> Function() openClient,
    required Future<void> Function() teardownActiveScope,
    required Future<void> Function({
      required LocalAccount account,
      required BridgeSessionClient client,
      required BootstrapData snapshot,
      required bool triggerStartupRevalidation,
      UserSummary? initialProfile,
    })
    activateOpenedScope,
    required LocalAccountStore localAccountStore,
    required this.appService,
    required Future<void> Function() revalidateStaleVisible,
    required Future<void> Function(AuthenticatedSession, String)
    onDeferredInvalidation,
    Future<void> Function(String previousAccountId)? onPreviousAccountReplaced,
  }) : _phase = signals.phase,
       _error = signals.error,
       _needsInteraction = signals.needsInteraction,
       _user = signals.user,
       _isDisposed = isDisposed,
       _activeScope = activeScope,
       _requireActiveClient = requireActiveClient,
       _openClient = openClient,
       _teardownActiveScope = teardownActiveScope,
       _activateOpenedScope = activateOpenedScope,
       _localAccountStore = localAccountStore,
       _revalidateStaleVisible = revalidateStaleVisible,
       _onDeferredInvalidation = onDeferredInvalidation,
       _onPreviousAccountReplaced = onPreviousAccountReplaced;

  final Future<void> Function(String previousAccountId)?
  _onPreviousAccountReplaced;

  final ValueNotifier<AppPhase> _phase;
  final ValueNotifier<UiError?> _error;
  final LocalDiagnostics diagnostics;
  String? recoveryOrigin;
  final HostTelemetryRecorder? telemetry;
  final _authTime = Stopwatch();
  LiveBridgeSessionClient? failedClient;

  void _beginAuth() {
    _authTime
      ..reset()
      ..start();
    _interactiveLogin.selectedRoute = null;
    telemetry?.authStarted();
  }

  void _success(BridgeLoginOutcome outcome) {
    final route =
        _interactiveLogin.selectedRoute ??
        outcome.routes
            .where((r) => r.state == RouteLoginState.ready)
            .firstOrNull
            ?.route;
    telemetry?.authSucceeded(route, _authTime.elapsed);
  }

  UiError _outcomeFailure(BridgeLoginOutcome outcome, bool inPlace) =>
      _failure([
        for (final route in outcome.routes)
          if (route.error case final error?)
            UbaaErrorMapper.fromException(bridgeLoginError(error, route.route)),
      ], inPlace);

  UiError _failure(Iterable<UiError> errors, bool inPlace) {
    final attempts = errors.toList();
    if (attempts.isEmpty) {
      return UbaaErrorMapper.fromCode(UbaaErrorCode.authenticationRequired);
    }
    final primary =
        attempts
            .where(
              (e) =>
                  e.diagnostic?.reason != 'campus_network_required' &&
                  e.code != UbaaErrorCode.networkError &&
                  e.code != UbaaErrorCode.timeout,
            )
            .firstOrNull ??
        attempts
            .where((e) => e.diagnostic?.reason != 'campus_network_required')
            .firstOrNull ??
        attempts.first;
    final operation = inPlace
        ? DiagnosticOperation.reauthentication
        : DiagnosticOperation.login;
    var related = inPlace ? recoveryOrigin : null;
    for (final other in attempts.where((e) => !identical(e, primary))) {
      related = diagnostics
          .record(
            operation: operation,
            error: other,
            cause: other,
            relatedIssueId: related,
            latency: _authTime.elapsed,
          )
          .issueId;
    }
    return diagnostics.record(
      operation: operation,
      error: primary,
      cause: primary,
      relatedIssueId: related,
      latency: _authTime.elapsed,
    );
  }

  void _record(Object error, StackTrace stack, bool inPlace) {
    final issue = diagnostics.capture(
      inPlace
          ? DiagnosticOperation.reauthentication
          : DiagnosticOperation.login,
      error,
      stack,
      elapsed: _authTime.elapsed,
      relatedIssueId: inPlace ? recoveryOrigin : null,
    );
    _error.value = issue;
    telemetry?.authFailed(issue, stack, error);
  }

  final ValueNotifier<String?> _needsInteraction;
  final ValueNotifier<UserSummary?> _user;
  final bool Function() _isDisposed;
  final AuthenticatedSession? Function() _activeScope;
  final BridgeSessionClient Function() _requireActiveClient;
  BridgeSessionClient? candidate;

  Future<BridgeSessionClient> _newCandidate() => _openClient();

  Future<void> prepare() async {
    if (candidate != null) return;
    final client = await _newCandidate();
    if (_isDisposed()) {
      await client.dispose();
    } else {
      candidate = client;
    }
  }

  Future<void> _releaseFailed() async {
    final old = failedClient;
    failedClient = null;
    await old?.dispose();
  }

  Future<void> releaseCandidate() async {
    await _releaseFailed();
    final client = candidate;
    candidate = null;
    await client?.dispose();
  }

  final Future<BridgeSessionClient> Function() _openClient;
  final Future<void> Function() _teardownActiveScope;
  final Future<void> Function({
    required LocalAccount account,
    required BridgeSessionClient client,
    required BootstrapData snapshot,
    required bool triggerStartupRevalidation,
    UserSummary? initialProfile,
  })
  _activateOpenedScope;
  final LocalAccountStore _localAccountStore;
  BridgeAppService? appService;
  final Future<void> Function() _revalidateStaleVisible;
  final Future<void> Function(AuthenticatedSession, String)
  _onDeferredInvalidation;

  late final _interactiveLogin = InteractiveLoginFlow(diagnostics);
  int _interactiveAuthGeneration = 0;
  String? _inFlightUsername;
  AiTaskAuthentication? _captchaTask;

  ValueListenable<LoginVerificationState?> get verification =>
      _interactiveLogin.verification;

  void invalidateAttempt({bool clearPending = true}) {
    _interactiveAuthGeneration++;
    _inFlightUsername = null;
    if (clearPending) clearPendingVerification();
  }

  void cancelAttemptForUsername(String username) {
    final target = normalizedUsername(username);
    final pending = _interactiveLogin.pendingInput?.username;
    final inFlight = _inFlightUsername;
    if ((pending != null && normalizedUsername(pending) == target) ||
        (inFlight != null && normalizedUsername(inFlight) == target)) {
      cancelLoginCaptcha();
    }
  }

  void clearPendingVerification() {
    _captchaTask?.cancel();
    _captchaTask = null;
    _interactiveLogin.clear();
  }

  void dispose() {
    _interactiveLogin.dispose();
  }

  Future<void> login(
    LoginInput input, {
    bool triggerStartupRevalidation = true,
  }) async {
    if (_isDisposed() ||
        _phase.value == AppPhase.signingOut ||
        _phase.value == AppPhase.loggingIn) {
      return;
    }
    final generation = ++_interactiveAuthGeneration;
    _inFlightUsername = input.username;
    bool cancelled() =>
        _isDisposed() || generation != _interactiveAuthGeneration;
    _phase.value = AppPhase.loggingIn;
    _error.value = null;
    _beginAuth();
    _needsInteraction.value = null;
    clearPendingVerification();

    try {
      diagnostics.clearExitedAccountScope();
      await _releaseFailed();
      if (cancelled()) return;
      await _teardownActiveScope();
      final accounts = _localAccountStore;
      try {
        await accounts.load();
      } on SecureMaterialException catch (error) {
        if (error.isStorageUnavailable) {
          accounts.useMemory(error);
        } else {
          rethrow;
        }
      }
      if (cancelled()) return;
      final client = candidate ?? await _newCandidate();
      candidate = null;
      if (cancelled()) {
        await client.dispose();
        return;
      }

      final BridgeLoginOutcome outcome;
      try {
        if (client is LiveBridgeSessionClient) {
          await client.beginLoginCandidate();
        }
        if (client is InteractiveLoginSessionClient) {
          final interactive = client as InteractiveLoginSessionClient;
          final attempt = await interactive.startInteractiveLogin(
            input.username,
            input.password,
          );
          if (cancelled()) {
            interactive.cancelInteractiveLogin(attempt);
            await client.dispose();
            return;
          }
          if (attempt.needsCaptcha) {
            candidate = client;
            _interactiveLogin.attachPending(
              client: interactive,
              attempt: attempt,
              input: input,
              inPlace: false,
              triggerStartupRevalidation: triggerStartupRevalidation,
            );
            _phase.value = AppPhase.login;
            return;
          }
          _requireReady(attempt);
          outcome = await _interactiveLogin.complete(interactive, attempt);
        } else {
          outcome = await client.login(input.username, input.password);
        }
      } on Object {
        if (cancelled()) {
          await client.dispose();
          return;
        }
        await _retainFailedLogin(client);
        rethrow;
      }
      if (cancelled()) {
        await client.dispose();
        return;
      }
      await _finalizeFreshLogin(
        client: client,
        input: input,
        outcome: outcome,
        triggerStartupRevalidation: triggerStartupRevalidation,
      );
    } on Object catch (error, stack) {
      if (!cancelled() &&
          (_phase.value == AppPhase.loggingIn || _error.value != null)) {
        _record(error, stack, false);
        await _rejectSavedCredentialIfInvalid(input, error);
        _phase.value = AppPhase.login;
      }
      rethrow;
    } finally {
      if (generation == _interactiveAuthGeneration) {
        _inFlightUsername = null;
      }
    }
  }

  void _requireReady(InteractiveLoginAttempt attempt) {
    if (attempt.isReady) return;
    _phase.value = AppPhase.login;
    final uiErr = _failure(
      attempt.verification.routes.map((r) => r.error).whereType<UiError>(),
      false,
    );
    attempt.verification.releaseFrames();
    _error.value = uiErr;
    throw BackendException.fromUi(uiErr);
  }

  Future<void> _retainFailedLogin(BridgeSessionClient client) async {
    if (_isDisposed()) {
      await client.dispose();
    } else if (client is LiveBridgeSessionClient) {
      final prior = failedClient;
      failedClient = client;
      await prior?.dispose();
    } else {
      candidate = client;
    }
  }

  Future<void> _finalizeFreshLogin({
    required BridgeSessionClient client,
    required LoginInput input,
    required BridgeLoginOutcome outcome,
    required bool triggerStartupRevalidation,
  }) async {
    if (outcome.readiness == LoginReadiness.noneReady) {
      await _retainFailedLogin(client);
      _phase.value = AppPhase.login;
      final uiErr = _outcomeFailure(outcome, false);
      _error.value = uiErr;
      throw BackendException.fromUi(uiErr);
    }

    final mappedProfile = outcome.profile == null
        ? null
        : bridgeProfileSummary(outcome.profile!, allowSchoolIdIdentity: true);
    try {
      final username = _matchingLoginUsername(mappedProfile, input.username);
      if (username == null) _rejectIdentity(mappedProfile);
      final accounts = _localAccountStore;
      final previousActiveId = accounts.activeAccountId;
      final account = await accounts.activate(
        username,
        input.password,
        displayName: mappedProfile?.displayName,
      );
      if (!accounts.ephemeral &&
          previousActiveId != null &&
          previousActiveId != account.id) {
        await _onPreviousAccountReplaced?.call(previousActiveId);
      }
      client.bindAccountGeneration(
        generation: accounts.sessionEpoch,
        retainSession: !accounts.ephemeral,
        expectedUsername: account.username,
      );
      appService?.setAccount(username: account.username);
      final BootstrapData snapshot;
      if (accounts.ephemeral) {
        snapshot = await client.activateEphemeralAccount(
          accountId: account.id,
          expectedIdentity: account.username,
        );
      } else {
        final key = await accounts.accountKey(account.id);
        try {
          snapshot = await client.activateAccount(
            accountId: account.id,
            expectedIdentity: account.username,
            accountKey: key,
          );
        } finally {
          key.fillRange(0, key.length, 0);
        }
      }
      if (_isDisposed()) {
        await client.dispose();
        return;
      }
      await _activateOpenedScope(
        account: account,
        client: client,
        snapshot: snapshot,
        triggerStartupRevalidation: triggerStartupRevalidation,
        initialProfile: mappedProfile,
      );
      if (!_isDisposed() && identical(_activeScope()?.client, client)) {
        _success(outcome);
      }
    } on Object catch (error) {
      if (error is SecureMaterialException &&
          error.isStorageUnavailable &&
          _activeScope() == null) {
        _localAccountStore.useMemory(error);
      }
      appService?.setAccount();
      await client.dispose();
      rethrow;
    }
  }

  void setLoginCaptchaAnswer(ConnectionMode route, String answer) =>
      _interactiveLogin.setAnswer(route, answer);

  Future<void> refreshLoginCaptcha(ConnectionMode route) =>
      _interactiveLogin.refresh(route);

  void cancelLoginCaptcha() {
    invalidateAttempt();
    if (_phase.value == AppPhase.loggingIn && _activeScope() == null) {
      _phase.value = AppPhase.login;
    }
  }

  Future<void> submitLoginCaptcha() async {
    if (_isDisposed() || !_interactiveLogin.hasPending) return;
    final generation = _interactiveAuthGeneration;
    final inPlace = _interactiveLogin.isInPlace;
    final task = _captchaTask;
    final input = _interactiveLogin.pendingInput;
    final scope = _activeScope();
    if (task != null &&
        scope?.assistant?.waitingForAuthentication(task) != true) {
      cancelLoginCaptcha();
      return;
    }
    final snapshot = scope?.sessionEpoch;
    final triggerStartup = _interactiveLogin.triggerStartupRevalidation;
    if (input == null) return;
    if (!inPlace) _phase.value = AppPhase.loggingIn;
    _error.value = null;
    try {
      final res = await _interactiveLogin.submit();
      if (_isDisposed() || generation != _interactiveAuthGeneration) return;
      if (res.next != null && res.next!.needsCaptcha) {
        if (!inPlace) _phase.value = AppPhase.login;
        return;
      }
      final outcome = res.outcome;
      if (outcome == null) {
        final uiErr = _failure(
          res.next?.verification.routes
                  .map((r) => r.error)
                  .whereType<UiError>() ??
              const [],
          inPlace,
        );
        _error.value = uiErr;
        if (!inPlace) _phase.value = AppPhase.login;
        throw BackendException.fromUi(uiErr);
      }
      if (inPlace) {
        await _finalizeInPlaceReauth(
          task: task,
          input: input,
          outcome: outcome,
          generation: generation,
        );
        if (generation == _interactiveAuthGeneration) _captchaTask = null;
      } else {
        final client = candidate;
        candidate = null;
        if (client == null) {
          _phase.value = AppPhase.login;
          return;
        }
        await _finalizeFreshLogin(
          client: client,
          input: input,
          outcome: outcome,
          triggerStartupRevalidation: triggerStartup,
        );
      }
    } on Object catch (error, stack) {
      if (generation != _interactiveAuthGeneration) return;
      if (!_interactiveLogin.hasPending) {
        if (!inPlace && candidate is LiveBridgeSessionClient) {
          final failed = candidate!;
          candidate = null;
          await _retainFailedLogin(failed);
        }
        _captchaTask = null;
        task?.cancel();
      }
      if (!_isDisposed() && (!inPlace || identical(scope, _activeScope()))) {
        _record(error, stack, inPlace);
        if (inPlace && scope != null) {
          await _clearRejectedCredential(scope, snapshot, error);
        } else if (!inPlace) {
          await _rejectSavedCredentialIfInvalid(input, error);
        }
        if (!inPlace && _phase.value == AppPhase.loggingIn) {
          _phase.value = AppPhase.login;
        }
      }
      rethrow;
    }
  }

  /// 主页在位重认证：失败不退出主页、不销毁缓存，校验账号一致并支持验证码交互。
  Future<void> reauthenticateInPlace(
    LoginInput input, {
    AiTaskAuthentication? task,
  }) async {
    final scope = _activeScope();
    final client = _requireActiveClient();
    if (scope == null || !scope.isActive) {
      throw const BackendException(UbaaErrorCode.authenticationRequired);
    }
    if (task != null &&
        scope.assistant?.waitingForAuthentication(task) != true) {
      throw const AiException('本次登录请求已失效。');
    }
    final snapshot = scope.sessionEpoch;
    final expected = scope.account.username.trim().toLowerCase();
    final incoming = input.username.trim().toLowerCase();
    if (expected.isNotEmpty && incoming.isNotEmpty && incoming != expected) {
      final err = const UiError(
        code: UbaaErrorCode.invalidInput,
        title: '账号不一致',
        message: '原地重认证只能验证当前已登录账号，如需切换账号请先退出登录。',
      );
      _error.value = err;
      throw BackendException.fromUi(err);
    }
    _error.value = null;
    _beginAuth();
    clearPendingVerification();
    final generation = ++_interactiveAuthGeneration;
    bool isCurrent() =>
        !_isDisposed() &&
        scope.isActive &&
        generation == _interactiveAuthGeneration;
    final effectiveInput = LoginInput(
      username: scope.account.username.isNotEmpty
          ? scope.account.username
          : input.username,
      password: input.password,
    );
    try {
      final outcome = await _interactiveLogin.startInPlace(
        client: client,
        input: effectiveInput,
        failure: (errors) => _failure(errors, true),
        isCurrent: isCurrent,
      );
      if (!isCurrent()) return;
      if (outcome == null) {
        _captchaTask = task;
        return;
      }
      await _finalizeInPlaceReauth(
        task: task,
        input: effectiveInput,
        outcome: outcome,
        generation: generation,
      );
    } on Object catch (error, stack) {
      if (!isCurrent()) return;
      task?.cancel();
      _record(error, stack, true);
      await _clearRejectedCredential(scope, snapshot, error);
      rethrow;
    }
  }

  Future<void> _rejectSavedCredentialIfInvalid(
    LoginInput input,
    Object error,
  ) async {
    if (error is! BackendException ||
        error.code != UbaaErrorCode.invalidCredentials) {
      return;
    }
    final target = normalizedUsername(input.username);
    final saved = _localAccountStore.savedAccounts
        .where((a) => normalizedUsername(a.username) == target)
        .firstOrNull;
    if (saved == null) return;
    try {
      await _localAccountStore.rejectPassword(
        saved.id,
        attempted: input.password,
      );
    } on Object {
      // 失效密码清理失败时不覆盖原始认证错误。
    }
  }

  Future<void> _clearRejectedCredential(
    AuthenticatedSession scope,
    int? snapshot,
    Object error,
  ) async {
    if (error is BackendException &&
        error.code == UbaaErrorCode.invalidCredentials &&
        scope.isActive &&
        snapshot == scope.sessionEpoch) {
      await scope.rejectPassword();
    }
  }

  Future<void> _finalizeInPlaceReauth({
    required AiTaskAuthentication? task,
    required LoginInput input,
    required BridgeLoginOutcome outcome,
    required int generation,
  }) async {
    final scope = _activeScope();
    if (scope == null) return;
    bool isCurrent() =>
        !_isDisposed() &&
        scope.isActive &&
        identical(_activeScope(), scope) &&
        generation == _interactiveAuthGeneration;
    if (!isCurrent()) return;
    if (outcome.readiness == LoginReadiness.noneReady) {
      final uiErr = _outcomeFailure(outcome, true);
      _error.value = uiErr;
      throw BackendException.fromUi(uiErr);
    }
    final mappedProfile = outcome.profile == null
        ? null
        : bridgeProfileSummary(outcome.profile!, allowSchoolIdIdentity: true);
    if (_matchingLoginUsername(mappedProfile, scope.account.username) == null) {
      _rejectIdentity(mappedProfile);
    }
    scope.reauthenticatingInPlace = true;
    scope.deferredInvalidationReason = null;
    var rebound = false;
    try {
      if (!isCurrent()) return;
      await _localAccountStore.activate(
        scope.account.username,
        input.password,
        displayName: mappedProfile?.displayName,
      );
      if (!isCurrent()) return;
      scope.client.bindAccountGeneration(
        generation: _localAccountStore.sessionEpoch,
        retainSession: !_localAccountStore.ephemeral,
        expectedUsername: scope.account.username,
      );
      scope.rebindAfterReauth(task: task);
      rebound = true;
      await scope.restoreAssistant();
    } finally {
      scope.reauthenticatingInPlace = false;
      final deferred = scope.deferredInvalidationReason;
      scope.deferredInvalidationReason = null;
      if (!rebound && deferred != null && scope.isActive) {
        unawaited(_onDeferredInvalidation(scope, deferred));
      }
    }
    if (!isCurrent()) return;
    scope.autoLoginAllowed = true;
    scope.markBackgroundGrantDirty();
    if (mappedProfile != null) {
      _user.value = mergeSessionUserSummary(
        activeUsername: _activeScope()?.account.username,
        base: _user.value,
        override: mappedProfile,
      );
    }
    _needsInteraction.value = null;
    recoveryOrigin = null;
    _success(outcome);
    _error.value = null;
    unawaited(_revalidateStaleVisible());
  }
}

String? _matchingLoginUsername(UserSummary? profile, String requested) {
  final expected = normalizedUsername(requested);
  if (expected.isEmpty) return null;
  for (final value in [profile?.username, profile?.schoolId]) {
    if (value != null && normalizedUsername(value) == expected) {
      final schoolId = profile?.schoolId?.trim();
      return schoolId != null && schoolId.isNotEmpty ? schoolId : value.trim();
    }
  }
  return null;
}

Never _rejectIdentity(UserSummary? profile) => throw BackendException(
  UbaaErrorCode.authenticationRequired,
  authStage: AuthFailureStage.identityValidation,
  authReason: profile == null
      ? AuthFailureReason.identityResponseInvalid
      : AuthFailureReason.identityMismatch,
);
