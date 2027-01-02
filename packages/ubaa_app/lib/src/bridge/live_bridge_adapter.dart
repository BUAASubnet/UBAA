import 'package:ubaa_bindings/ubaa_bindings.dart'
    as rust
    show clearAccountData, revokeNotificationStorage;
import 'dart:async';
import 'dart:typed_data';
import 'package:flutter/foundation.dart' show debugPrint;

import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_app/domain.dart';

import '../store/resource_keys.dart';
import 'agenda/live_agenda_backend.dart';
import 'agenda/school.dart' show toAgendaQuery;
import 'bridge_adapter.dart';
import 'cloud_sync/live_cloud_sync_backend.dart';
import 'features/bhpan_cloud_print.dart';
import 'features/campus_ihome_finance.dart';
import 'features/cgyy/lock_display.dart';
import 'features/mail.dart';
import 'features/repair.dart';
import 'features/spoc/classroom.dart';
import 'features/spoc/files.dart';
import 'home/agenda_projection.dart';
import 'live_bridge_dynamic_local.dart';
import 'live_bridge_dynamic_reads.dart';
import 'live_bridge_interactive_login.dart';
import 'live_bridge_mappers.dart';
import 'live_bridge_reads.dart';
import 'live_bridge_writes.dart';
import 'support/mapping.dart';

part 'live_bridge_business.dart';

/// 生产环境 FRB `BridgeClient` 适配器。
final class LiveBridgeAdapter implements BridgeAdapter {
  const LiveBridgeAdapter({this.configDirOverride, this.appServiceOverride});

  /// 测试/仿真环境可选覆盖配置目录（生产默认使用平台配置目录）。
  final String? configDirOverride;

  /// 测试/仿真环境可选注入已打开的原生 `BridgeAppService`。
  final BridgeAppService? appServiceOverride;

  @override
  Future<BridgeSessionClient> openEphemeral({
    required String configDir,
    BridgeAppService? appService,
  }) async {
    final client = BridgeClient.openEphemeral(
      configDir: configDirOverride ?? configDir,
    );
    if (appService != null) client.attachAppService(appService: appService);
    return LiveBridgeSessionClient(
      client,
      configDir: configDirOverride ?? configDir,
    );
  }

  @override
  Future<void> clearAccountData({
    required String configDir,
    required String accountId,
  }) => rust.clearAccountData(
    configDir: configDirOverride ?? configDir,
    accountId: accountId,
  );

  @override
  Future<void> revokeNotificationStorage({
    required String configDir,
    required String accountId,
  }) => rust.revokeNotificationStorage(
    configDir: configDirOverride ?? configDir,
    accountId: accountId,
  );
  @override
  Future<BridgeSessionClient> open({
    required String configDir,
    BridgeAppService? appService,
  }) async {
    configDir = configDirOverride ?? configDir;
    appService = appServiceOverride ?? appService;
    try {
      final client = await BridgeClient.open(configDir: configDir);
      if (appService != null) {
        client.attachAppService(appService: appService);
      }
      return LiveBridgeSessionClient(client, configDir: configDir);
    } on Object catch (error, stack) {
      throwMappedBridgeError(error, stack);
    }
  }

  @override
  ({BridgeSessionClient client, BootstrapData snapshot}) openAccount({
    required String configDir,
    BridgeAppService? appService,
    required String accountId,
    required String expectedIdentity,
    required List<int> accountKey,
  }) {
    configDir = configDirOverride ?? configDir;
    appService = appServiceOverride ?? appService;
    final keyCopy = Uint8List.fromList(accountKey);
    try {
      final (client, snapshot) = BridgeClient.openAccount(
        configDir: configDir,
        accountId: accountId,
        expectedIdentity: expectedIdentity,
        accountKey: keyCopy,
      );
      if (appService != null) {
        client.attachAppService(appService: appService);
      }
      final sessionClient = LiveBridgeSessionClient(
        client,
        configDir: configDir,
        accountId: accountId,
      );
      return (
        client: sessionClient,
        snapshot: mapBootstrapSnapshot(snapshot, accountId: accountId),
      );
    } on Object catch (error, stack) {
      throwMappedBridgeError(error, stack);
    } finally {
      keyCopy.fillRange(0, keyCopy.length, 0);
    }
  }
}

abstract interface class AgentClientSource {
  BridgeClient get agentClient;
}

