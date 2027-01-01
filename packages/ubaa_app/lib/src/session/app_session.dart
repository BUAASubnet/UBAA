import 'dart:async';

import 'package:clock/clock.dart';
import 'package:flutter/foundation.dart';
import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/shared_accounts.dart';
import 'package:ubaa_app/platform.dart'
    show LocalDiagnostics, DiagnosticOperation, DiagnosticInitializationStage;

import '../controller/diagnostic_calls.dart';
import '../controller/error_mapper.dart';

import '../host/coordinators/telemetry_recorder.dart';
import '../bridge/bridge_adapter.dart';
import '../bridge/bridge_exceptions.dart';
import '../bridge/live_bridge_adapter.dart';
import '../services/assistant.dart';
import '../services/assistant_business.dart';
import '../services/assistant_campus.dart';
import '../store/course_hub_store.dart';
import '../store/resource_keys.dart';
import '../store/resource_store.dart';
import '../store/resource_store_helpers.dart';
import 'account_lifecycle.dart';
import 'authenticated_session.dart';
import 'app_session_helpers.dart';
import 'login_context.dart';

/// 控制启动、登录、原地重认证和异步退出。
final class AppSession {
  AppSession({
    required String configDir,
    LocalDiagnostics? diagnostics,
    this.telemetry,
    BridgeAdapter? bridge,
    LocalAccountStore? localAccountStore,
    CredentialVault? credentialVault,
    Stream<bool>? networkChanges,
    BridgeAppService? appService,
    Duration dynamicEvictionDuration = ResourceStore.defaultEvictionDuration,
    DateTime Function()? now,
    @visibleForTesting
    AccountAssistant Function(
      AiProfileStore profiles,
      ResourceStore resources,
      AssistantBusiness business,
      AssistantCampus? campus,
    )?
    createAssistant,
  }) : _configDir = configDir,
       _bridge = bridge ?? const LiveBridgeAdapter(),
       _localAccountStore = localAccountStore,
       _credentialVault = credentialVault,
       _networkChanges = networkChanges,
       _appService = appService,
       _dynamicEvictionDuration = dynamicEvictionDuration,
       _now = now ?? clock.now,
       _createAssistant = createAssistant,
       diagnostics =
           diagnostics ?? telemetry?.diagnostics ?? LocalDiagnostics() {
    this.diagnostics.sessionSnapshot = () => (
      phase: _phase.value,
      scope: _accountScope.value,
      offline: _offline.value,
      needsInteraction: _needsInteraction.value != null,
    );
  }

  final Duration _dynamicEvictionDuration;
  final DateTime Function() _now;
  final AccountAssistant Function(
    AiProfileStore profiles,
    ResourceStore resources,
    AssistantBusiness business,
    AssistantCampus? campus,
  )?
  _createAssistant;
  final LocalDiagnostics diagnostics;
  final HostTelemetryRecorder? telemetry;
  final String _configDir;
  final BridgeAdapter _bridge;
  final LocalAccountStore? _localAccountStore;
  final CredentialVault? _credentialVault;
  final Stream<bool>? _networkChanges;
  BridgeAppService? _appService;
  void attachAppService(BridgeAppService service) {
    _appService = service;
    _auth.appService = service;
    service.setAccount(username: localAccountUsername);
    final client = activeClient;
    if (client is LiveBridgeSessionClient) {
      client.agentClient.attachAppService(appService: service);
    }
  }

  final ValueNotifier<AppPhase> _phase = ValueNotifier<AppPhase>(
    AppPhase.splash,
  );
  final ValueNotifier<UserSummary?> _user = ValueNotifier<UserSummary?>(null);
  final ValueNotifier<bool> _offline = ValueNotifier<bool>(false);
  final ValueNotifier<String?> _needsInteraction = ValueNotifier<String?>(null);
  String? _needsInteractionRawReason;
  final ValueNotifier<UiError?> _error = ValueNotifier<UiError?>(null);
  final ValueNotifier<AccountScope> _accountScope = ValueNotifier<AccountScope>(
    initialAccountScope,
  );
  late final _auth = LoginContext(
    telemetry: telemetry,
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
    openClient: _openBridgeClient,
    teardownActiveScope: _teardownActiveScope,
    activateOpenedScope: _activateOpenedScope,
    lifecycle: _lifecycle,
    localAccountStore: _localAccountStore,
    appService: _appService,
    revalidateStaleVisible: () => store.revalidateStaleVisible(),
    onDeferredInvalidation: (scope, reason) =>
        _handleAccountInvalidated(scope, reason, forceClose: true),
  );

