import 'dart:async';

import 'package:clock/clock.dart';
import 'package:flutter/foundation.dart';
import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_platform/shared_accounts.dart';
import 'package:ubaa_platform/ubaa_platform.dart'
    show LocalDiagnostics, DiagnosticOperation, DiagnosticInitializationStage;

import '../controller/diagnostic_calls.dart';
import '../controller/error_mapper.dart';

import '../bridge/bridge_adapter.dart';
import '../bridge/bridge_exceptions.dart';
import '../bridge/contract_version.dart';
import '../bridge/live_bridge_adapter.dart';
import '../services/assistant.dart';
import '../services/assistant_business.dart';
import '../services/assistant_campus.dart';
import '../store/course_hub_store.dart';
import '../store/resource_keys.dart';
import '../store/resource_store.dart';
import '../store/resource_store_helpers.dart';
import 'account_lifecycle.dart';
import 'assistant_data.dart';
import 'account_scope_state.dart';
import 'app_session_helpers.dart';
import 'app_session_reads.dart';
import 'app_session_writes.dart';
import 'session_auth_coordinator.dart';

/// 应用顶层会话协调器：持有最小核心信号量与唯一 [ResourceStore]。
final class AppSession with AppSessionWrites, AppSessionReads {
  AppSession({
    required String configDir,
    LocalDiagnostics? diagnostics,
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
         diagnostics: diagnostics,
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
  @override
  LocalDiagnostics get diagnostics => _store.diagnostics;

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
  final _featureMutations = <FeatureId, int>{};
  final _scheduleImportProgress = ValueNotifier<ScheduleImportProgress?>(null);
  late final _auth = SessionAuthCoordinator(
    diagnostics: diagnostics,
    signals: (
      phase: _phase,
      error: _error,
      needsInteraction: _needsInteraction,
      user: _user,
    ),
    isDisposed: () => _disposed,
    activeScope: () => _activeScope,
    requireActiveClient: _requireActiveClient,
    loginClient: () => _unauthenticatedClient,
    setLoginClient: (client) => _unauthenticatedClient = client,
    openClient: _openBridgeClient,
    setAutoLoginEnabled: (enabled) => _autoLoginEnabled = enabled,
    teardownActiveScope: _teardownActiveScope,
    activateOpenedScope: _activateOpenedScope,
    lifecycle: _lifecycle,
    localAccountStore: _localAccountStore,
    appService: _appService,
    revalidateStaleVisible: _store.revalidateStaleVisible,
  );

  ValueListenable<AppPhase> get phase => _phase;
  ValueListenable<UserSummary?> get user => _user;
  @override
  ValueListenable<bool> get offline => _offline;
  ValueListenable<String?> get needsInteraction => _needsInteraction;
  ValueListenable<UiError?> get error => _error;
  ValueListenable<AccountScope> get accountScope => _accountScope;
  ValueListenable<int> get mutationEpochListenable => _mutationEpoch;
  ValueListenable<LoginVerificationState?> get loginVerification =>
      _auth.verification;
  ResourceStore get store => _store;

  AccountSessionScope? _activeScope;
  BridgeSessionClient? _unauthenticatedClient;
  StreamSubscription<bool>? _networkSubscription;
  int _accountGeneration = 0;
  bool _disposed = false;
  bool _autoLoginEnabled = true;

  @override
  bool get isDisposed => _disposed;
  @override
  int get accountGeneration => _accountGeneration;
  Map<FeatureId, int> get featureMutations =>
      Map.unmodifiable(_featureMutations);
  ValueListenable<ScheduleImportProgress?> get scheduleImportProgress =>
      _scheduleImportProgress;

  void clearScheduleImportProgress() => _scheduleImportProgress.value = null;

  final _assistant = ValueNotifier<AiService?>(null);
  AiService? get assistant => _assistant.value;
  ValueListenable<AiService?> get assistantListenable => _assistant;

  /// 已打开的课堂跟随本次登录内的启停，不会接入下一次登录。
  ValueListenable<RecordingStudyService?>? get classroomStudy =>
      _activeScope?.assistantListenable;

  bool get canManageAssistant => _activeScope?.canManageAssistant ?? false;
  Object _assistantLifetime = Object();
  Object get assistantLifetime => _assistantLifetime;

  void _publishAssistant() {
    final next = _activeScope?.assistant;
    if (next == null && assistant != null) _assistantLifetime = Object();
    _assistant.value = next;
  }

  Future<void> setAssistantEnabled(bool enabled) =>
      _requireActiveScope().setAssistantEnabled(enabled);

  Future<String?> assistantRecipient() async {
    final profiles = _requireActiveScope().profiles;
    return (await profiles.load()).firstOrNull?.name;
  }

  /// 关闭时只借用本机存储句柄，不创建助手、同步客户端或模型会话。
  Future<void> clearAssistantLocalData() async {
    final scope = _requireActiveScope();
    final service = scope.assistant;
    if (service != null) return service.clearLocalData();
    final profiles = scope.profiles;
    await clearStoredAssistantData(
      profiles,
      configDir: _configDir,
      current: () =>
          !scope.isDisposed &&
          identical(scope, _activeScope) &&
          identical(profiles, scope.profiles) &&
          scope.assistant == null,
    );
  }

  void _setActiveScope(AccountSessionScope? scope) {
    _activeScope = scope;
    _publishAssistant();
  }

  String? get localAccountId => _activeScope?.account.id;
  String? get localAccountUsername => _activeScope?.account.username;
  @override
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
      } on Object catch (error, stack) {
        if (!_disposed) {
          diagnostics.record(
            operation: DiagnosticOperation.initialization,
            error: UbaaErrorMapper.fromObject(error),
            cause: error,
            stackTrace: stack,
            initializationStage:
                DiagnosticInitializationStage.localAccountRestore,
          );
        }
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
      final binding = await captureStoredAccount(accounts, account);
      cacheKey = await accounts.sessionKey(account, binding?.snapshot);
      if (_disposed) return false;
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
    } on Object catch (error, stack) {
      if (!_disposed) {
        diagnostics.record(
          operation: DiagnosticOperation.initialization,
          error: UbaaErrorMapper.fromObject(error),
          cause: error,
          stackTrace: stack,
          initializationStage: DiagnosticInitializationStage.sessionState,
        );
      }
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
    diagnostics.bindAccount(
      account.id,
      persistent: _localAccountStore != null && account.id != account.username,
    );
    _store.attachClient(client, accountId: account.id);
    _store.seedFromBootstrap(snapshot);
    final mergedUser = _mergeUserSummary(
      dataId: _localAccountStore is AccountStateStore ? account.dataId : null,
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
    final accounts = _localAccountStore;
    final scope = AccountSessionScope(
      accounts: accounts is AccountStateStore ? accounts : null,
      onAssistantChanged: _publishAssistant,
      createAssistant: (profiles) => AccountAssistant(
        profiles,
        resources: _store,
        syncClient: client is LiveBridgeSessionClient
            ? client.assistantSyncClient
            : null,
        business: AssistantBusiness(client, this),
        campus: client is LiveBridgeSessionClient
            ? AssistantCampus(_store, client)
            : null,
        configDir: _configDir,
      ),
      generation: gen,
      account: account,
      client: client,
      store: _store,
      autoLoginAllowed: _autoLoginEnabled,
      sharedSnapshot: sharedSnapshot,
    );
    _setActiveScope(scope);
    _user.value = mergedUser ?? UserSummary(username: account.username);
    _needsInteraction.value = null;
    _error.value = null;
    scope.eventSubscription = client.subscribeEvents().listen(
      (event) => unawaited(_handleBridgeEvent(scope, event)),
      onError: (Object _) {},
    );
    await Future.wait([refreshAccountScope(), scope.restoreAssistant()]);
    if (_disposed || scope.isDisposed || !identical(_activeScope, scope)) {
      return;
    }
    _phase.value = AppPhase.home;
    if (triggerStartupRevalidation) {
      unawaited(_store.revalidateHomeOnStartup());
    }
  }

  Future<void> refreshAccountScope() async {
    final scope = _activeScope;
    if (_disposed || scope == null || scope.isDisposed) return;
    final gen = scope.generation;
    try {
      final value = await scope.client.accountScope();
      if (_disposed || scope.isDisposed || gen != _accountGeneration) return;
      _store.setAccountScope(value);
      _accountScope.value = value;
    } on Object catch (error, stack) {
      if (!_disposed && gen == _accountGeneration) {
        diagnostics.capture(
          DiagnosticOperation.accountScope,
          error,
          stack,
          background: true,
        );
      }
    }
  }

  @override
  void reportSchoolError(UiError issue) {
    if (!_disposed && issue.code == UbaaErrorCode.updateRequired) {
      _error.value = issue;
    }
  }

  void _onCoreDataUpdated(CoreSlotId id, Object data) {
    if (_disposed || _activeScope == null) return;
    if (id == CoreSlotId.campusProfile && data is UserSummary) {
      _user.value = _mergeUserSummary(base: _user.value, override: data);
      unawaited(refreshAccountScope());
    } else if (id == CoreSlotId.portalIdentity && data is PortalIdentity) {
      _user.value = _mergeUserSummary(base: _user.value, identity: data);
      unawaited(refreshAccountScope());
    } else if (!homeAccountScopeResolved(_accountScope.value) &&
        (id == CoreSlotId.scheduleToday ||
            id == CoreSlotId.scheduleWeeks ||
            id == CoreSlotId.scheduleTerms ||
            id == CoreSlotId.exams ||
            id == CoreSlotId.grades)) {
      unawaited(refreshAccountScope());
    }
  }

  UserSummary? _mergeUserSummary({
    String? dataId,
    UserSummary? base,
    UserSummary? override,
    PortalIdentity? identity,
  }) => mergeSessionUserSummary(
    activeUsername: _activeScope?.account.username,
    dataId:
        dataId ??
        (_localAccountStore is AccountStateStore ? localAccountId : null),
    base: base,
    override: override,
    identity: identity,
  );

  Future<BridgeSessionClient> _openBridgeClient() =>
      _bridge.open(configDir: _configDir, appService: _appService);

  Future<void> _openLoginClient() async {
    if (_disposed) return;
    await _teardownActiveScope();
    if (_disposed) return;
    if (_unauthenticatedClient == null) {
      final client = await _openBridgeClient();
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

  void configureAccountSwitch({
    required Future<bool> Function() confirm,
    required Future<void> Function(LocalAccount) clearPreferences,
  }) {
    _auth.confirmSwitch = confirm;
    _auth.clearPreferences = clearPreferences;
  }

  Future<void> login(
    LoginInput input, {
    bool triggerStartupRevalidation = true,
  }) => _auth.login(
    input,
    triggerStartupRevalidation: triggerStartupRevalidation,
  );

  AccountLifecycle _lifecycle(BridgeSessionClient client) => AccountLifecycle(
    directory: _configDir,
    store: _localAccountStore,
    vault: _credentialVault,
    useNativeAgenda: client is LiveBridgeSessionClient,
  );

  void setLoginCaptchaAnswer(ConnectionMode route, String answer) =>
      _auth.setLoginCaptchaAnswer(route, answer);

  Future<void> refreshLoginCaptcha(ConnectionMode route) =>
      _auth.refreshLoginCaptcha(route);

  void cancelLoginCaptcha() => _auth.cancelLoginCaptcha();

  Future<void> submitLoginCaptcha() => _auth.submitLoginCaptcha();

  /// 显式登出并彻底销毁当前账号作用域与缓存槽位（零跨账号泄漏）。
  Future<void> logout({
    bool clearAccount = false,
    Future<void> Function()? clearPreferences,
  }) async {
    if (clearAccount && (_disposed || _activeScope == null)) {
      throw const LocalAccountConflict();
    }
    if (_disposed) return;
    cancelLoginCaptcha();
    final generation = ++_accountGeneration;
    SharedAccountBinding? binding;
    var pendingPreferences = clearAccount ? clearPreferences : null;
    (Object, StackTrace)? failure;
    final scope = _activeScope;
    _setActiveScope(null);
    diagnostics.bindAccount(null);
    _auth.recoveryOrigin = null;

    try {
      _appService?.clearAccount();
      if (scope != null) {
        await scope.dispose(
          beforeDisposeClient: () => _lifecycle(scope.client).logoutAccount(
            account: scope.account,
            snapshot: scope.sharedSnapshot,
            clearAccount: clearAccount,
            onMaterialClearFailure: clearPreferences == null
                ? null
                : () async {
                    pendingPreferences = null;
                    await clearPreferences();
                  },
            logout: (revoked) async {
              binding = revoked;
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
    } on Object catch (error, stack) {
      failure = (error, stack);
    } finally {
      _user.value = null;
      _needsInteraction.value = null;
      _error.value = null;
      _accountScope.value = AccountScope.initial;
      try {
        await _openLoginClient();
      } on Object catch (error, stack) {
        failure ??= (error, stack);
      }
    }
    final clear = pendingPreferences;
    if (clear != null && failure?.$1 is! LocalAccountConflict) {
      if (_disposed || generation != _accountGeneration) {
        throw const LocalAccountConflict();
      }
      // 释放客户端和打开登录页时也可能发生同号重登。核实撤销代次后再清偏好。
      final revoked = binding;
      if (revoked == null) {
        if (_localAccountStore is AccountStateStore) {
          throw const LocalAccountConflict();
        }
        await clear();
      } else {
        final accounts = revoked.accounts;
        Future<void> clearCurrent() async {
          final current = await accounts.capture();
          if (current?.state.owner != null ||
              current?.state.revision != revoked.generation + 1)
            throw const LocalAccountConflict();
          await clear();
        }

        if (accounts is MobileAccountStateStore) {
          await accounts.materials.coordinate(clearCurrent);
        } else {
          await clearCurrent();
        }
      }
    }
    if (failure case (final error, final stack)) {
      Error.throwWithStackTrace(error, stack);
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
        if (event.resource == 'evaluation') {
          markMutationCommitted(FeatureId.evaluation);
        }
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
      case ScheduleImportProgressEvent():
        _scheduleImportProgress.value = ScheduleImportProgress(
          term: event.term,
          completedWeeks: event.completedWeeks,
          totalWeeks: event.totalWeeks,
          finished: false,
          route: null,
        );
      case RequestL0bCredentialEvent():
        await _handleL0bCredentialRequest(scope, event.requestId);
      case AuthNeedsInteractionEvent():
        _auth.recoveryOrigin = diagnostics
            .capture(
              DiagnosticOperation.reauthentication,
              BackendException(switch (event.reason) {
                'l0b_timeout' => UbaaErrorCode.timeout,
                'l0b_invalid_credentials' => UbaaErrorCode.invalidCredentials,
                _ => UbaaErrorCode.authenticationRequired,
              }),
              StackTrace.current,
              background: true,
            )
            .issueId;
        _needsInteraction.value = formatAuthInteractionReason(event.reason);
      case SessionChangedEvent():
        if (event.authenticated) {
          _auth.recoveryOrigin = null;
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
    scope: scope,
    accounts: _localAccountStore,
    vault: _credentialVault,
    requestId: requestId,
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
    cancelLoginCaptcha();
    _accountGeneration++;
    _setActiveScope(null);
    diagnostics.bindAccount(null);
    _auth.recoveryOrigin = null;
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
    if (_disposed || scope.isDisposed || _offline.value) return;
    await _store.revalidateStaleVisible();
  }

  /// 诊断排障：显式重置网络连接池与路由状态并重验当前可见槽位。
  Future<void> resetNetworkRouting() async {
    final client = activeClient;
    if (_disposed || client == null) return;
    try {
      await client.resetNetworkRouting();
    } on Object catch (error, stack) {
      if (_disposed || !identical(activeClient, client)) return;
      throw diagnostics.capture(DiagnosticOperation.routeChange, error, stack);
    }
    if (_activeScope != null && !_activeScope!.isDisposed) {
      await _store.revalidateStaleVisible();
    }
  }

  Future<void> setCampusPreference(CampusPreference preference) async {
    final scope = _activeScope;
    if (_disposed || scope == null || scope.isDisposed) return;
    final value = await scope.client.setCampusPreference(preference);
    if (_disposed || scope.isDisposed) return;
    _store.setAccountScope(value);
    _accountScope.value = value;
  }

  /// 主页在位重认证：失败不退出主页、不销毁缓存，校验账号一致并支持验证码交互。
  Future<void> reauthenticateInPlace(
    LoginInput input, {
    AiTaskAuthentication? task,
  }) => _auth.reauthenticateInPlace(input, task: task);

  Future<SigninScanHandle> prepareSigninScan() {
    final scope = _requireActiveScope();
    return prepareSigninScanWithRecovery(
      scope: scope,
      accounts: _localAccountStore,
      vault: _credentialVault,
      diagnostics: diagnostics,
      isCurrent: () =>
          !_disposed && identical(_activeScope, scope) && !scope.isDisposed,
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
  void markMutationCommitted(FeatureId? feature) {
    if (_disposed || feature == null) return;
    _featureMutations.update(feature, (epoch) => epoch + 1, ifAbsent: () => 1);
    _mutationEpoch.value++;
  }

  Future<String> exportRawDiagnostics() async {
    final client = activeClient;
    if (client == null) return '{"enabled":false,"records":[]}';
    return client.exportRawDiagnostics();
  }

  Future<T> _cacheCall<T>(
    BridgeSessionClient client,
    Future<T> Function() call,
  ) async {
    final watch = Stopwatch()..start();
    try {
      return await call();
    } on Object catch (error, stack) {
      if (_disposed || !identical(client, activeClient)) rethrow;
      throw diagnostics.capture(
        DiagnosticOperation.cache,
        error,
        stack,
        elapsed: watch.elapsed,
      );
    }
  }

  Future<CacheUsageSummary> cacheUsage() {
    final client = activeClient;
    if (_disposed || client == null) {
      return Future<CacheUsageSummary>.value(emptyCacheUsageSummary);
    }
    return _cacheCall(client, client.cacheUsage);
  }

  Future<CacheClearOutcome> clearBusinessCache() async {
    final client = _requireActiveClient();
    final outcome = await _cacheCall(client, client.clearBusinessCache);
    if (_disposed || !identical(client, activeClient)) return outcome;
    if (outcome.maintenanceError case final failure?) {
      diagnostics.capture(
        DiagnosticOperation.cache,
        failure,
        StackTrace.current,
      );
    }
    _store.clearBusinessSlots();
    return outcome;
  }

  @override
  AgendaBackend? get activeAgendaBackend => _activeScope?.client.agendaBackend;

  BridgeSessionClient _requireActiveClient() => _requireActiveScope().client;

  AccountSessionScope _requireActiveScope() {
    final scope = _activeScope;
    if (_disposed || scope == null || scope.isDisposed) {
      throw const BackendException(
        UbaaErrorCode.authenticationRequired,
        clientDisposed: true,
      );
    }
    return scope;
  }

  Future<void> _teardownActiveScope() async {
    final scope = _activeScope;
    if (scope != null) _accountGeneration++;
    _setActiveScope(null);
    diagnostics.bindAccount(null);
    _auth.recoveryOrigin = null;
    _featureMutations.clear();
    _auth.invalidateAttempt(clearPending: false);
    if (!_disposed) clearScheduleImportProgress();
    if (scope != null) {
      if (!_disposed) _auth.clearPendingVerification();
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
      } on Object {
        // 登录客户端已从会话解绑，清理失败不能阻止其他资源释放。
      }
    }
  }

  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    _accountGeneration++;
    final netSub = _networkSubscription;
    _networkSubscription = null;
    await Future.wait([
      if (netSub != null) netSub.cancel(),
      _teardownActiveScope(),
    ]);
    await _disposeUnauthenticatedClient();
    _auth.dispose();
    _store.dispose();
    _phase.dispose();
    _user.dispose();
    _offline.dispose();
    _needsInteraction.dispose();
    _error.dispose();
    _accountScope.dispose();
    _assistant.dispose();
    _mutationEpoch.dispose();
    _scheduleImportProgress.dispose();
  }
}
