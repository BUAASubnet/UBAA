import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_platform/shared_accounts.dart';
import 'package:ubaa_platform/ubaa_platform.dart'
    show LocalDiagnostics, DiagnosticOperation;

import '../controller/diagnostic_calls.dart';

import '../bridge/bridge_adapter.dart';
import '../bridge/live_bridge_adapter.dart';
import '../bridge/bridge_exceptions.dart';
import '../bridge/support/mapping.dart';
import '../controller/error_mapper.dart';
import 'account_lifecycle.dart';
import 'authenticated_session.dart';
import 'app_session_helpers.dart';
import 'interactive_login_flow.dart';

/// 管理交互式登录、验证码与当前账号的原地重认证。
final class LoginContext {
  LoginContext({
    required this.diagnostics,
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
      LocalAccountSnapshot? sharedSnapshot,
    })
    activateOpenedScope,
    required AccountLifecycle Function(BridgeSessionClient) lifecycle,
    required LocalAccountStore? localAccountStore,
    required BridgeAppService? appService,
    required Future<void> Function() revalidateStaleVisible,
    required Future<void> Function(AuthenticatedSession, String)
    onDeferredInvalidation,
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
       _lifecycle = lifecycle,
       _localAccountStore = localAccountStore,
       _appService = appService,
       _revalidateStaleVisible = revalidateStaleVisible,
       _onDeferredInvalidation = onDeferredInvalidation;

  final ValueNotifier<AppPhase> _phase;
  final ValueNotifier<UiError?> _error;
  final LocalDiagnostics diagnostics;
  String? recoveryOrigin;

  void _record(Object error, StackTrace stack, Stopwatch watch, bool inPlace) {
    _error.value = diagnostics.capture(
      inPlace
          ? DiagnosticOperation.reauthentication
          : DiagnosticOperation.login,
      error,
      stack,
      elapsed: watch.elapsed,
      relatedIssueId: inPlace ? recoveryOrigin : null,
    );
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

  Future<void> releaseCandidate() async {
    final client = candidate;
    candidate = null;
    await client?.dispose();
  }

  final Future<BridgeSessionClient> Function() _openClient;
  bool autoLoginEnabled = true;
  final Future<void> Function() _teardownActiveScope;
  final Future<void> Function({
    required LocalAccount account,
    required BridgeSessionClient client,
    required BootstrapData snapshot,
    required bool triggerStartupRevalidation,
    UserSummary? initialProfile,
    LocalAccountSnapshot? sharedSnapshot,
  })
  _activateOpenedScope;
  final AccountLifecycle Function(BridgeSessionClient) _lifecycle;
  final LocalAccountStore? _localAccountStore;
  final BridgeAppService? _appService;
  final Future<void> Function() _revalidateStaleVisible;
  final Future<void> Function(AuthenticatedSession, String)
  _onDeferredInvalidation;

  late final _interactiveLogin = InteractiveLoginFlow(diagnostics);
  int _interactiveAuthGeneration = 0;
  AiTaskAuthentication? _captchaTask;
  Future<bool> Function()? confirmSwitch;
  Future<void> Function(LocalAccount)? clearPreferences;
  LocalAccountSnapshot? _captchaOwner;

  ValueListenable<LoginVerificationState?> get verification =>
      _interactiveLogin.verification;

  void invalidateAttempt({bool clearPending = true}) {
    _interactiveAuthGeneration++;
    if (clearPending) clearPendingVerification();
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
    if (_isDisposed() || _phase.value == AppPhase.signingOut) return;
    final generation = ++_interactiveAuthGeneration;
    bool cancelled() =>
        _isDisposed() || generation != _interactiveAuthGeneration;
    _phase.value = AppPhase.loggingIn;
    _error.value = null;
    final watch = Stopwatch()..start();
    _needsInteraction.value = null;
    autoLoginEnabled = input.autoLogin;
    clearPendingVerification();

    try {
      await _teardownActiveScope();
      final accounts = _localAccountStore;
      final previous = accounts is AccountStateStore
          ? await accounts.capture()
          : null;
      if (cancelled()) return;
      final client = candidate ?? await _newCandidate();
      candidate = null;
      if (cancelled()) {
        await client.dispose();
        return;
      }

      final BridgeLoginOutcome outcome;
      try {
        if (client is LiveBridgeSessionClient && accounts is AccountStateStore)
          await client.beginLoginCandidate();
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
            _captchaOwner = previous;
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
          outcome = await interactive.completeInteractiveLogin(attempt);
        } else {
          outcome = await client.login(input.username, input.password);
        }
      } on Object {
        if (cancelled()) {
          await client.dispose();
          return;
        }
        await _discardFailedLogin(client);
        rethrow;
      }
      if (cancelled()) {
        await client.dispose();
        return;
      }
      await _finalizeFreshLogin(
        previous: previous,
        client: client,
        input: input,
        outcome: outcome,
        triggerStartupRevalidation: triggerStartupRevalidation,
      );
    } on Object catch (error, stack) {
      if (!cancelled() &&
          (_phase.value == AppPhase.loggingIn || _error.value != null)) {
        _record(error, stack, watch, false);
        _phase.value = AppPhase.login;
      }
      rethrow;
    }
  }