  ValueListenable<AppPhase> get phase => _phase;
  ValueListenable<UserSummary?> get user => _user;
  ValueListenable<bool> get offline => _offline;
  ValueListenable<String?> get needsInteraction => _needsInteraction;
  ValueListenable<UiError?> get error => _error;
  ValueListenable<AccountScope> get accountScope => _accountScope;
  ValueListenable<LoginVerificationState?> get loginVerification =>
      _auth.verification;
  AuthenticatedSession? _activeScope;
  AuthenticatedSession? get authenticated => _activeScope;
  AuthenticatedSession get current => _requireActiveScope();
  ResourceStore get store => current.store;
  StreamSubscription<bool>? _networkSubscription;
  bool _disposed = false;
  bool get isDisposed => _disposed;

  final _assistant = ValueNotifier<AiService?>(null);
  AiService? get assistant => _assistant.value;
  ValueListenable<AiService?> get assistantListenable => _assistant;

  final _assistantExplicitlyDisabled = ValueNotifier<bool>(false);
  bool get assistantExplicitlyDisabled => _assistantExplicitlyDisabled.value;
  ValueListenable<bool> get assistantExplicitlyDisabledListenable =>
      _assistantExplicitlyDisabled;

  bool get canManageAssistant => _activeScope?.canManageAssistant ?? false;
  Object _assistantLifetime = Object();
  Object get assistantLifetime => _assistantLifetime;

  void _publishAssistant() {
    final next = _activeScope?.assistant;
    if (next == null && assistant != null) _assistantLifetime = Object();
    _assistant.value = next;
    _assistantExplicitlyDisabled.value =
        next == null && (_activeScope?.assistantExplicitlyDisabled ?? false);
  }

  Future<void> setAssistantEnabled(bool enabled) =>
      _requireActiveScope().setAssistantEnabled(enabled);

  Future<String?> assistantRecipient() async {
    final profiles = _requireActiveScope().profiles;
    return (await profiles.load()).firstOrNull?.name;
  }

  void _setActiveScope(AuthenticatedSession? scope) {
    _activeScope = scope;
    _publishAssistant();
  }

  String? get localAccountId => _activeScope?.account.id;
  String? get localAccountUsername => _activeScope?.account.username;
  BridgeSessionClient? get activeClient =>
      _activeScope?.isActive == true ? _activeScope!.client : _auth.candidate;

  void clearError() {
    if (_disposed) return;
    _error.value = null;
  }

