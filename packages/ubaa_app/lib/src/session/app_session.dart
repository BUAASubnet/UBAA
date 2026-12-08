import 'dart:async';
import 'dart:typed_data';

import 'package:clock/clock.dart';
import 'package:flutter/foundation.dart';
import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_platform/shared_accounts.dart';

import '../bridge/bridge_adapter.dart';
import '../bridge/bridge_exceptions.dart';
import '../bridge/contract_version.dart';
import '../bridge/live_bridge_adapter.dart';
import '../bridge/support/mapping.dart';
import '../controller/error_mapper.dart';
import '../store/course_hub_store.dart';
import '../store/resource_keys.dart';
import '../store/resource_store.dart';
import 'account_lifecycle.dart';
import 'account_scope_state.dart';
import 'app_session_helpers.dart';
import 'app_session_writes.dart';
import 'interactive_login_flow.dart';

/// 应用顶层会话协调器：持有最小核心信号量与唯一 [ResourceStore]。
final class AppSession with AppSessionWrites {
  AppSession({
    required String configDir,
    BridgeAdapter? bridge,
    LocalAccountStore? localAccountStore,
    CredentialVault? credentialVault,
    Stream<bool>? networkChanges,
    BridgeAppService? appService,
    Duration dynamicEvictionDuration = ResourceStore.defaultEvictionDuration,
    DateTime Function()? now,
  }) : _configDir = configDir,
       _bridge = bridge ?? const LiveBridgeAdapter(),
       _localAccountStore = localAccountStore,
       _credentialVault = credentialVault,
       _networkChanges = networkChanges,
       _appService = appService,
       _store = ResourceStore(
         dynamicEvictionDuration: dynamicEvictionDuration,
         now: now ?? clock.now,
       ) {
    _store.onCoreDataUpdated = _onCoreDataUpdated;
    _store.onUpdateRequired = reportSchoolError;
    _store.onLoadCourseHub = ({required forceRefresh}) =>
        _store.ensureCourseHubLoaded(
          agendaService: _store.agendaService,
          forceRefresh: forceRefresh,
        );
  }

  final String _configDir;
  final BridgeAdapter _bridge;
  final LocalAccountStore? _localAccountStore;
  final CredentialVault? _credentialVault;
  final Stream<bool>? _networkChanges;
  final BridgeAppService? _appService;
  final ResourceStore _store;

  final ValueNotifier<AppPhase> _phase = ValueNotifier<AppPhase>(
    AppPhase.splash,
  );
  final ValueNotifier<UserSummary?> _user = ValueNotifier<UserSummary?>(null);
  final ValueNotifier<bool> _offline = ValueNotifier<bool>(false);
  final ValueNotifier<String?> _needsInteraction = ValueNotifier<String?>(null);
  final ValueNotifier<UiError?> _error = ValueNotifier<UiError?>(null);
  final ValueNotifier<AccountScope> _accountScope = ValueNotifier<AccountScope>(
    AccountScope.initial,
  );
  final ValueNotifier<int> _mutationEpoch = ValueNotifier<int>(0);
  final InteractiveLoginFlow _interactiveLogin = InteractiveLoginFlow();

  ValueListenable<AppPhase> get phase => _phase;
  ValueListenable<UserSummary?> get user => _user;
  ValueListenable<bool> get offline => _offline;
  ValueListenable<String?> get needsInteraction => _needsInteraction;
  ValueListenable<UiError?> get error => _error;
  ValueListenable<AccountScope> get accountScope => _accountScope;
  ValueListenable<int> get mutationEpochListenable => _mutationEpoch;
  ValueListenable<LoginVerificationState?> get loginVerification =>
      _interactiveLogin.verification;
  ResourceStore get store => _store;

  AccountSessionScope? _activeScope;
  BridgeSessionClient? _unauthenticatedClient;
  StreamSubscription<bool>? _networkSubscription;
  int _accountGeneration = 0;
  bool _disposed = false;
  bool _autoLoginEnabled = true;

  bool get isDisposed => _disposed;
  int get accountGeneration => _accountGeneration;
  int get mutationEpoch => _mutationEpoch.value;
  void _bumpMutationEpoch() {
    if (!_disposed) _mutationEpoch.value++;
  }

