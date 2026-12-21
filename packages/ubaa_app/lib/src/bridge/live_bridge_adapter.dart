import 'dart:async';
import 'dart:typed_data';

import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_domain/ubaa_domain.dart';

import '../store/resource_keys.dart';
import 'agenda/live_agenda_backend.dart';
import 'bridge_adapter.dart';
import 'features/bhpan_cloud_print.dart';
import 'features/campus_ihome_finance.dart';
import 'features/cgyy/lock_display.dart';
import 'features/cgyy/projection.dart';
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
  Future<BridgeSessionClient> open({
    required String configDir,
    BridgeAppService? appService,
  }) async {
    configDir = configDirOverride ?? configDir;
    appService = appServiceOverride ?? appService;
    try {
      final client = appService == null
          ? await BridgeClient.open(configDir: configDir)
          : await BridgeClient.openWithAppService(
              configDir: configDir,
              appService: appService,
            );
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
    required List<int> cacheKey,
  }) {
    configDir = configDirOverride ?? configDir;
    appService = appServiceOverride ?? appService;
    final keyCopy = Uint8List.fromList(cacheKey);
    try {
      final res = appService == null
          ? BridgeClient.openAccount(
              configDir: configDir,
              accountId: accountId,
              expectedIdentity: expectedIdentity,
              cacheKey: keyCopy,
            )
          : BridgeClient.openAccountWithAppService(
              configDir: configDir,
              appService: appService,
              accountId: accountId,
              expectedIdentity: expectedIdentity,
              cacheKey: keyCopy,
            );
      final sessionClient = LiveBridgeSessionClient(
        res.client,
        configDir: configDir,
        accountId: accountId,
      );
      return (
        client: sessionClient,
        snapshot: mapBootstrapSnapshot(res.snapshot, accountId: accountId),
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
  Future<void> beginLoginCandidate() => _client.beginLoginCandidate();
  final String configDir;
  String? accountId;
  BridgeSharedAccount? _sharedAccount;
  LiveAgendaBackend? _agendaBackend;
  bool _disposed = false;
  late final ClassroomService _classroom = BridgeClassroomService(_client);
  late final SpocFilesService _spocFiles = BridgeSpocFilesService(_client);
  late final IhomeService _ihome = LiveIhomeService(_client);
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
  BhpanService get bhpan => _bhpan;

  @override
  CloudPrintService get cloudPrint => _cloudPrint;

  @override
  AgendaBackend get agendaBackend => _agendaBackend ??= LiveAgendaBackend(
    configDir: configDir,
    client: () => _client,
    nativeAccount: () => _sharedAccount,
  );

  @override
  Stream<AppBridgeEvent> subscribeEvents() =>
      _client.subscribeEvents().map(mapBridgeEvent);

  @override
  void supplyL0bCredential(String requestId, String password) =>
      _client.supplyL0BCredential(requestId: requestId, password: password);

  @override
  void declineL0bCredential(String requestId) =>
      _client.declineL0BCredential(requestId: requestId);

  @override
  Future<BridgeLoginOutcome> login(String username, String password) async {
    try {
      return await _client.login(username: username, password: password);
    } on Object catch (error, stack) {
      throwMappedBridgeError(error, stack);
    }
  }

  @override
  Future<BootstrapData> activateAccount({
    required String accountId,
    required String expectedIdentity,
    required List<int> cacheKey,
  }) async {
    final keyForBridge = Uint8List.fromList(cacheKey);
    try {
      this.accountId = accountId;
      final snapshot = await _client.activateAccount(
        accountId: accountId,
        expectedIdentity: expectedIdentity,
        cacheKey: keyForBridge,
      );
      return mapBootstrapSnapshot(snapshot, accountId: accountId);
    } on Object catch (error, stack) {
      throwMappedBridgeError(error, stack);
    } finally {
      keyForBridge.fillRange(0, keyForBridge.length, 0);
    }
  }

  @override
  Future<void> logout({BridgeSharedAccount? sharedScope}) async {
    try {
      _agendaBackend?.close();
      if (sharedScope != null) {
        await _client.logoutWithSharedAccount(scope: sharedScope);
      } else {
        await _client.logout();
      }
    } on Object catch (error, stack) {
      throwMappedBridgeError(error, stack);
    }
  }

  @override
  Future<void> dispose() async {
    _disposed = true;
    _agendaBackend?.close();
    try {
      await _client.dispose();
    } finally {
      _sharedAccount?.dispose();
      _sharedAccount = null;
    }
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
  Future<void> resetNetworkRouting() async {
    try {
      await _client.resetNetworkRouting();
    } on Object catch (error, stack) {
      throwMappedBridgeError(error, stack);
    }
  }

  @override
  Future<StorageWatermark> checkStorageWatermark() async {
    try {
      final watermark = await _client.checkStorageWatermark();
      return StorageWatermark(
        cacheMutationSeq: watermark.cacheMutationSeq.toInt(),
        agendaChangeFingerprint: watermark.agendaChangeFingerprint
            .toSigned(64)
            .toInt(),
      );
    } on Object catch (error, stack) {
      throwMappedBridgeError(error, stack);
    }
  }

  @override
  Future<void> bindSharedAccount(
    BridgeSharedAccount scope, {
    String? expectedUsername,
  }) async {
    try {
      await _client.bindSharedAccount(
        scope: scope,
        expectedDiagnosticsUsername: expectedUsername,
      );
      final previous = _sharedAccount;
      await _agendaBackend?.bindSharedAccount(scope);
      _sharedAccount = scope;
      if (previous != null && !identical(previous, scope)) {
        previous.dispose();
      }
    } on Object catch (error, stack) {
      throwMappedBridgeError(error, stack);
    }
  }

  @override
  Future<void> bindIbuaaTicketKey({String? accountId, Uint8List? key}) =>
      _client.bindIbuaaTicketKey(accountId: accountId, key: key);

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
  Future<AccountScope> accountScope() async =>
      mapBridgeAccountScope(await _client.accountScope());

  @override
  Future<AccountScope> setCampusPreference(CampusPreference preference) async =>
      mapBridgeAccountScope(
        await _client.setCampusPreference(
          preference: switch (preference) {
            CampusPreference.auto => BridgeCampusPreference.auto,
            CampusPreference.beijing => BridgeCampusPreference.beijing,
            CampusPreference.hangzhou => BridgeCampusPreference.hangzhou,
          },
        ),
      );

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
  void cancelInteractiveLogin(InteractiveLoginAttempt? current) =>
      cancelLiveInteractiveLogin(_client, current);

  @override
  Future<CacheUsageSummary> cacheUsage() async {
    try {
      return bridgeCacheUsageSummary(
        await _client.cacheUsage(),
        accountId ?? '',
      );
    } on Object catch (error, stack) {
      throwMappedBridgeError(error, stack);
    }
  }

  @override
  Future<CacheClearOutcome> clearBusinessCache() async {
    try {
      await _client.clearCache();
      _client.clearBusinessSessionCache();
      final usage = await _client.cacheUsage();
      return CacheClearOutcome(
        usage: bridgeCacheUsageSummary(usage, accountId ?? ''),
        compacted: true,
      );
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
  Future<GradeScoreBaseline?> readGradeScoreBaseline({
    required String term,
    StudentKind? degree,
  }) async {
    try {
      final raw = await _client.readGradeScoreBaseline(
        term: term,
        degree: _gradeDegree(degree),
      );
      return raw == null ? null : _mapBaselineFromBridge(raw);
    } on Object catch (error, stack) {
      throwMappedBridgeError(error, stack);
    }
  }

  @override
  Future<GradeScoreBaseline?> updateGradeScoreBaseline({
    required GradeScoreBaseline latest,
    StudentKind? degree,
  }) async {
    try {
      final raw = await _client.updateGradeScoreBaseline(
        latest: _mapBaselineToBridge(latest),
        degree: _gradeDegree(degree),
      );
      return raw == null ? null : _mapBaselineFromBridge(raw);
    } on Object catch (error, stack) {
      throwMappedBridgeError(error, stack);
    }
  }

  @override
  Future<CampusAccountSnapshot> readCachedCampusAccount() =>
      bridgeReadCachedCampusAccount(_client);

  @override
  Future<FinanceSnapshot?> readCachedFinance() =>
      bridgeReadCachedFinance(_client);

  @override
  Future<FinanceSnapshot> fetchFinanceIncomes() =>
      bridgeFetchFinanceIncomes(_client);

  @override
  Future<HealthCloudPage> fetchHealthCloudPage({String? year}) =>
      bridgeFetchHealthCloudPage(_client, year: year);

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
  Future<String> signinQr(String courseId, {int offsetMs = 0}) async {
    try {
      final res = await _client.signinQr(
        courseId: courseId,
        offsetMs: offsetMs,
      );
      return res.data.content;
    } on Object catch (error, stack) {
      throwMappedBridgeError(error, stack);
    }
  }

  @override
  Future<FeatureResult> cgyyPurposeTypes({bool forceRefresh = false}) async {
    try {
      final res = await _client.cgyyPurposeTypes();
      return bridgeProjectCgyyPurposes(
        res.data,
        bridgeToConnectionMode(res.route.resolvedRoute),
      );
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
}

BridgeGradeBaselineDegree? _gradeDegree(StudentKind? degree) =>
    switch (degree) {
      StudentKind.undergraduate => BridgeGradeBaselineDegree.undergraduate,
      StudentKind.graduate => BridgeGradeBaselineDegree.graduate,
      null => null,
    };

BridgeGradeScoreBaseline _mapBaselineToBridge(GradeScoreBaseline v) =>
    BridgeGradeScoreBaseline(
      termCode: v.termCode,
      termName: v.termName,
      scores: [
        for (final s in v.scores)
          BridgeGradeScoreEntry(
            key: s.key,
            courseName: s.courseName,
            courseCode: s.courseCode,
            score: s.score,
          ),
      ],
    );

GradeScoreBaseline _mapBaselineFromBridge(BridgeGradeScoreBaseline v) =>
    GradeScoreBaseline(
      termCode: v.termCode,
      termName: v.termName,
      scores: List.unmodifiable([
        for (final s in v.scores)
          GradeScoreEntry(
            key: s.key,
            courseName: s.courseName,
            courseCode: s.courseCode,
            score: s.score,
          ),
      ]),
    );