  /// 冷启动引导：有本地可用账号与密钥时同步灌入 [BootstrapData] 后零帧切入主页；
  /// 存储锁定或无账号时安全进入登录页。
  Future<void> bootstrap({bool triggerStartupRevalidation = true}) async {
    if (_disposed || _activeScope != null) return;
    _phase.value = AppPhase.checkingSession;
    await diagnostics.flushed;
    if (_disposed) return;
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
    await _auth.prepare();
    if (!_disposed) _phase.value = AppPhase.login;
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
      _appService?.setAccount();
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
    if (_disposed) {
      await client.dispose();
      return;
    }

    diagnostics.bindAccount(
      account.id,
      persistent: _localAccountStore != null && account.id != account.username,
    );
    await diagnostics.flushed;
    if (_disposed) {
      await client.dispose();
      return;
    }
    final resources = ResourceStore(
      telemetry: telemetry,
      client: client,
      accountId: account.id,
      diagnostics: diagnostics,
      dynamicEvictionDuration: _dynamicEvictionDuration,
      now: _now,
    )..seedFromBootstrap(snapshot);
    resources.onCoreDataUpdated = _onCoreDataUpdated;
    resources.onAccountScopeUpdated = (resolved) {
      if (!_disposed && _activeScope?.isActive == true) {
        _accountScope.value = resolved;
      }
    };
    resources.onUpdateRequired = reportSchoolError;
    resources.onLoadCourseHub = ({required forceRefresh}) =>
        resources.ensureCourseHubLoaded(
          agendaService: resources.agendaService,
          forceRefresh: forceRefresh,
        );
    final mergedUser = _mergeUserSummary(
      dataId: _localAccountStore is AccountStateStore ? account.dataId : null,
      base:
          snapshot.effectiveProfile ??
          initialProfile ??
          UserSummary(username: account.username),
      override: initialProfile,
      identity: snapshot.campusProfile,
    );
    if (mergedUser != null && !resources.campusProfile.value.hasData) {
      resources.campusProfile.seed(
        mergedUser,
        updatedAt: snapshot.fetchedAt ?? DateTime.now(),
        stale: true,
      );
    }
    final accounts = _localAccountStore;
    late final AuthenticatedSession scope;
    scope = AuthenticatedSession(
      accounts: accounts is AccountStateStore ? accounts : null,
      onAssistantChanged: _publishAssistant,
      createAssistant: (profiles) {
        final business = AssistantBusiness(client, scope);
        final campus = client is LiveBridgeSessionClient
            ? AssistantCampus(resources, client)
            : null;
        return _createAssistant?.call(profiles, resources, business, campus) ??
            AccountAssistant(
              profiles,
              resources: resources,
              business: business,
              campus: campus,
              configDir: _configDir,
              onMemoriesChanged: () =>
                  scope.cloudSync?.scheduleAiMemoriesPush(),
              onHistoryChanged: () => scope.cloudSync?.scheduleAiHistoryPush(),
              onFlushHistory: () =>
                  scope.cloudSync?.flushAiHistoryPush() ?? Future.value(),
              onFetchConversationChunks: (id) =>
                  scope.cloudSync?.fetchConversationChunks(id) ??
                  Future.value(0),
            );
      },
      offline: _offline,
      accountKey:
          mergedUser?.accountScope ?? mergedUser?.username ?? account.username,
      account: account,
      client: client,
      store: resources,
      autoLoginAllowed: _auth.autoLoginEnabled,
      sharedSnapshot: sharedSnapshot,
    );
    _accountScope.value = initialAccountScope;
    _setActiveScope(scope);
    _user.value = mergedUser ?? UserSummary(username: account.username);
    _needsInteractionRawReason = null;
    _needsInteraction.value = null;
    _error.value = null;
    scope.eventSubscription = client.subscribeEvents().listen(
      (event) => unawaited(_handleBridgeEvent(scope, event)),
      onError: (Object _) {},
    );
    await refreshAccountScope(hydrateLocal: false);
    if (_disposed || !scope.isActive) return;
    await resources.hydrateHomeLocalCache();
    if (_disposed || !scope.isActive) return;
    _phase.value = AppPhase.home;
    await Future.wait([
      scope.restoreAssistant(),
      scope.restoreMailCredential(),
    ]);
    unawaited(_startCloudSync(scope));
    if (triggerStartupRevalidation && scope.isActive) {
      unawaited(resources.revalidateHomeOnStartup());
    }
  }

  Future<void> _startCloudSync(AuthenticatedSession scope) async {
    final sync = scope.cloudSync;
    if (sync == null || _disposed || !scope.isActive) return;
    try {
      await sync.openAccount(scope.account.id);
      if (_disposed || !scope.isActive) return;
      await sync.importLegacyAccountData();
      if (_disposed || !scope.isActive) return;
      await sync.onSessionReady();
    } on Object {
      // 同步服务初始化或后台探测失败绝不阻断登录与主页使用。
    }
  }

  Future<void> refreshAccountScope({bool hydrateLocal = true}) async {
    final scope = _activeScope;
    if (_disposed || scope == null || !scope.isActive) return;
    try {
      final value = await scope.client.accountScope();
      if (_disposed || !scope.isActive) return;
      store.setAccountScope(value, hydrateLocal: hydrateLocal);
      _accountScope.value = value;
    } on Object catch (error, stack) {
      if (!_disposed && scope.isActive) {
        diagnostics.capture(
          DiagnosticOperation.accountScope,
          error,
          stack,
          background: true,
        );
      }
    }
  }

  void reportSchoolError(UiError issue) {
    if (!_disposed && issue.code == UbaaErrorCode.updateRequired) {
      _error.value = issue;
    }
  }