  String? get localAccountId => _activeScope?.account.id;
  String? get localAccountUsername => _activeScope?.account.username;
  BridgeSessionClient? get activeClient =>
      _activeScope?.client ?? _unauthenticatedClient;

  void clearError() {
    if (_disposed) return;
    _error.value = null;
  }

  /// 冷启动引导：有本地可用账号与密钥时同步灌入 [BootstrapData] 后零帧切入主页；
  /// 存储锁定或无账号时安全进入登录页。
  Future<void> bootstrap({bool triggerStartupRevalidation = true}) async {
    if (_disposed) return;
    _phase.value = AppPhase.checkingSession;
    _error.value = null;
    _listenNetwork();

    final accounts = _localAccountStore;
    if (accounts != null) {
      LocalAccountState? state;
      try {
        state = await accounts.read();
      } on Object {
        state = null;
      }
      if (_disposed) return;
      final account = state?.account;
      if (account != null && state!.canRestore) {
        final opened = await _tryOpenSavedAccount(
          accounts,
          account,
          triggerStartupRevalidation: triggerStartupRevalidation,
        );
        if (opened) return;
      }
    }
    await _openLoginClient();
  }

  Future<bool> _tryOpenSavedAccount(
    LocalAccountStore accounts,
    LocalAccount account, {
    required bool triggerStartupRevalidation,
  }) async {
    Uint8List? cacheKey;
    try {
      cacheKey = await accounts.cacheKey(account);
      if (_disposed) return false;
      final binding = await captureStoredAccount(accounts, account);
      final result = _bridge.openAccount(
        configDir: _configDir,
        appService: _appService,
        accountId: account.id,
        expectedIdentity: account.username,
        cacheKey: cacheKey,
      );
      if (!isCurrentBridgeContractVersion(result.client.contractVersion)) {
        await result.client.dispose();
        return false;
      }
      try {
        await binding?.validate();
        await bindSessionSharedAccountAndIbuaa(
          client: result.client,
          binding: binding,
          username: account.username,
          cacheKey: cacheKey,
          appService: _appService,
        );
      } on Object {
        await result.client.dispose();
        rethrow;
      }
      final sharedSnapshot = binding?.snapshot;
      if (_disposed) {
        await result.client.dispose();
        return false;
      }
      await _activateOpenedScope(
        account: account,
        client: result.client,
        snapshot: result.snapshot,
        triggerStartupRevalidation: triggerStartupRevalidation,
        sharedSnapshot: sharedSnapshot,
      );
      return true;
    } on Object {
      // 安全存储锁定、密钥失效或库损坏时安全退回登录态，不崩溃。
      return false;
    } finally {
      cacheKey?.fillRange(0, cacheKey.length, 0);
    }
  }

  Future<void> _activateOpenedScope({
    required LocalAccount account,
    required BridgeSessionClient client,
    required BootstrapData snapshot,
    required bool triggerStartupRevalidation,
    UserSummary? initialProfile,
    LocalAccountSnapshot? sharedSnapshot,
  }) async {
    await _teardownActiveScope();
    if (_disposed) {
      await client.dispose();
      return;
    }
    await _disposeUnauthenticatedClient();
    final gen = ++_accountGeneration;
    _store.attachClient(client, accountId: account.id);
    _store.seedFromBootstrap(snapshot);
    final mergedUser = _mergeUserSummary(
      base:
          snapshot.effectiveProfile ??
          initialProfile ??
          UserSummary(username: account.username),
      override: initialProfile,
      identity: snapshot.campusProfile,
    );
    if (mergedUser != null && !_store.campusProfile.value.hasData) {
      _store.campusProfile.seed(
        mergedUser,
        updatedAt: snapshot.fetchedAt ?? DateTime.now(),
        stale: true,
      );
    }
    final scope = AccountSessionScope(
      generation: gen,
      account: account,
      client: client,
      store: _store,
      autoLoginAllowed: _autoLoginEnabled,
      sharedSnapshot: sharedSnapshot,
    );
    _activeScope = scope;
    _user.value = mergedUser ?? UserSummary(username: account.username);
    _needsInteraction.value = null;
    _error.value = null;
    scope.eventSubscription = client.subscribeEvents().listen(
      (event) => unawaited(_handleBridgeEvent(scope, event)),
      onError: (Object _) {},
    );
    _phase.value = AppPhase.home;
    unawaited(
      _refreshScopeThenRevalidate(
        scope,
        triggerStartupRevalidation: triggerStartupRevalidation,
      ),
    );
  }