final class LiveBridgeSessionClient extends LiveBridgeWriteClient
    with LiveBridgeWrites
    implements
        BridgeSessionClient,
        InteractiveLoginSessionClient,
        AgentClientSource {
  @override
  BridgeClient get agentClient => _client;
  BridgeAgendaStore? get agentAgenda =>
      _agendaBackend?.openAccountId == accountId
      ? _agendaBackend?.openStore
      : null;
  LiveBridgeSessionClient(
    this._client, {
    required this.configDir,
    this.accountId,
  }) : super(_client);

  final BridgeClient _client;
  Future<void> discardPendingLoginDiagnostics() async {
    try {
      await _client.discardPendingLoginDiagnostics();
    } on Object catch (error) {
      debugPrint('清除待处理登录诊断失败：${error.runtimeType}');
    }
  }

  Future<void> beginLoginCandidate() => _client.beginLoginCandidate();
  final String configDir;
  String? accountId;
  bool _accountGenerationBound = false;
  LiveAgendaBackend? _agendaBackend;
  LiveCloudSyncBackend? _cloudSyncBackend;
  bool _disposed = false;
  late final ClassroomService _classroom = BridgeClassroomService(_client);
  late final SpocFilesService _spocFiles = BridgeSpocFilesService(_client);
  late final IhomeService _ihome = LiveIhomeService(_client);
  late final MailService _mail = LiveMailService(
    _client,
    accountId: () => accountId ?? '',
  );
  late final RepairService _repair = LiveRepairService(_client);
  late final BhpanService _bhpan = LiveBhpanService(_client);
  late final CloudPrintService _cloudPrint = LiveCloudPrintService(
    _client,
    isCurrent: () => !_disposed,
  );

  @override
  ClassroomService get classroom => _classroom;

  @override
  SpocFilesService get spocFiles => _spocFiles;

  @override
  IhomeService get ihome => _ihome;

  @override
  MailService get mail => _mail;

  @override
  RepairService get repair => _repair;

  @override
  BhpanService get bhpan => _bhpan;

  @override
  CloudPrintService get cloudPrint => _cloudPrint;

  LiveAgendaBackend? get openAgendaBackend => _agendaBackend;

  @override
  AgendaBackend get agendaBackend => _agendaBackend ??= LiveAgendaBackend(
    configDir: configDir,
    client: () => _client,
    boundClient: () => _accountGenerationBound ? _client : null,
  );

  LiveCloudSyncBackend? get openCloudSyncBackend => _cloudSyncBackend;

  @override
  CloudSyncBackend get cloudSyncBackend =>
      _cloudSyncBackend ??= LiveCloudSyncBackend(
        client: () => _client,
        boundClient: () => _accountGenerationBound ? _client : null,
      );

  @override
  Stream<AppBridgeEvent> subscribeEvents() =>
      _client.subscribeEvents().map(mapBridgeEvent);

  @override
  void supplyL0bCredential(String requestId, String password) =>
      _client.respondL0BCredential(requestId: requestId, password: password);

  @override
  void declineL0bCredential(String requestId) =>
      _client.respondL0BCredential(requestId: requestId);

  @override
  void declineL0bCredentialTransient(String requestId) {
    if (_disposed) return;
    try {
      _client.declineL0BCredentialTransient(requestId: requestId);
    } on Object {
      // 销毁或并发关闭期间幂等忽略。
    }
  }

  @override
  void prepareManualRetry() {
    if (_disposed) return;
    try {
      _client.prepareManualRetry();
    } on Object {
      // 手动重试准备只是提示，客户端已关闭或并发撤销时安全忽略。
    }
  }

  @override
  Future<BridgeLoginOutcome> login(String username, String password) async {
    try {
      final outcome = await _client.login(
        username: username,
        password: password,
      );
      return BridgeLoginOutcome(
        readiness: outcome.readiness,
        routes: [
          for (final route in outcome.routes)
            BridgeRouteLoginResult(
              route: route.route,
              state: switch (route.state) {
                InteractiveRouteState.ready => RouteLoginState.ready,
                InteractiveRouteState.prepared ||
                InteractiveRouteState.captchaRequired ||
                InteractiveRouteState.failed => RouteLoginState.failed,
              },
              error: route.error,
            ),
        ],
        profile: outcome.profile,
      );
    } on Object catch (error, stack) {
      throwMappedBridgeError(error, stack);
    }
  }

  @override
  Future<BootstrapData> activateAccount({
    required String accountId,
    required String expectedIdentity,
    required List<int> accountKey,
  }) async {
    final keyForBridge = Uint8List.fromList(accountKey);
    try {
      this.accountId = accountId;
      final snapshot = await _client.activateAccount(
        accountId: accountId,
        expectedIdentity: expectedIdentity,
        accountKey: keyForBridge,
      );
      return mapBootstrapSnapshot(snapshot, accountId: accountId);
    } on Object catch (error, stack) {
      throwMappedBridgeError(error, stack);
    } finally {
      keyForBridge.fillRange(0, keyForBridge.length, 0);
    }
  }

  @override
  Future<void> logout() async {
    try {
      _agendaBackend?.close();
      unawaited(_cloudSyncBackend?.deactivate());
      await _client.logout();
    } on Object catch (error, stack) {
      throwMappedBridgeError(error, stack);
    }
  }

  @override
  Future<void> dispose() async {
    _disposed = true;
    _agendaBackend?.close();
    unawaited(_cloudSyncBackend?.deactivate());
    await _client.dispose();
  }

  @override
  void onNetworkChanged({required bool online}) {
    try {
      _client.onNetworkChanged(online: online);
    } on Object {
      // 网络变化只是提示，连接结果仍由实际请求判断。
    }
  }

  @override
  void onForegroundResumed({
    required Duration backgroundDuration,
    required bool networkChanged,
  }) {
    try {
      final clampedMs = backgroundDuration.inMilliseconds
          .clamp(0, 0xFFFFFFFF)
          .toInt();
      _client.onForegroundResumed(
        backgroundMs: clampedMs,
        networkChanged: networkChanged,
      );
    } on Object {
      // 前台恢复只是提示，连接结果仍由实际请求判断。
    }
  }

  @override
  Future<void> resetNetworkRouting() async {
    try {
      await _client.resetNetworkRouting();
    } on Object catch (error, stack) {
      throwMappedBridgeError(error, stack);
    }
  }

  @override
  void bindAccountGeneration({
    required int generation,
    required bool retainSession,
    String? expectedUsername,
  }) {
    try {
      _client.bindAccountGeneration(
        generation: generation,
        retainSession: retainSession,
        expectedDiagnosticsUsername: expectedUsername,
      );
      _accountGenerationBound = true;
      _agendaBackend?.bindClient(_client);
      _cloudSyncBackend?.bindClient(_client);
    } on Object catch (error, stack) {
      throwMappedBridgeError(error, stack);
    }
  }

  @override
  void revokeAccountGeneration() {
    if (_disposed) return;
    try {
      _client.revokeAccountGeneration();
    } on Object {
      // 销毁或并发关闭期间撤销操作幂等忽略。
    }
  }

  @override
  Future<void> reauthenticateIbuaa(String username, String password) async {
    try {
      await _client.reauthenticateIbuaa(username: username, password: password);
    } on Object catch (error, stack) {
      throwMappedBridgeError(error, stack);
    }
  }

  @override
  Future<String> exportRawDiagnostics() => _client.exportRawDiagnostics();

  @override
  bool rawDiagnosticsEnabled() => _client.rawDiagnosticsEnabled();

  @override
  void setRawDiagnosticsEnabled(bool enabled) =>
      _client.setRawDiagnosticsEnabled(enabled: enabled);

  @override
  Future<AccountScope> accountScope() => _client.accountScope();

  @override
  Future<AccountScope> setCampusPreference(CampusPreference preference) =>
      _client.setCampusPreference(preference: preference);

  Future<Object?> _readSlot(
    Future<Object?> Function() read, [
    RequestCancellation? cancellation,
  ]) async {
    if (cancellation?.isCancelled ?? false) return null;
    try {
      final result = await read();
      return (cancellation?.isCancelled ?? false) ? null : result;
    } on Object catch (error, stack) {
      if (cancellation?.isCancelled ?? false) return null;
      throwMappedBridgeError(error, stack);
    }
  }

  @override
  Future<Object?> readLocalCoreSlot(CoreSlotId id, {String? scopeKey}) =>
      _readSlot(
        () => readLiveLocalCoreSlot(
          _client,
          id,
          scopeKey: scopeKey,
          accountId: accountId ?? '',
        ),
      );

  @override
  Future<Object?> fetchCoreSlot(
    CoreSlotId id, {
    String? scopeKey,
    bool forceRefresh = false,
    RequestCancellation? cancellation,
  }) => _readSlot(
    () => fetchLiveCoreSlot(
      _client,
      id,
      forceRefresh: forceRefresh,
      scopeKey: scopeKey,
      accountId: accountId ?? '',
    ),
    cancellation,
  );

  @override
  Future<Object?> readLocalDynamicSlot(DynamicResourceKey key) => _readSlot(
    () => readLiveLocalDynamicSlot(_client, key, accountId: accountId ?? ''),
  );

  @override
  Future<Object?> fetchDynamicSlot(
    DynamicResourceKey key, {
    bool forceRefresh = false,
    RequestCancellation? cancellation,
  }) => _readSlot(
    () => fetchLiveDynamicSlot(
      _client,
      key,
      accountId: accountId ?? '',
      forceRefresh: forceRefresh,
    ),
    cancellation,
  );

  @override
  Future<InteractiveLoginAttempt> startInteractiveLogin(
    String username,
    String password,
  ) => startLiveInteractiveLogin(_client, username, password);

  @override
  Future<InteractiveLoginAttempt> submitInteractiveCaptcha(
    InteractiveLoginAttempt current, {
    required String username,
    required String password,
    required Map<ConnectionMode, String> answers,
  }) => submitLiveInteractiveCaptcha(
    _client,
    current,
    username: username,
    password: password,
    answers: answers,
  );

  @override
  Future<InteractiveLoginAttempt> refreshInteractiveCaptcha(
    InteractiveLoginAttempt current,
    ConnectionMode route,
  ) => refreshLiveInteractiveCaptcha(_client, current, route);

  @override
  Future<BridgeLoginOutcome> completeInteractiveLogin(
    InteractiveLoginAttempt current,
  ) => completeLiveInteractiveLogin(_client, current);

  @override
  void cancelInteractiveLogin(InteractiveLoginAttempt? current) {
    cancelLiveInteractiveLogin(_client, current);
    unawaited(discardPendingLoginDiagnostics());
  }

  @override
  Future<BridgeCacheUsage> cacheUsage() async {
    try {
      return await _client.cacheUsage();
    } on Object catch (error, stack) {
      throwMappedBridgeError(error, stack);
    }
  }

  @override
  Future<CacheClearOutcome> clearBusinessCache() async {
    try {
      await _client.clearCache(includeBusinessSession: true);
      final usage = await _client.cacheUsage();
      return CacheClearOutcome(usage: usage, compacted: true);
    } on Object catch (error, stack) {
      throwMappedBridgeError(error, stack);
    }
  }

  @override
  Future<List<String>> readJudgeOverrides({required String term}) async {
    try {
      return await _client.readJudgeOverrides(term: term);
    } on Object catch (error, stack) {
      throwMappedBridgeError(error, stack);
    }
  }

  @override
  Future<GradeComparison> compareAndUpdateUndergraduateGradeBaseline({
    required ConnectionMode route,
    required String termCode,
    required String termName,
    required GradeData data,
  }) => _client.compareAndUpdateUndergraduateGradeBaseline(
    route: route,
    termCode: termCode,
    termName: termName,
    data: data,
  );
  @override
  Future<List<GradeComparison>> compareAndUpdateGraduateGradeBaselines({
    required ConnectionMode route,
    required GradeOverview data,
  }) =>
      _client.compareAndUpdateGraduateGradeBaselines(route: route, data: data);
  @override
  Future<GradeComparison> compareAndUpdateGradeBaseline({
    required ConnectionMode route,
    required GradeScoreBaseline baseline,
    required GradeBaselineDegree degree,
  }) => _client.compareAndUpdateGradeBaseline(
    route: route,
    baseline: baseline,
    degree: degree,
  );
  @override
  Future<List<SeededGradeBaseline>> listGradeScoreBaselines() async {
    try {
      return await _client.listGradeScoreBaselines();
    } on Object catch (error, stack) {
      throwMappedBridgeError(error, stack);
    }
  }

  @override
  Future<List<GradeScoreNotice>> consumeBackgroundGradeEvents({
    required String configDir,
    required String accountId,
    required List<int> notificationsDbKey,
  }) async {
    final keyCopy = Uint8List.fromList(notificationsDbKey);
    try {
      return await _client.consumeBackgroundGradeEvents(
        configDir: configDir,
        accountId: accountId,
        notificationsDbKey: keyCopy,
      );
    } on Object catch (error, stack) {
      throwMappedBridgeError(error, stack);
    } finally {
      keyCopy.fillRange(0, keyCopy.length, 0);
    }
  }

  @override
  Future<List<BridgeLocalReminderItem>> projectLocalReminders({
    required BridgeAgendaStore agenda,
    required BridgeAgendaQuery query,
    ConnectionMode? route,
  }) =>
      _client.projectLocalReminders(agenda: agenda, query: query, route: route);
  @override
  Future<List<BridgeLocalReminderItem>> projectAccountLocalReminders({
    required AgendaQuery query,
    ConnectionMode? route,
  }) async {
    final store = _agendaBackend?.openStore;
    if (store == null) {
      throw const AgendaException(AgendaFailure.unavailable);
    }
    return _client.projectLocalReminders(
      agenda: store,
      query: toAgendaQuery(query),
      route: route,
    );
  }

  @override
  Future<BootstrapData> activateEphemeralAccount({
    required String accountId,
    required String expectedIdentity,
  }) async {
    this.accountId = accountId;
    try {
      final snapshot = await _client.activateEphemeralAccount(
        expectedIdentity: expectedIdentity,
      );
      return mapBootstrapSnapshot(snapshot, accountId: accountId);
    } on Object catch (error, stack) {
      throwMappedBridgeError(error, stack);
    }
  }

  @override
  Future<CampusAccountSnapshot> readCachedCampusAccount() =>
      bridgeReadCachedCampusAccount(_client);

  @override
  Future<ReadResult<FinanceIncomes>?> readCachedFinance() =>
      bridgeReadCachedFinance(_client, accountId ?? '');

  @override
  Future<ReadResult<FinanceIncomes>> fetchFinanceIncomes() =>
      bridgeFetchFinanceIncomes(_client, accountId ?? '');

  @override
  Future<ReadResult<FinancePrivateReimbursements>?>
  readCachedFinancePrivateReimbursements() =>
      bridgeReadCachedFinancePrivateReimbursements(_client, accountId ?? '');

  @override
  Future<ReadResult<FinancePrivateReimbursements>>
  fetchFinancePrivateReimbursements() =>
      bridgeFetchFinancePrivateReimbursements(_client, accountId ?? '');

  @override
  Future<ReadResult<HealthCloudPage>> fetchHealthCloudPage({String? year}) =>
      bridgeFetchHealthCloudPage(_client, year: year);

  @override
  Future<ReadResult<DormitorySnapshot>> fetchDormitorySnapshot() =>
      bridgeFetchDormitorySnapshot(_client);

  @override
  Future<List<BridgeCachedDormitoryMeter>> readCachedDormitoryMeters() async {
    try {
      return await _client.readCachedDormitoryMeters();
    } on Object catch (error, stack) {
      throwMappedBridgeError(error, stack);
    }
  }

  @override
  Future<HomeTodoProjection?> projectHomeTodos({
    required HomeTodoRequest request,
  }) async {
    return projectLiveHomeTodos(
      request,
      agendaStore: _agendaBackend?.openStore,
    );
  }

  @override
  Future<ReadResult<String>> signinQr(
    String courseId, {
    int offsetMs = 0,
  }) async {
    try {
      final (data, meta) = await _client.signinQr(
        courseId: courseId,
        offsetMs: offsetMs,
      );
      return bridgeReadResult<String>(data.content, meta);
    } on Object catch (error, stack) {
      throwMappedBridgeError(error, stack);
    }
  }

  @override
  Future<BykcCourseImage> bykcCourseImage(String src) async {
    try {
      final (data, _) = await _client.bykcCourseImage(src: src);
      return data;
    } on Object catch (error, stack) {
      throwMappedBridgeError(error, stack);
    }
  }

  @override
  Future<ReadResult<CgyyPurposeTypes>> cgyyPurposeTypes({
    bool forceRefresh = false,
  }) async {
    try {
      final (data, meta) = await _client.cgyyPurposeTypes();
      return bridgeReadResult<CgyyPurposeTypes>(data, meta);
    } on Object catch (error, stack) {
      throwMappedBridgeError(error, stack);
    }
  }

  @override
  Future<CgyyLockDisplaySession> openCgyyLockDisplay() async {
    try {
      final lease = await _client.openCgyyLockDisplay();
      return BridgeLockDisplaySession(_client, lease);
    } on Object catch (error, stack) {
      throwMappedBridgeError(error, stack);
    }
  }

  @override
  UndergraduateGradeStatistics combineUndergraduateStatistics(
    List<UndergraduateGradeStatistics> terms,
  ) => combineUndergraduateGradeStatistics(terms: terms);

  @override
  GradeStatistics combineGraduateStatistics(List<GradeStatistics> terms) =>
      combineGraduateGradeStatistics(terms: terms);
}