  void _onCoreDataUpdated(CoreSlotId id, Object data) {
    if (_disposed || _activeScope?.isActive != true) return;
    if (id == CoreSlotId.campusProfile && data is UserSummary) {
      _user.value = _mergeUserSummary(base: _user.value, override: data);
      unawaited(refreshAccountScope());
    } else if (id == CoreSlotId.portalIdentity && data is PortalProfile) {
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
    PortalProfile? identity,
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

  Future<void>? _signingOut;
  AuthenticatedSession? _signingOutScope;

  Future<void> logout({
    bool clearAccount = false,
    Future<void> Function()? clearPreferences,
  }) {
    final scope = _activeScope;
    if (_disposed || scope == null || !scope.isActive) {
      if (clearAccount) throw const LocalAccountConflict();
      return _signingOut ?? Future.value();
    }
    return logoutOwner(
      scope,
      clearAccount: clearAccount,
      clearPreferences: clearPreferences,
    );
  }

  /// 按归属作用域幂等退出：失效或已被新账号替换的旧 owner 绝不误退新会话，也不抛未捕获异常。
  Future<void> logoutOwner(
    AuthenticatedSession owner, {
    bool clearAccount = false,
    Future<void> Function()? clearPreferences,
  }) {
    if (_disposed) {
      if (clearAccount) throw const LocalAccountConflict();
      return Future.value();
    }
    if (identical(_activeScope, owner) && owner.isActive) {
      return _closeSession(
        owner,
        () => _revoke(owner, clearAccount, clearPreferences),
      );
    }
    if (clearAccount) throw const LocalAccountConflict();
    if (_signingOut != null && identical(_signingOutScope, owner)) {
      return _signingOut!;
    }
    return Future.value();
  }

  Future<void> _closeSession(
    AuthenticatedSession scope,
    Future<void> Function()? revoke, {
    String? reason,
  }) {
    cancelLoginCaptcha();
    scope.stop();
    _signingOutScope = scope;
    _phase.value = AppPhase.signingOut;
    _auth.recoveryOrigin = null;
    _appService?.setAccount();
    return _signingOut = _finishExit(scope, revoke, reason);
  }

  Future<void> _finishExit(
    AuthenticatedSession scope,
    Future<void> Function()? revoke,
    String? reason,
  ) async {
    (Object, StackTrace)? revokeFailure;
    if (revoke != null) {
      try {
        await revoke();
      } on Object catch (error, stack) {
        revokeFailure = (error, stack);
      }
    }
    for (final action in [
      scope.drain,
      ?scope.clearPlatformState,
      scope.dispose,
    ]) {
      try {
        await action();
      } on Object catch (error, stack) {
        if (!_disposed) {
          diagnostics.capture(
            DiagnosticOperation.logout,
            error,
            stack,
            background: true,
          );
        }
      }
    }
    _setActiveScope(null);
    diagnostics.bindAccount(null);
    _user.value = null;
    _needsInteractionRawReason = null;
    _needsInteraction.value = reason;
    _error.value = null;
    _accountScope.value = initialAccountScope;
    _signingOut = null;
    _signingOutScope = null;
    if (!_disposed) _phase.value = AppPhase.login;
    if (revokeFailure != null) {
      Error.throwWithStackTrace(revokeFailure.$1, revokeFailure.$2);
    }
  }

  Future<void> _revoke(
    AuthenticatedSession scope,
    bool clearAccount,
    Future<void> Function()? clearPreferences,
  ) async {
    SharedAccountBinding? binding;
    var pendingPreferences = clearAccount ? clearPreferences : null;
    try {
      await _lifecycle(scope.client).logoutAccount(
        account: scope.account,
        snapshot: scope.sharedSnapshot,
        clearAccount: clearAccount,
        drain: scope.drain,
        deactivateAgenda: () =>
            scope.deactivateAgendaForLogout(scope.account.id),
        beforeClear: scope.closeLocalAiHandles,
        onMaterialClearFailure: pendingPreferences == null
            ? null
            : () async {
                pendingPreferences = null;
                await scope.drain();
                await clearPreferences!();
              },
        logout: (revoked) async {
          binding = revoked;
          try {
            await scope.client.mail?.clearCredential();
          } on Object {
            // 邮箱内存清理失败不阻断学校账号注销。
          }
          await scope.client.logout();
        },
      );
    } on LocalAccountConflict {
      pendingPreferences = null;
      rethrow;
    } finally {
      final clear = pendingPreferences;
      if (clear != null) await _clearRevokedPreferences(binding, clear);
    }
  }

  Future<void> _clearRevokedPreferences(
    SharedAccountBinding? revoked,
    Future<void> Function() clear,
  ) async {
    if (revoked == null) {
      if (_localAccountStore is AccountStateStore) {
        throw const LocalAccountConflict();
      }
      return clear();
    }
    final accounts = revoked.accounts;
    Future<void> clearCurrent() async {
      final current = await accounts.capture();
      if (current?.state.owner != null ||
          current?.state.revision != revoked.generation + 1) {
        throw const LocalAccountConflict();
      }
      await clear();
    }

    if (accounts is LocalAccountStateStore) {
      await accounts.materials.coordinate(clearCurrent);
    } else {
      await clearCurrent();
    }
  }

  Future<void> _handleBridgeEvent(
    AuthenticatedSession scope,
    AppBridgeEvent event,
  ) async {
    if (_disposed || !scope.isActive) {
      return;
    }
    switch (event) {
      case ResourceNeedsRefreshEvent():
        if (event.resource == 'evaluation') {
          scope.markMutationCommitted(FeatureId.evaluation);
        }
        await store.reconcileAfterWrite(
          event.resource,
          mutationSeq: event.mutationSeq,
        );
      case ResourceUpdatedEvent():
        await store.onResourceUpdated(
          event.resource,
          mutationSeq: event.mutationSeq,
          batchFinal: event.batchFinal,
          scopeKey: event.scopeKey,
        );
      case ScheduleImportProgressEvent():
        scope.scheduleImportProgress.value = ScheduleImportProgress(
          term: event.term,
          completedWeeks: event.completedWeeks,
          totalWeeks: event.totalWeeks,
          finished: false,
          route: null,
        );
      case EvaluationSubmitProgressEvent():
        scope.evaluationSubmitProgress.value = EvaluationSubmitProgress(
          completed: event.completed,
          total: event.total,
          currentCourse: event.currentCourse,
        );
      case RequestL0bCredentialEvent():
        await _handleL0bCredentialRequest(scope, event.requestId);
      case AuthNeedsInteractionEvent():
        final isNew = _needsInteraction.value == null;
        if (!isNew && _needsInteractionRawReason == event.reason) return;
        if (isNew) telemetry?.expired();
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
              localReason: event.reason,
            )
            .issueId;
        _needsInteractionRawReason = event.reason;
        _needsInteraction.value = formatAuthInteractionReason(event.reason);
      case SessionChangedEvent():
        if (event.authenticated) {
          final hadInteraction = _needsInteraction.value != null;
          _clearNeedsInteraction();
          if (hadInteraction) {
            unawaited(store.revalidateStaleVisible(supersedeInFlight: true));
          }
        }
      case AccountInvalidatedEvent():
        await _handleAccountInvalidated(scope, event.reason);
    }
  }

  Future<void> _handleL0bCredentialRequest(
    AuthenticatedSession scope,
    String requestId,
  ) => replyL0bCredentialRequest(
    scope: scope,
    accounts: _localAccountStore,
    vault: _credentialVault,
    requestId: requestId,
    isCurrent: () => !_disposed && scope.isActive,
  );

  Future<void> _handleAccountInvalidated(
    AuthenticatedSession scope,
    String reason, {
    bool forceClose = false,
  }) async {
    if (_disposed || !scope.isActive) {
      return;
    }
    if (scope.reauthenticatingInPlace) {
      scope.deferredInvalidationReason ??= reason;
      return;
    }
    if (!forceClose &&
        reason == 'account_superseded' &&
        scope.sharedSnapshot != null &&
        _localAccountStore is AccountStateStore &&
        await _localAccountStore.validate(
          scope.sharedSnapshot!,
          requireRestore: false,
        )) {
      return;
    }
    if (_disposed || !scope.isActive) {
      return;
    }
    await _closeSession(scope, null, reason: reason);
  }

  void _listenNetwork() {
    _networkSubscription ??= _networkChanges?.listen(
      onNetworkChanged,
      onError: (Object _) {},
    );
  }

  static bool _isTransientInteractionReason(String? reason) => const {
    'l0b_timeout',
    'l0b_keystore_unavailable',
    'l0b_login_failed',
  }.contains(reason);

  void _clearNeedsInteraction() {
    _auth.recoveryOrigin = null;
    _needsInteractionRawReason = null;
    _needsInteraction.value = null;
  }

  /// 同步离线标记而不触发 Core 重置或额外重验（用于延迟冷启动前对齐网络基线）。
  void syncOfflineState({required bool online}) {
    if (_disposed) return;
    _offline.value = !online;
  }

  /// 断网 0ms 立即收敛至离线提示；恢复联网仅通知 Core 重置连接池并按 SWR 重验可见过期槽位。
  void onNetworkChanged(bool online) {
    if (_disposed) return;
    _offline.value = !online;
    if (!online) return;
    final scope = _activeScope;
    if (scope == null || !scope.isActive || _phase.value != AppPhase.home) {
      return;
    }
    if (_isTransientInteractionReason(_needsInteractionRawReason)) {
      _clearNeedsInteraction();
    }
    scope.client.onNetworkChanged(online: true);
    unawaited(store.revalidateStaleVisible(supersedeInFlight: true));
    unawaited(scope.cloudSync?.onNetworkRestored() ?? Future<void>.value());
  }

  /// 前台恢复：先通知 Core 重建连接池/路由并同步开启可见超期槽位重验，再切换在线态，
  /// 避免 `_offline` 同步通知早于 Core 恢复与槽位进入 busy 态。
  Future<void> onForegroundResumed({
    Duration backgroundDuration = Duration.zero,
    bool? online,
    bool networkChanged = false,
  }) async {
    if (_disposed) return;
    if (online == false) {
      _offline.value = true;
      return;
    }
    final scope = _activeScope;
    if (scope == null || !scope.isActive || _phase.value != AppPhase.home) {
      if (online == true) {
        _offline.value = false;
      }
      return;
    }
    if (online == null && _offline.value) return;
    final reset =
        networkChanged || backgroundDuration >= const Duration(seconds: 10);
    if (reset && _isTransientInteractionReason(_needsInteractionRawReason)) {
      _clearNeedsInteraction();
    }
    scope.client.onForegroundResumed(
      backgroundDuration: backgroundDuration,
      networkChanged: networkChanged,
    );
    final revalidation = store.revalidateStaleVisible(supersedeInFlight: reset);
    if (online == true) {
      _offline.value = false;
    }
    unawaited(scope.cloudSync?.onAppResumed() ?? Future<void>.value());
    await revalidation;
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
    if (identical(activeClient, client) && _activeScope?.isActive == true) {
      if (_isTransientInteractionReason(_needsInteractionRawReason)) {
        _clearNeedsInteraction();
      }
      await store.revalidateStaleVisible(supersedeInFlight: true);
    }
  }

  Future<void> setCampusPreference(CampusPreference preference) async {
    final scope = _activeScope;
    if (_disposed || scope == null || !scope.isActive) return;
    final value = await scope.client.setCampusPreference(preference);
    if (_disposed || !scope.isActive) return;
    store.setAccountScope(value);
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
          !_disposed && identical(_activeScope, scope) && scope.isActive,
    );
  }