  Future<void> _refreshScopeThenRevalidate(
    AccountSessionScope scope, {
    required bool triggerStartupRevalidation,
  }) async {
    await refreshAccountScope();
    if (_disposed ||
        scope.isDisposed ||
        !identical(_activeScope, scope) ||
        !triggerStartupRevalidation) {
      return;
    }
    await _store.revalidateHomeOnStartup();
  }

  Future<void> refreshAccountScope() async {
    final scope = _activeScope;
    if (_disposed || scope == null || scope.isDisposed) return;
    final gen = scope.generation;
    try {
      final value = await scope.client.accountScope();
      if (_disposed || scope.isDisposed || gen != _accountGeneration) return;
      _accountScope.value = value;
      _store.setAccountScope(value);
    } on Object {
      // 账户范围获取失败时保留现有状态。
    }
  }

  void reportSchoolError(UiError issue) {
    if (!_disposed && issue.code == UbaaErrorCode.updateRequired)
      _error.value = issue;
  }

  void _onCoreDataUpdated(CoreSlotId id, Object data) {
    if (_disposed || _activeScope == null) return;
    if (id == CoreSlotId.campusProfile && data is UserSummary) {
      _user.value = _mergeUserSummary(base: _user.value, override: data);
      unawaited(refreshAccountScope());
    } else if (id == CoreSlotId.portalIdentity && data is PortalIdentity) {
      _user.value = _mergeUserSummary(base: _user.value, identity: data);
      unawaited(refreshAccountScope());
    }
  }

  UserSummary? _mergeUserSummary({
    UserSummary? base,
    UserSummary? override,
    PortalIdentity? identity,
  }) => mergeSessionUserSummary(
    activeUsername: _activeScope?.account.username,
    base: base,
    override: override,
    identity: identity,
  );

  Future<void> _openLoginClient() async {
    if (_disposed) return;
    await _teardownActiveScope();
    if (_disposed) return;
    if (_unauthenticatedClient == null) {
      final client = await _bridge.open(
        configDir: _configDir,
        appService: _appService,
      );
      if (_disposed) {
        await client.dispose();
        return;
      }
      if (!isCurrentBridgeContractVersion(client.contractVersion)) {
        await client.dispose();
        throw const InitializationException(
          InitializationFailure.bridgeIncompatible,
        );
      }
      _unauthenticatedClient = client;
    }
    _phase.value = AppPhase.login;
  }

