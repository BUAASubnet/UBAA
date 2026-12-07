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
import '../write/cgyy_validation.dart';
import '../write/ygdk_validation.dart';
import 'account_scope_state.dart';
import 'app_session_helpers.dart';

/// 应用顶层会话协调器：持有最小核心信号量与唯一 [ResourceStore]。
final class AppSession {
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
    _store.onLoadCourseHub = ({required forceRefresh}) =>
        _store.ensureCourseHubLoaded(forceRefresh: forceRefresh);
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

  ValueListenable<AppPhase> get phase => _phase;
  ValueListenable<UserSummary?> get user => _user;
  ValueListenable<bool> get offline => _offline;
  ValueListenable<String?> get needsInteraction => _needsInteraction;
  ValueListenable<UiError?> get error => _error;
  ValueListenable<AccountScope> get accountScope => _accountScope;
  ResourceStore get store => _store;

  AccountSessionScope? _activeScope;
  BridgeSessionClient? _unauthenticatedClient;
  StreamSubscription<bool>? _networkSubscription;
  int _accountGeneration = 0;
  bool _disposed = false;
  bool _autoLoginEnabled = true;

  bool get isDisposed => _disposed;
  int get accountGeneration => _accountGeneration;
  String? get localAccountId => _activeScope?.account.id;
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
      final sharedSnapshot = await bindSessionSharedAccountAndIbuaa(
        client: result.client,
        store: accounts,
        account: account,
        cacheKey: cacheKey,
        appService: _appService,
      );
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
    unawaited(refreshAccountScope());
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
      _accountScope.value = value;
      _store.setAccountScope(value);
    } on Object {
      // 账户范围获取失败时保留现有状态。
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

    try {
      await _teardownActiveScope();
      final client =
          _unauthenticatedClient ??
          await _bridge.open(configDir: _configDir, appService: _appService);
      _unauthenticatedClient = null;

      final BridgeLoginOutcome outcome;
      try {
        outcome = await client.login(input.username, input.password);
      } on Object {
        if (!_disposed) _unauthenticatedClient = client;
        rethrow;
      }
      if (_disposed) {
        await client.dispose();
        return;
      }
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
      final username = mappedProfile?.username ?? input.username.trim();
      await persistLoginCredentials(
        vault: _credentialVault,
        input: input,
        username: username,
      );

      final (account, cacheKey) = await retainLoginAccount(
        store: _localAccountStore,
        username: username,
      );

      try {
        final snapshot = await client.activateAccount(
          accountId: account.id,
          expectedIdentity: account.username,
          cacheKey: cacheKey,
        );
        if (_disposed) {
          await client.dispose();
          return;
        }
        final sharedSnapshot = await bindSessionSharedAccountAndIbuaa(
          client: client,
          store: _localAccountStore,
          account: account,
          cacheKey: cacheKey,
          appService: _appService,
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
          sharedSnapshot: sharedSnapshot,
        );
      } finally {
        cacheKey.fillRange(0, cacheKey.length, 0);
      }
    } on Object catch (error) {
      if (!_disposed && _phase.value == AppPhase.loggingIn) {
        _error.value = UbaaErrorMapper.fromObject(error);
        _phase.value = AppPhase.login;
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

    if (scope != null) {
      await scope.dispose(
        disposeClient: true,
        beforeDisposeClient: () => revokeAndLogoutSharedAccount(
          client: scope.client,
          store: _localAccountStore,
          snapshot: scope.sharedSnapshot,
          appService: _appService,
        ),
      );
    } else {
      _appService?.clearAccount();
      _store.resetAll();
      _store.attachClient(null);
    }

    if (clearAccount) {
      if (_localAccountStore != null && scope != null) {
        try {
          await _localAccountStore.removeAccount(scope.account.id);
        } on Object {}
      }
      if (_credentialVault != null && scope != null) {
        try {
          await _credentialVault.clear();
        } on Object {}
      }
    } else if (_localAccountStore != null && scope != null) {
      try {
        await _localAccountStore.signOut();
      } on Object {}
    }

    _user.value = null;
    _needsInteraction.value = null;
    _error.value = null;
    _accountScope.value = AccountScope.initial;
    await _openLoginClient();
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
      case ResourceUpdatedEvent():
        await _store.onResourceUpdated(
          event.resource,
          mutationSeq: event.mutationSeq,
          batchFinal: event.batchFinal,
        );
      case RequestL0bCredentialEvent():
        await _handleL0bCredentialRequest(scope, event.requestId);
      case AuthNeedsInteractionEvent():
        _needsInteraction.value =
            (event.reason == null || event.reason!.trim().isEmpty)
            ? '需要重新验证账号'
            : event.reason;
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

  /// 主页在位重认证：失败不退出主页，成功清除交互提示并刷新可见超期槽位。
  Future<void> reauthenticateInPlace(LoginInput input) async {
    final client = _requireActiveClient();
    final outcome = await client.login(input.username, input.password);
    if (_disposed) return;
    if (outcome.readiness == BridgeLoginReadiness.noneReady) {
      final err = outcome.routes
          .map((r) => r.error)
          .whereType<BridgeSafeError>()
          .firstOrNull;
      throw BackendException(
        err == null
            ? UbaaErrorCode.authenticationRequired
            : bridgeErrorCode(err.code),
      );
    }
    _autoLoginEnabled = input.autoLogin;
    await persistLoginCredentials(
      vault: _credentialVault,
      input: input,
      username: outcome.profile?.username ?? input.username.trim(),
    );
    if (_disposed) return;
    _needsInteraction.value = null;
    _error.value = null;
    unawaited(_store.revalidateStaleVisible());
  }

  Future<String> exportRawDiagnostics() async {
    final client = activeClient;
    if (client == null) return '{"enabled":false,"records":[]}';
    return client.exportRawDiagnostics();
  }

  // 直接领域写方法（无两阶段 WriteIntent / OutcomeUnknown）

  Future<ActionResult> bykcSelectCourse(BykcSelectAction action) async {
    final client = _requireActiveClient();
    final res = await client.bykcSelectCourse(action.courseId);
    if (res.success) {
      unawaited(
        _store.refreshCoreSlot(CoreSlotId.bykcChosen, userInitiated: false),
      );
    }
    return res;
  }

  Future<ActionResult> bykcDeselectCourse(BykcDeselectAction action) async {
    final client = _requireActiveClient();
    final res = await client.bykcDeselectCourse(action.courseId);
    if (res.success) {
      unawaited(
        _store.refreshCoreSlot(CoreSlotId.bykcChosen, userInitiated: false),
      );
    }
    return res;
  }

  Future<ActionResult> bykcSignCourse(
    BykcSignAction action, {
    double? lat,
    double? lng,
  }) async {
    final client = _requireActiveClient();
    final res = await client.bykcSignCourse(
      courseId: action.courseId,
      kind: action.kind,
      lat: lat,
      lng: lng,
    );
    if (res.success) {
      unawaited(
        _store.refreshCoreSlot(CoreSlotId.bykcChosen, userInitiated: false),
      );
    }
    return res;
  }

  ScannedSigninQr parseSigninScanQr(String raw) =>
      _requireActiveClient().parseSigninScanQr(raw);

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

  Future<ActionResult> libbookReserve(LibbookReserveAction action) async {
    final res = await _requireActiveClient().libbookReserve(action);
    if (res.success) {
      _store.invalidateDynamicMatching('libbook');
    }
    return res;
  }

  Future<ActionResult> libbookCancelBooking(LibbookCancelAction action) async {
    final res = await _requireActiveClient().libbookCancelBooking(action);
    if (res.success) {
      _store.invalidateDynamicMatching('libbook');
    }
    return res;
  }

  Future<ActionResult> libraryLoanRenew(String loanId) async {
    final res = await _requireActiveClient().libraryLoanRenew(loanId);
    if (res.success) {
      unawaited(
        _store.refreshCoreSlot(CoreSlotId.campusMetrics, userInitiated: false),
      );
      _store.invalidateDynamicMatching('library_loans');
    }
    return res;
  }

  Future<String> fetchSigninQr(String courseId, Duration offset) =>
      _requireActiveClient().signinQr(
        courseId,
        offsetMs: offset.inMilliseconds,
      );

  Future<bool> checkSigninSigned(String courseId) async {
    await _store.refreshCoreSlot(
      CoreSlotId.signinToday,
      userInitiated: true,
      forceRefresh: true,
    );
    final slot = _store.signinToday.value;
    if (slot.issue != null) throw slot.issue!;
    final details = slot.data?.details ?? const <FeatureDetail>[];
    for (final detail in details) {
      final p = detail.presentation;
      if (p is SigninPresentation && p.courseId == courseId) {
        return p.signStatus == 1;
      }
    }
    return false;
  }

  Future<FeatureResult> fetchCgyyPurposes({bool forceRefresh = false}) =>
      _requireActiveClient().cgyyPurposeTypes(forceRefresh: forceRefresh);

  Future<CgyyLockDisplaySession> openCgyyLockDisplay() =>
      _requireActiveClient().openCgyyLockDisplay();

  Future<void> importScheduleTerm(String termCode) async {
    final client = _requireActiveClient();
    client.setImportedScheduleTerm(termCode);
    try {
      await _store.refreshCoreSlot(
        CoreSlotId.importedSchedule,
        userInitiated: true,
        forceRefresh: true,
      );
      final slot = _store.importedSchedule.value;
      if (slot.issue != null) throw slot.issue!;
    } finally {
      client.setImportedScheduleTerm(null);
    }
  }

  Future<ActionResult> ygdkSubmit(YgdkSubmitInput input) async {
    final res = await _requireActiveClient().ygdkSubmit(
      validateYgdkSubmitInput(input),
    );
    if (res.success) {
      unawaited(_store.refreshCoreSlot(CoreSlotId.ygdk, userInitiated: false));
      _store.invalidateDynamicMatching('ygdk');
    }
    return res;
  }

  Future<ActionResult> cgyySubmitReservation(CgyySubmitInput input) async {
    final res = await _requireActiveClient().cgyySubmitReservation(
      validateCgyySubmitInput(input),
    );
    if (res.success) {
      unawaited(
        _store.refreshCoreSlot(CoreSlotId.cgyyOrders, userInitiated: false),
      );
      _store.invalidateDynamicMatching('cgyy');
    }
    return res;
  }

  Future<ActionResult> cgyyCancelOrder(CgyyCancelAction action) async {
    if (!action.hasCanonicalTarget) {
      throw const BackendException(UbaaErrorCode.invalidInput);
    }
    final res = await _requireActiveClient().cgyyCancelOrder(
      action.targetOrderId!,
    );
    if (res.success) {
      unawaited(
        _store.refreshCoreSlot(CoreSlotId.cgyyOrders, userInitiated: false),
      );
      _store.invalidateDynamicMatching('cgyy');
    }
    return res;
  }

  Future<HangzhouCgyyCaptcha> hangzhouCgyyCaptcha() =>
      _requireActiveClient().hangzhouCgyyCaptcha();

  Future<ActionResult> hangzhouCgyySubmitReservation(
    HangzhouCgyySubmitInput input,
  ) async {
    final res = await _requireActiveClient().hangzhouCgyySubmitReservation(
      validateHangzhouCgyySubmitInput(input),
    );
    if (res.success) _store.invalidateDynamicMatching('hangzhou_cgyy');
    return res;
  }

  Future<ActionResult> hangzhouCgyyCancelOrder(
    HangzhouCgyyCancelAction action, {
    required String reason,
  }) async {
    if (!action.isUsable) {
      throw const BackendException(UbaaErrorCode.invalidInput);
    }
    final res = await _requireActiveClient().hangzhouCgyyCancelOrder(
      orderId: action.orderId,
      reason: validateHangzhouCgyyCancelReason(reason),
    );
    if (res.success) _store.invalidateDynamicMatching('hangzhou_cgyy');
    return res;
  }

  Future<ActionResult> evaluationSubmitCourses(
    List<EvaluationSubmitTarget> targets,
  ) async {
    final res = await _requireActiveClient().evaluationSubmitCourses(targets);
    if (res.success) {
      unawaited(
        _store.refreshCoreSlot(CoreSlotId.evaluation, userInitiated: false),
      );
    }
    return res;
  }

  Future<ActionResult> spocSubmitAssignment({
    required SpocSubmitAction action,
    required String path,
    required String name,
  }) async {
    final res = await _requireActiveClient().spocSubmitAssignment(
      action: action,
      path: path,
      name: name,
    );
    if (res.success) {
      unawaited(
        _store.refreshCoreSlot(
          CoreSlotId.spocAssignments,
          userInitiated: false,
        ),
      );
      _store.invalidateDynamicMatching('spoc');
    }
    return res;
  }

  Future<void> ihomeSetReaction({
    required int id,
    required IhomeReaction reaction,
    required bool enabled,
  }) => _requireActiveClient().ihomeSetReaction(
    id: id,
    reaction: reaction,
    enabled: enabled,
  );

  Future<List<UiError?>> cloudPrintUpload({
    required List<PrintSource> files,
    required PrintOptions options,
  }) => _requireActiveClient().cloudPrintUpload(files: files, options: options);

  Future<List<UiError?>> cloudPrintDelete({
    required bool scans,
    required List<String> ids,
  }) => _requireActiveClient().cloudPrintDelete(scans: scans, ids: ids);

  Future<ActionResult> bhpanWrite(BhpanMutation request) =>
      _requireActiveClient().bhpanWrite(request);

  Future<ActionResult> bhpanUpload({
    required String parent,
    required String path,
    required String name,
  }) => _requireActiveClient().bhpanUpload(
    parent: parent,
    path: path,
    name: name,
  );

  Future<void> setCourseHubLink({
    required String term,
    required String courseId,
    required bool linked,
  }) async {
    if ((_store.activeTermCode ?? '').trim() == term.trim()) {
      await _store.setCourseHubJudgeLink('', courseId, linked);
      return;
    }
    await _requireActiveClient().setCourseHubLink(
      term: term,
      courseId: courseId,
      linked: linked,
    );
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
    _store.dispose();
    _phase.dispose();
    _user.dispose();
    _offline.dispose();
    _needsInteraction.dispose();
    _error.dispose();
    _accountScope.dispose();
  }
}
