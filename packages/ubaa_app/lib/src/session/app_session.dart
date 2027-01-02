import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:clock/clock.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as path;
import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/shared_accounts.dart';
import 'package:ubaa_app/platform.dart'
    show
        LocalDiagnostics,
        DiagnosticOperation,
        DiagnosticInitializationStage,
        mailTemporaryDirectory;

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
    this.cleanupNotifications,
    this.reconcileStaleNotifications,
    this.temporaryDirectory,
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
       accounts = localAccountStore ?? LocalAccountStore.ephemeral(),
       _networkChanges = networkChanges,
       _appService = appService,
       _dynamicEvictionDuration = dynamicEvictionDuration,
       _now = now ?? clock.now,
       _createAssistant = createAssistant,
       diagnostics =
           diagnostics ?? telemetry?.diagnostics ?? LocalDiagnostics() {
    accounts.onRevokeSso ??= _onRevokeSso;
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
  String get configDir => _configDir;
  final BridgeAdapter _bridge;
  final LocalAccountStore accounts;
  final Directory? temporaryDirectory;
  final Future<void> Function(String accountId)? cleanupNotifications;
  final Future<void> Function()? reconcileStaleNotifications;
  Future<void> Function(bool clearData, {String? accountId})?
  clearPlatformState;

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

    localAccountStore: accounts,
    appService: _appService,
    revalidateStaleVisible: () => store.revalidateStaleVisible(),
    onDeferredInvalidation: (scope, reason) =>
        _handleAccountInvalidated(scope, reason, forceClose: true),
    onPreviousAccountReplaced: _revokeReplacedAccountNotifications,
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
  Future<void>? _startupMailCleanup;

  Future<void> _clearMailTemp() async {
    if (temporaryDirectory == null && _bridge is! LiveBridgeAdapter) return;
    try {
      final dir = await mailTemporaryDirectory(root: temporaryDirectory);
      if (await dir.exists()) await dir.delete(recursive: true);
    } on Object catch (error, stack) {
      diagnostics.capture(
        DiagnosticOperation.initialization,
        error,
        stack,
        background: true,
      );
    }
  }

  /// 存储锁定或无账号时安全进入登录页。
  Future<void> bootstrap({
    bool triggerStartupRevalidation = true,
    bool restore = true,
  }) async {
    if (_disposed || _activeScope != null) return;
    _phase.value = AppPhase.checkingSession;
    await (_startupMailCleanup ??= _clearMailTemp());
    await diagnostics.flushed;
    if (_disposed) return;
    _error.value = null;
    _listenNetwork();

    LocalAccount? failedAccount;
    try {
      await accounts.load();
      if (_disposed) return;
      final account = accounts.activeAccount;
      if (restore && account != null && !accounts.ephemeral) {
        if (await _tryOpenSavedAccount(
          accounts,
          account,
          triggerStartupRevalidation: triggerStartupRevalidation,
        )) {
          return;
        }
        failedAccount = account;
      }
    } on Object catch (error, stack) {
      if (!_disposed) {
        diagnostics.capture(DiagnosticOperation.initialization, error, stack);
      }
      if (error is SecureMaterialException && error.isStorageUnavailable) {
        accounts.useMemory(error);
      }
    }
    if (failedAccount != null) {
      await _revokeReplacedAccountNotifications(failedAccount.id);
    }
    if (!restore || !accounts.ephemeral) {
      try {
        await reconcileStaleNotifications?.call();
      } on Object {
        // 冷启动清理失败不阻断进入登录页。
      }
    }
    await _auth.prepare();
    if (!_disposed) _phase.value = AppPhase.login;
  }

  Future<void> _onRevokeSso(String id) async {
    final scope = _activeScope;
    if (scope != null && scope.account.id == id && scope.onRevokeSso != null) {
      await scope.onRevokeSso!();
    } else {
      await _revokeReplacedAccountNotifications(id);
    }
  }

  Future<void> _revokeReplacedAccountNotifications(String accountId) async {
    if (accounts.ephemeral || accountId.isEmpty) return;
    try {
      await cleanupNotifications?.call(accountId);
    } on Object {
      // 尽力撤销旧账号原生后台授权与通知。
    }
    try {
      await _bridge.revokeNotificationStorage(
        configDir: _configDir,
        accountId: accountId,
      );
    } on Object {
      // 尽力清理旧账号独立通知存储。
    }
    try {
      await accounts.clearNotificationKey(accountId);
    } on Object {
      // 尽力清理旧账号通知数据库密钥。
    }
  }

  Future<bool> _tryOpenSavedAccount(
    LocalAccountStore accounts,
    LocalAccount account, {
    required bool triggerStartupRevalidation,
  }) async {
    Uint8List? accountKey;
    try {
      accountKey = await accounts.accountKey(account.id);
      if (_disposed) return false;
      final result = _bridge.openAccount(
        configDir: _configDir,
        appService: _appService,
        accountId: account.id,
        expectedIdentity: account.username,
        accountKey: accountKey,
      );
      try {
        result.client.bindAccountGeneration(
          generation: accounts.sessionEpoch,
          retainSession: true,
          expectedUsername: account.username,
        );
        _appService?.setAccount(username: account.username);
        if (_disposed) {
          await result.client.dispose();
          return false;
        }
        await _activateOpenedScope(
          account: account,
          client: result.client,
          snapshot: result.snapshot,
          triggerStartupRevalidation: triggerStartupRevalidation,
        );
      } on Object {
        await result.client.dispose();
        rethrow;
      }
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
      if (error is SecureMaterialException && error.isStorageUnavailable) {
        accounts.useMemory(error);
      }
      return false;
    } finally {
      accountKey?.fillRange(0, accountKey.length, 0);
    }
  }

  Future<void> _activateOpenedScope({
    required LocalAccount account,
    required BridgeSessionClient client,
    required BootstrapData snapshot,
    required bool triggerStartupRevalidation,
    UserSummary? initialProfile,
  }) async {
    if (_disposed) {
      await client.dispose();
      return;
    }

    await diagnostics.flushed;
    if (_disposed) {
      await client.dispose();
      return;
    }
    try {
      await accounts.attach(
        account,
        initialPrefs: snapshot.initialPrefs,
        client: client is LiveBridgeSessionClient ? client.agentClient : null,
      );
    } on Object {
      accounts.detach();
      rethrow;
    }
    String? tag;
    if (!_disposed && !accounts.ephemeral) {
      try {
        tag = await accounts.ensureIssueScope(
          diagnostics.issueScopeTag(account.id),
        );
      } on Object {
        // 诊断标识暂不可用时保留本次会话的内存隔离。
      }
    }
    if (_disposed) {
      accounts.detach();
      await client.dispose();
      return;
    }
    diagnostics.bindAccount(account.id, persistedTag: tag);
    final resources =
        ResourceStore(
            telemetry: telemetry,
            client: client,
            accountId: account.id,
            diagnostics: diagnostics,
            dynamicEvictionDuration: _dynamicEvictionDuration,
            now: _now,
          )
          ..setYgdkReminderSettings(accounts.initialReminder())
          ..seedFromBootstrap(snapshot);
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
      dataId: account.id,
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
    late final AuthenticatedSession scope;
    scope = AuthenticatedSession(
      accounts: accounts,
      onAssistantChanged: _publishAssistant,
      clearMailTemp: _clearMailTemp,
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
    if (snapshot.initialPrefs['campus_preference'] case final String campus) {
      final preference = CampusPreference.values
          .where((p) => jsonEncode(p.wireName) == campus)
          .firstOrNull;
      if (scope.isActive &&
          preference != null &&
          _accountScope.value.campusPreference != preference) {
        await setCampusPreference(preference);
      }
    }
    if (_disposed || !scope.isActive) return;
    await resources.hydrateHomeLocalCache();
    if (_disposed || !scope.isActive) return;
    unawaited(_startCloudSync(scope));
    _phase.value = AppPhase.home;
    await Future.wait([
      scope.restoreAssistant(),
      scope.restoreMailCredential(),
    ]);
    if (triggerStartupRevalidation && scope.isActive) {
      unawaited(resources.revalidateHomeOnStartup());
    }
  }

  Future<void> _startCloudSync(AuthenticatedSession scope) async {
    final sync = scope.cloudSync;
    if (sync == null || _disposed || !scope.isActive) return;
    try {
      await sync.openAccount(scope.account.id);
      if (_disposed || !scope.isActive || !sync.isOpened) return;
      accounts.notifySecretChanged = sync.notifySecretChanged;
      accounts.onValueChanged = (domain) {
        if (domain == ValueDomain.preferences) {
          sync.preferenceChanged(SyncDomain.preferences);
        }
        if (domain == ValueDomain.privatePreferences) {
          sync.preferenceChanged(SyncDomain.privatePreferences);
        }
      };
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
    dataId: dataId ?? localAccountId,
    base: base,
    override: override,
    identity: identity,
  );

  Future<BridgeSessionClient> _openBridgeClient() => accounts.ephemeral
      ? _bridge.openEphemeral(configDir: _configDir, appService: _appService)
      : _bridge.open(configDir: _configDir, appService: _appService);

  Future<void> login(
    LoginInput input, {
    bool triggerStartupRevalidation = true,
  }) => _auth.login(
    input,
    triggerStartupRevalidation: triggerStartupRevalidation,
  );

  void setLoginCaptchaAnswer(ConnectionMode route, String answer) =>
      _auth.setLoginCaptchaAnswer(route, answer);

  Future<void> refreshLoginCaptcha(ConnectionMode route) =>
      _auth.refreshLoginCaptcha(route);

  void cancelLoginCaptcha() => _auth.cancelLoginCaptcha();

  Future<void> submitLoginCaptcha() => _auth.submitLoginCaptcha();

  /// Android 用户确认丢弃不可解密材料后，清理本机残留、重置存储并立即恢复持久登录能力。
  Future<void> resetConfirmedAndroidStorage() async {
    if (_disposed || _activeScope != null) return;
    if (accounts.resetAndroid == null) return;
    cancelLoginCaptcha();
    await reconcileStaleNotifications?.call();
    await accounts.resetConfirmedAndroid(
      cleanup: () async {
        if (_configDir.isNotEmpty && path.isAbsolute(_configDir)) {
          try {
            final accountsDir = Directory(path.join(_configDir, 'accounts'));
            if (accountsDir.existsSync()) {
              await accountsDir.delete(recursive: true);
            }
          } on FileSystemException {
            // 忽略单个本机账户目录清理失败。
          }
        }
        await _clearMailTemp();
        if (clearPlatformState case final clear?) {
          try {
            await clear(true);
          } on Object {
            // 忽略平台辅助状态清理失败。
          }
        }
      },
    );
    await _auth.releaseCandidate();
    if (!_disposed) {
      await _auth.prepare();
    }
  }

  Future<void>? _signingOut;
  AuthenticatedSession? _signingOutScope;

  Future<void> logout({bool clearAccount = false}) {
    final scope = _activeScope;
    if (_disposed || scope == null || !scope.isActive) {
      if (clearAccount) throw const LocalAccountConflict();
      return _signingOut ?? Future.value();
    }
    return logoutOwner(scope, clearAccount: clearAccount);
  }

  /// 按归属作用域幂等退出：失效或已被新账号替换的旧 owner 绝不误退新会话，也不抛未捕获异常。
  Future<void> logoutOwner(
    AuthenticatedSession owner, {
    bool clearAccount = false,
  }) {
    if (_disposed) {
      if (clearAccount) throw const LocalAccountConflict();
      return Future.value();
    }
    if (identical(_activeScope, owner) && owner.isActive) {
      return beforeLogoutOrClear(owner.account.id, clearData: clearAccount);
    }
    if (clearAccount) throw const LocalAccountConflict();
    if (_signingOut != null && identical(_signingOutScope, owner)) {
      return _signingOut!;
    }
    return Future.value();
  }

  Future<void> _closeSession(
    AuthenticatedSession scope,
    Future<void> Function() revoke, {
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
    Future<void> Function() revoke,
    String? reason,
  ) async {
    (Object, StackTrace)? revokeFailure;
    try {
      await revoke();
    } on Object catch (error, stack) {
      revokeFailure = (error, stack);
    }
    if (!scope.isDisposed) {
      await _disposeAccount(scope);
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

  Future<void> beforeLogoutOrClear(
    String accountId, {
    required bool clearData,
  }) {
    final scope = _activeScope;
    if (scope != null) {
      if (scope.account.id != accountId) throw const LocalAccountConflict();
      if (!scope.isActive || scope.sessionEpoch != accounts.sessionEpoch) {
        throw const LocalAccountConflict();
      }
      return _closeSession(
        scope,
        () => _cleanup(accountId, clearData: clearData, scope: scope),
      );
    }
    if (clearData) {
      final target = accounts.savedAccounts
          .where((a) => a.id == accountId)
          .firstOrNull;
      if (target != null) {
        _auth.cancelAttemptForUsername(target.username);
      }
    }
    return _cleanup(accountId, clearData: clearData);
  }

  Future<void> _disposeAccount(AuthenticatedSession scope) async {
    try {
      await scope.dispose();
    } on Object catch (error, stack) {
      diagnostics.capture(
        DiagnosticOperation.logout,
        error,
        stack,
        background: true,
      );
    }
  }

  Future<void> _cleanup(
    String id, {
    required bool clearData,
    AuthenticatedSession? scope,
  }) async {
    if (accounts.activeAccountId != id &&
        !accounts.savedAccounts.any((a) => a.id == id)) {
      throw const LocalAccountConflict();
    }
    (Object, StackTrace)? failure;
    Future<void> attempt(Future<void> Function() action) async {
      try {
        await action();
      } on Object catch (error, stack) {
        failure ??= (error, stack);
      }
    }

    if (accounts.activeAccountId == id) await attempt(accounts.signOut);
    if (!accounts.ephemeral && cleanupNotifications != null) {
      await attempt(() => cleanupNotifications!(id));
    }
    if (scope != null) {
      await attempt(scope.drain);
      await attempt(() => scope.deactivateAgendaForLogout(id));
      await attempt(scope.client.logout);
      await attempt(scope.closeLocalAiHandles);
      await _disposeAccount(scope);
    }
    if (clearPlatformState != null) {
      await attempt(() => clearPlatformState!(clearData, accountId: id));
    }
    await _clearMailTemp();
    if (!accounts.ephemeral) {
      await attempt(
        () => _bridge.revokeNotificationStorage(
          configDir: _configDir,
          accountId: id,
        ),
      );
      if (clearData) {
        await attempt(() => accounts.removeAccount(id));
        await attempt(
          () => _bridge.clearAccountData(configDir: _configDir, accountId: id),
        );
      } else if (_bridge is LiveBridgeAdapter) {
        await attempt(
          () => BridgeAiHistory.closeAccount(
            configDir: _configDir,
            accountId: id,
          ),
        );
      }
    }
    if (failure case (final error, final stack)) {
      Error.throwWithStackTrace(error, stack);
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
        if (event.reason == 'l0b_invalid_credentials') {
          final revision = scope.authGeneration;
          await scope.rejectPassword();
          if (!scope.isActive || revision != scope.authGeneration) return;
        }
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
    accounts: accounts,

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
      if (reason != 'account_superseded') {
        scope.deferredInvalidationReason ??= reason;
      }
      return;
    }
    if (!forceClose &&
        reason == 'account_superseded' &&
        accounts.activeAccountId == scope.account.id &&
        accounts.sessionEpoch == scope.sessionEpoch) {
      return;
    }
    await _closeSession(scope, () async {
      if (scope.sessionEpoch == accounts.sessionEpoch) {
        await _cleanup(scope.account.id, clearData: false, scope: scope);
      }
    }, reason: reason);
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
    scope.markBackgroundGrantDirty();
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
      accounts: accounts,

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
    if (!_disposed) {
      await _cleanup(scope.account.id, clearData: false, scope: scope);
    } else {
      accounts.detach();
    }
    _setActiveScope(null);
    _appService?.setAccount();
    diagnostics.bindAccount(null);
    _auth.recoveryOrigin = null;
    _needsInteractionRawReason = null;
    if (!scope.isDisposed) await scope.dispose();
  }

  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    if (accounts.onRevokeSso == _onRevokeSso) accounts.onRevokeSso = null;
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