  Future<void> login(
    LoginInput input, {
    bool triggerStartupRevalidation = true,
  }) async {
    if (_disposed) return;
    _phase.value = AppPhase.loggingIn;
    _error.value = null;
    _needsInteraction.value = null;
    _autoLoginEnabled = input.autoLogin;
    _interactiveLogin.clear();

    try {
      await _teardownActiveScope();
      final client =
          _unauthenticatedClient ??
          await _bridge.open(configDir: _configDir, appService: _appService);
      _unauthenticatedClient = null;

      final BridgeLoginOutcome outcome;
      try {
        if (client is InteractiveLoginSessionClient) {
          final interactive = client as InteractiveLoginSessionClient;
          final attempt = await interactive.startInteractiveLogin(
            input.username,
            input.password,
          );
          if (_disposed) {
            interactive.cancelInteractiveLogin(attempt);
            await client.dispose();
            return;
          }
          if (attempt.needsCaptcha) {
            _unauthenticatedClient = client;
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
          if (!attempt.isReady) {
            _unauthenticatedClient = client;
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
          outcome = await interactive.completeInteractiveLogin(attempt);
        } else {
          outcome = await client.login(input.username, input.password);
        }
      } on Object {
        if (!_disposed) _unauthenticatedClient = client;
        rethrow;
      }
      if (_disposed) {
        await client.dispose();
        return;
      }
      await _finalizeFreshLogin(
        client: client,
        input: input,
        outcome: outcome,
        triggerStartupRevalidation: triggerStartupRevalidation,
      );
    } on Object catch (error) {
      if (!_disposed && _phase.value == AppPhase.loggingIn) {
        _error.value = UbaaErrorMapper.fromObject(error);
        _phase.value = AppPhase.login;
      }
      rethrow;
    }
  }

  Future<void> _finalizeFreshLogin({
    required BridgeSessionClient client,
    required LoginInput input,
    required BridgeLoginOutcome outcome,
    required bool triggerStartupRevalidation,
  }) async {
    if (outcome.readiness == BridgeLoginReadiness.noneReady) {
      _unauthenticatedClient = client;
      _phase.value = AppPhase.login;
      final uiErr = resolveLoginFailureUiError(outcome);
      _error.value = uiErr;
      throw BackendException.fromUi(uiErr);
    }

    final mappedProfile = outcome.profile == null
        ? null
        : bridgeProfileSummary(outcome.profile!, allowSchoolIdIdentity: true);
    try {
      await _lifecycle(client).completeLoginAndActivate(input, mappedProfile, (
        activation,
      ) async {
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
        if (_disposed) {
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
      });
    } on Object {
      await client.dispose();
      rethrow;
    }
  }

  AccountLifecycle _lifecycle(BridgeSessionClient client) => AccountLifecycle(
    directory: _configDir,
    store: _localAccountStore,
    vault: _credentialVault,
    useNativeAgenda: client is LiveBridgeSessionClient,
  );

  void setLoginCaptchaAnswer(ConnectionMode route, String answer) =>
      _interactiveLogin.setAnswer(route, answer);

  Future<void> refreshLoginCaptcha(ConnectionMode route) =>
      _interactiveLogin.refresh(route);

  void cancelLoginCaptcha() {
    _interactiveLogin.clear(cancelRemote: true);
  }

  Future<void> submitLoginCaptcha() async {
    if (_disposed || !_interactiveLogin.hasPending) return;
    final inPlace = _interactiveLogin.isInPlace;
    final input = _interactiveLogin.pendingInput;
    final scope = _activeScope;
    final snapshot = scope?.sharedSnapshot;
    final triggerStartup = _interactiveLogin.triggerStartupRevalidation;
    if (input == null) return;
    if (!inPlace) _phase.value = AppPhase.loggingIn;
    _error.value = null;
    try {
      final res = await _interactiveLogin.submit();
      if (_disposed) return;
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
        await _finalizeInPlaceReauth(input: input, outcome: outcome);
      } else {
        final client = _unauthenticatedClient;
        _unauthenticatedClient = null;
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
    } on Object catch (error) {
      if (!_disposed && (!inPlace || identical(scope, _activeScope))) {
        _error.value = UbaaErrorMapper.fromObject(error);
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

  /// 显式登出并彻底销毁当前账号作用域与缓存槽位（零跨账号泄漏）。
  Future<void> logout({bool clearAccount = false}) async {
    if (_disposed) return;
    _accountGeneration++;
    final scope = _activeScope;
    _activeScope = null;

    try {
      _appService?.clearAccount();
      if (scope != null) {
        await scope.dispose(
          beforeDisposeClient: () => _lifecycle(scope.client).logoutAccount(
            account: scope.account,
            snapshot: scope.sharedSnapshot,
            clearAccount: clearAccount,
            logout: (revoked) async {
              final native =
                  revoked == null || scope.client is! LiveBridgeSessionClient
                  ? null
                  : await captureNativeAccount(revoked);
              try {
                await scope.client.logout(sharedScope: native);
              } finally {
                native?.dispose();
              }
            },
          ),
        );
      } else {
        _store.resetAll();
        _store.attachClient(null);
      }
    } finally {
      _user.value = null;
      _needsInteraction.value = null;
      _error.value = null;
      _accountScope.value = AccountScope.initial;
      await _openLoginClient();
    }
  }

  Future<void> _handleBridgeEvent(
    AccountSessionScope scope,
    AppBridgeEvent event,
  ) async {
    if (_disposed ||
        scope.isDisposed ||
        scope.generation != _accountGeneration) {
      return;
    }
    switch (event) {
      case ResourceNeedsRefreshEvent():
        if (event.resource == 'evaluation') _bumpMutationEpoch();
        await _store.reconcileAfterWrite(
          event.resource,
          mutationSeq: event.mutationSeq,
        );
      case ResourceUpdatedEvent():
        await _store.onResourceUpdated(
          event.resource,
          mutationSeq: event.mutationSeq,
          batchFinal: event.batchFinal,
          scopeKey: event.scopeKey,
        );
      case RequestL0bCredentialEvent():
        await _handleL0bCredentialRequest(scope, event.requestId);
      case AuthNeedsInteractionEvent():
        _needsInteraction.value = formatAuthInteractionReason(event.reason);
      case SessionChangedEvent():
        if (event.authenticated) {
          _needsInteraction.value = null;
        }
      case AccountInvalidatedEvent():
        await _handleAccountInvalidated(scope, event.reason);
    }
  }

  Future<void> _handleL0bCredentialRequest(
    AccountSessionScope scope,
    String requestId,
  ) => replyL0bCredentialRequest(
    client: scope.client,
    vault: _credentialVault,
    expectedUsername: scope.account.username,
    requestId: requestId,
    autoLoginAllowed: scope.autoLoginAllowed,
    isCurrent: () =>
        !_disposed &&
        !scope.isDisposed &&
        scope.generation == _accountGeneration,
  );

  Future<void> _handleAccountInvalidated(
    AccountSessionScope scope,
    String reason,
  ) async {
    if (_disposed ||
        scope.isDisposed ||
        scope.generation != _accountGeneration) {
      return;
    }
    _accountGeneration++;
    _activeScope = null;
    _appService?.clearAccount();
    await scope.dispose(disposeClient: true);
    _user.value = null;
    _accountScope.value = AccountScope.initial;
    _needsInteraction.value = reason;
    await _openLoginClient();
  }

  void _listenNetwork() {
    _networkSubscription ??= _networkChanges?.listen(
      onNetworkChanged,
      onError: (Object _) {},
    );
  }

  /// 断网 0ms 立即收敛至离线提示；恢复联网仅通知 Core 重置连接池并按 SWR 重验可见过期槽位。
  void onNetworkChanged(bool online) {
    if (_disposed) return;
    _offline.value = !online;
    if (!online) return;
    final scope = _activeScope;
    if (scope == null || scope.isDisposed) return;
    scope.client.onNetworkChanged(online: true);
    unawaited(_store.revalidateStaleVisible());
  }

  /// 前台恢复：先轻量比对 `control.mutation_seq` 同步 CLI 改动，再按 SWR `staleTime` 重验可见超期槽位。
  Future<void> onForegroundResumed() async {
    final scope = _activeScope;
    if (_disposed || scope == null || scope.isDisposed) return;
    if (_phase.value != AppPhase.home) return;
    try {
      await _store.syncMutationSeq();
    } on Object {
      // `AccountInvalidated` 事件或下次读取会处理失活态。
    }
    if (_disposed || scope.isDisposed) return;
    await _store.revalidateStaleVisible();
  }

  /// 诊断排障：显式重置网络连接池与路由状态并重验当前可见槽位。
  Future<void> resetNetworkRouting() async {
    final client = activeClient;
    if (_disposed || client == null) return;
    await client.resetNetworkRouting();
    if (_activeScope != null && !_activeScope!.isDisposed) {
      await _store.revalidateStaleVisible();
    }
  }

  Future<void> setCampusPreference(CampusPreference preference) async {
    final scope = _activeScope;
    if (_disposed || scope == null || scope.isDisposed) return;
    _accountScope.value = await scope.client.setCampusPreference(preference);
    _store.setAccountScope(_accountScope.value);
  }

  /// 主页在位重认证：失败不退出主页、不销毁缓存，校验账号一致并支持验证码交互。
  Future<void> reauthenticateInPlace(LoginInput input) async {
    final scope = _activeScope;
    final client = _requireActiveClient();
    if (scope == null || scope.isDisposed) {
      throw const BackendException(UbaaErrorCode.authenticationRequired);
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
    _interactiveLogin.clear();
    final effectiveInput = LoginInput(
      username: scope.account.username.isNotEmpty
          ? scope.account.username
          : input.username,
      password: input.password,
      rememberPassword: input.rememberPassword,
      autoLogin: input.autoLogin,
    );
    try {
      final BridgeLoginOutcome outcome;
      if (client is InteractiveLoginSessionClient) {
        final interactive = client as InteractiveLoginSessionClient;
        final attempt = await interactive.startInteractiveLogin(
          effectiveInput.username,
          effectiveInput.password,
        );
        if (_disposed || scope.isDisposed) {
          interactive.cancelInteractiveLogin(attempt);
          return;
        }
        if (attempt.needsCaptcha) {
          _interactiveLogin.attachPending(
            client: interactive,
            attempt: attempt,
            input: effectiveInput,
            inPlace: true,
            triggerStartupRevalidation: false,
          );
          return;
        }
        if (!attempt.isReady) {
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
        outcome = await interactive.completeInteractiveLogin(attempt);
      } else {
        outcome = await client.login(
          effectiveInput.username,
          effectiveInput.password,
        );
      }
      if (_disposed || scope.isDisposed) return;
      await _finalizeInPlaceReauth(input: effectiveInput, outcome: outcome);
    } on Object catch (error) {
      if (!_disposed && identical(scope, _activeScope) && !scope.isDisposed) {
        _error.value = UbaaErrorMapper.fromObject(error);
        await _clearRejectedCredential(scope, snapshot, effectiveInput, error);
      }
      rethrow;
    }
  }

  Future<void> _clearRejectedCredential(
    AccountSessionScope scope,
    LocalAccountSnapshot? snapshot,
    LoginInput input,
    Object error,
  ) async {
    final removed = await _lifecycle(scope.client)
        .clearRejectedReauthCredential(
          input,
          error,
          snapshot: snapshot,
          isCurrent: () => !_disposed && !scope.isDisposed,
        );
    if (removed) scope.autoLoginAllowed = false;
  }

  Future<void> _finalizeInPlaceReauth({
    required LoginInput input,
    required BridgeLoginOutcome outcome,
  }) async {
    final scope = _activeScope;
    if (_disposed || scope == null || scope.isDisposed) return;
    if (outcome.readiness == BridgeLoginReadiness.noneReady) {
      final uiErr = resolveLoginFailureUiError(outcome);
      _error.value = uiErr;
      throw BackendException.fromUi(uiErr);
    }
    final mappedProfile = outcome.profile == null
        ? null
        : bridgeProfileSummary(outcome.profile!, allowSchoolIdIdentity: true);
    final cacheKey = await _localAccountStore?.cacheKey(scope.account);
    try {
      if (_disposed || scope.isDisposed) return;
      final binding = await _lifecycle(scope.client).completeInPlaceReauth(
        input,
        mappedProfile,
        scope.account,
        scope.sharedSnapshot,
      );
      if (_disposed || scope.isDisposed) return;
      await bindSessionSharedAccountAndIbuaa(
        client: scope.client,
        binding: binding,
        username: scope.account.username,
        cacheKey: cacheKey,
        appService: _appService,
      );
      if (binding != null) scope.sharedSnapshot = binding.snapshot;
    } finally {
      cacheKey?.fillRange(0, cacheKey.length, 0);
    }
    _autoLoginEnabled = input.autoLogin;
    scope.autoLoginAllowed = input.autoLogin;
    if (_disposed || scope.isDisposed) return;
    if (mappedProfile != null) {
      _user.value = _mergeUserSummary(
        base: _user.value,
        override: mappedProfile,
      );
    }
    _needsInteraction.value = null;
    _error.value = null;
    unawaited(_store.revalidateStaleVisible());
  }

  Future<SigninScanHandle> prepareSigninScan() {
    final scope = _activeScope;
    final client = _requireActiveClient();
    return prepareSigninScanWithRecovery(
      client: client,
      vault: _credentialVault,
      expectedUsername: scope?.account.username ?? '',
      autoLoginAllowed: scope?.autoLoginAllowed ?? _autoLoginEnabled,
    );
  }

  Future<bool> recoverAuthForAgendaSync() async {
    final scope = _activeScope;
    if (_disposed || scope == null || scope.isDisposed) return false;
    try {
      await _store.refreshCoreSlot(
        CoreSlotId.campusProfile,
        userInitiated: false,
        forceRefresh: true,
      );
      return !_disposed &&
          !scope.isDisposed &&
          _store.campusProfile.value.issue == null;
    } on Object {
      return false;
    }
  }

  @override
  BridgeSessionClient requireActiveWriteClient() => _requireActiveClient();

  @override
  ResourceStore get writeStore => _store;

  @override
  void markMutationCommitted() => _bumpMutationEpoch();

  Future<String> exportRawDiagnostics() async {
    final client = activeClient;
    if (client == null) return '{"enabled":false,"records":[]}';
    return client.exportRawDiagnostics();
  }

  Future<CacheUsageSummary> cacheUsage() {
    final client = activeClient;
    if (_disposed || client == null) {
      return Future<CacheUsageSummary>.value(emptyCacheUsageSummary);
    }
    return client.cacheUsage();
  }

  Future<CacheClearOutcome> clearBusinessCache() async {
    final client = _requireActiveClient();
    final outcome = await client.clearBusinessCache();
    _store.clearBusinessSlots();
    return outcome;
  }

  Future<List<String>> readJudgeOverrides({required String term}) =>
      _requireActiveClient().readJudgeOverrides(term: term);

  Future<GradeScoreBaseline?> readGradeScoreBaseline({required String term}) =>
      _requireActiveClient().readGradeScoreBaseline(term: term);

  Future<GradeScoreBaseline?> updateGradeScoreBaseline({
    required GradeScoreBaseline latest,
    GradeScoreBaseline? legacy,
  }) => _requireActiveClient().updateGradeScoreBaseline(
    latest: latest,
    legacy: legacy,
  );

  Future<CampusAccountSnapshot> readCachedCampusAccount() =>
      _requireActiveClient().readCachedCampusAccount();

  Future<PortalIdentity> fetchPortalIdentity() =>
      _requireActiveClient().fetchPortalIdentity();

  Future<NetworkUsage> fetchNetworkUsage() =>
      _requireActiveClient().fetchNetworkUsage();

  Future<FinanceSnapshot?> readCachedFinance() =>
      _requireActiveClient().readCachedFinance();

  Future<FinanceSnapshot> fetchFinanceIncomes() =>
      _requireActiveClient().fetchFinanceIncomes();

  Future<HealthCloudPage> fetchHealthCloudPage({String? year}) =>
      _requireActiveClient().fetchHealthCloudPage(year: year);

  IhomeService? get ihome => activeClient?.ihome;
  BhpanService? get bhpan => activeClient?.bhpan;
  CloudPrintService? get cloudPrint => activeClient?.cloudPrint;
  AgendaBackend? get agendaBackend => _activeScope?.client.agendaBackend;

  BridgeSessionClient _requireActiveClient() {
    final scope = _activeScope;
    if (_disposed || scope == null || scope.isDisposed) {
      throw const BackendException(
        UbaaErrorCode.authenticationRequired,
        clientDisposed: true,
      );
    }
    return scope.client;
  }

  Future<void> _teardownActiveScope() async {
    final scope = _activeScope;
    _activeScope = null;
    if (scope != null) {
      _accountGeneration++;
      await scope.dispose(disposeClient: true);
    } else {
      _store.resetAll();
      _store.attachClient(null);
    }
  }

  Future<void> _disposeUnauthenticatedClient() async {
    final client = _unauthenticatedClient;
    _unauthenticatedClient = null;
    if (client != null) {
      try {
        await client.dispose();
      } on Object {}
    }
  }

  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    _accountGeneration++;
    final netSub = _networkSubscription;
    _networkSubscription = null;
    if (netSub != null) {
      await netSub.cancel();
    }
    await _teardownActiveScope();
    await _disposeUnauthenticatedClient();
    _interactiveLogin.dispose();
    _store.dispose();
    _phase.dispose();
    _user.dispose();
    _offline.dispose();
    _needsInteraction.dispose();
    _error.dispose();
    _accountScope.dispose();
    _mutationEpoch.dispose();
  }
}