  Future<bool> recoverAuthForAgendaSync() async {
    final scope = _activeScope;
    if (_disposed || scope == null || !scope.isActive) return false;
    final bhpan = scope.client.bhpan;
    if (bhpan == null) return false;
    try {
      await bhpan.recoverAuth();
      return !_disposed && scope.isActive;
    } on Object {
      return false;
    }
  }

  BridgeSessionClient? get diagnosticsClient =>
      activeClient ?? _auth.failedClient;

  Future<String> exportRawDiagnostics() async {
    final client = diagnosticsClient;
    if (client == null) return '{"enabled":false,"records":[]}';
    return client.exportRawDiagnostics();
  }

  bool rawDiagnosticsEnabled() =>
      diagnosticsClient?.rawDiagnosticsEnabled() ?? false;

  void setRawDiagnosticsEnabled(bool enabled) {
    diagnosticsClient?.setRawDiagnosticsEnabled(enabled);
  }

  BridgeSessionClient _requireActiveClient() => _requireActiveScope().client;

  AuthenticatedSession _requireActiveScope() {
    final scope = _activeScope;
    if (_disposed || scope == null || !scope.isActive) {
      throw const BackendException(
        UbaaErrorCode.authenticationRequired,
        clientDisposed: true,
      );
    }
    return scope;
  }

  Future<void> _teardownActiveScope() async {
    final scope = _activeScope;
    if (scope == null) return;
    scope.stop();
    _setActiveScope(null);
    _appService?.setAccount();
    diagnostics.bindAccount(null);
    _auth.recoveryOrigin = null;
    _needsInteractionRawReason = null;
    await scope.dispose();
  }

  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    diagnostics.sessionSnapshot = null;
    _auth.invalidateAttempt();
    final exit = _signingOut;
    return exit == null ? _release() : exit.whenComplete(_release);
  }

  Future<void> _release() async {
    final netSub = _networkSubscription;
    _networkSubscription = null;
    await Future.wait([
      if (netSub != null) netSub.cancel(),
      _teardownActiveScope(),
    ]);
    await _auth.releaseCandidate();
    _auth.dispose();
    _phase.dispose();
    _user.dispose();
    _offline.dispose();
    _needsInteraction.dispose();
    _error.dispose();
    _accountScope.dispose();
    _assistant.dispose();
    _assistantExplicitlyDisabled.dispose();
  }
}