  void _requireReady(InteractiveLoginAttempt attempt) {
    if (attempt.isReady) return;
    _phase.value = AppPhase.login;
    final uiErr =
        attempt.verification.routes
            .map((r) => r.error)
            .whereType<UiError>()
            .firstOrNull ??
        UbaaErrorMapper.fromCode(UbaaErrorCode.authenticationRequired);
    attempt.verification.releaseFrames();
    _error.value = uiErr;
    throw BackendException.fromUi(uiErr);
  }

  Future<void> _discardFailedLogin(BridgeSessionClient client) async {
    if (_isDisposed() || client is LiveBridgeSessionClient) {
      await client.dispose();
    } else {
      candidate = client;
    }
  }

  Future<void> _finalizeFreshLogin({
    required LocalAccountSnapshot? previous,
    required BridgeSessionClient client,
    required LoginInput input,
    required BridgeLoginOutcome outcome,
    required bool triggerStartupRevalidation,
  }) async {
    if (outcome.readiness == BridgeLoginReadiness.noneReady) {
      await _discardFailedLogin(client);
      _phase.value = AppPhase.login;
      final uiErr = resolveLoginFailureUiError(outcome);
      _error.value = uiErr;
      throw BackendException.fromUi(uiErr);
    }

    final mappedProfile = outcome.profile == null
        ? null
        : bridgeProfileSummary(outcome.profile!, allowSchoolIdIdentity: true);
    try {
      await _lifecycle(client).completeLoginAndActivate(
        input,
        mappedProfile,
        (activation) async {
          final (:account, :key, :binding) = activation;
          await bindSessionSharedAccountAndIbuaa(
            client: client,
            binding: binding,
            username: account.username,
            cacheKey: _localAccountStore == null ? null : key,
            appService: _appService,
          );
          final snapshot = await client.activateAccount(
            accountId: account.id,
            expectedIdentity: account.username,
            cacheKey: key,
          );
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
            sharedSnapshot: binding?.snapshot,
          );
        },
        previous: previous,
        captured: true,
        confirmSwitch: () async {
          final accepted = await confirmSwitch?.call();
          return accepted == true && !_isDisposed();
        },
        clearPreferences: clearPreferences,
      );
    } on AccountSwitchCancelled {
      await client.dispose();
      if (!_isDisposed()) _phase.value = AppPhase.login;
    } on Object {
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
    final snapshot = scope?.sharedSnapshot;
    final triggerStartup = _interactiveLogin.triggerStartupRevalidation;
    if (input == null) return;
    if (!inPlace) _phase.value = AppPhase.loggingIn;
    _error.value = null;
    final watch = Stopwatch()..start();
    try {
      final res = await _interactiveLogin.submit();
      if (_isDisposed() || generation != _interactiveAuthGeneration) return;
      if (res.next != null && res.next!.needsCaptcha) {
        if (!inPlace) _phase.value = AppPhase.login;
        return;
      }
      final outcome = res.outcome;
      if (outcome == null) {
        final uiErr =
            res.next?.verification.routes
                .map((r) => r.error)
                .whereType<UiError>()
                .firstOrNull ??
            UbaaErrorMapper.fromCode(UbaaErrorCode.authenticationRequired);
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
          previous: _captchaOwner,
          client: client,
          input: input,
          outcome: outcome,
          triggerStartupRevalidation: triggerStartup,
        );
      }
    } on Object catch (error, stack) {
      if (generation != _interactiveAuthGeneration) return;
      if (!_interactiveLogin.hasPending) {
        _captchaTask = null;
        task?.cancel();
      }
      if (!_isDisposed() && (!inPlace || identical(scope, _activeScope()))) {
        _record(error, stack, watch, inPlace);
        if (inPlace && scope != null) {
          await _clearRejectedCredential(scope, snapshot, input, error);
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
    final snapshot = scope.sharedSnapshot;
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
    final watch = Stopwatch()..start();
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
      rememberPassword: input.rememberPassword,
      autoLogin: input.autoLogin,
    );
    try {
      final outcome = await _interactiveLogin.startInPlace(
        client: client,
        input: effectiveInput,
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
      _record(error, stack, watch, true);
      await _clearRejectedCredential(scope, snapshot, effectiveInput, error);
      rethrow;
    }
  }

  Future<void> _clearRejectedCredential(
    AuthenticatedSession scope,
    LocalAccountSnapshot? snapshot,
    LoginInput input,
    Object error,
  ) async {
    final removed = await _lifecycle(scope.client)
        .clearRejectedReauthCredential(
          input,
          error,
          snapshot: snapshot,
          isCurrent: () => !_isDisposed() && scope.isActive,
        );
    if (removed) scope.autoLoginAllowed = false;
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
    if (outcome.readiness == BridgeLoginReadiness.noneReady) {
      final uiErr = resolveLoginFailureUiError(outcome);
      _error.value = uiErr;
      throw BackendException.fromUi(uiErr);
    }
    final mappedProfile = outcome.profile == null
        ? null
        : bridgeProfileSummary(outcome.profile!, allowSchoolIdIdentity: true);
    final cacheKey = await _localAccountStore?.sessionKey(
      scope.account,
      scope.sharedSnapshot,
    );
    scope.reauthenticatingInPlace = true;
    scope.deferredInvalidationReason = null;
    var rebound = false;
    try {
      if (!isCurrent()) return;
      final binding = await _lifecycle(scope.client).completeInPlaceReauth(
        input,
        mappedProfile,
        scope.account,
        scope.sharedSnapshot,
      );
      if (!isCurrent()) return;
      await bindSessionSharedAccountAndIbuaa(
        client: scope.client,
        binding: binding,
        username: scope.account.username,
        cacheKey: cacheKey,
        appService: _appService,
      );
      if (isCurrent() && binding != null) {
        await binding.commit(() {
          if (isCurrent()) {
            scope.rebindAfterReauth(binding, task: task);
            rebound = true;
          }
        });
        if (isCurrent()) await scope.restoreAssistant();
      } else {
        task?.cancel();
      }
    } finally {
      cacheKey?.fillRange(0, cacheKey.length, 0);
      scope.reauthenticatingInPlace = false;
      final deferred = scope.deferredInvalidationReason;
      scope.deferredInvalidationReason = null;
      if (!rebound && deferred != null && scope.isActive) {
        unawaited(_onDeferredInvalidation(scope, deferred));
      }
    }
    if (!isCurrent()) return;
    autoLoginEnabled = input.autoLogin;
    scope.autoLoginAllowed = input.autoLogin;
    if (mappedProfile != null) {
      _user.value = mergeSessionUserSummary(
        activeUsername: _activeScope()?.account.username,
        base: _user.value,
        override: mappedProfile,
      );
    }
    _needsInteraction.value = null;
    recoveryOrigin = null;
    _error.value = null;
    unawaited(_revalidateStaleVisible());
  }
}
