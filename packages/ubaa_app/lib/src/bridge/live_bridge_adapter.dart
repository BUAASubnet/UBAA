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

/// 生产环境 FRB v107 `BridgeClient` 适配器。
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

final class LiveBridgeSessionClient extends LiveBridgeWriteClient
    with LiveBridgeWrites
    implements BridgeSessionClient, InteractiveLoginSessionClient {
  LiveBridgeSessionClient(
    this._client, {
    required this.configDir,
    this.accountId,
  }) : super(_client);

  final BridgeClient _client;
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
  int get contractVersion => _client.contractVersion();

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

  BridgeClient assistantSyncClient(String alias) {
    if (_disposed || _sharedAccount == null || accountId != alias) {
      throw const AiException('当前账号未绑定，请重新登录');
    }
    return _client;
  }

  Future<void> bindAssistantCampus({
    required BridgeAiTurn turn,
    required String owner,
    required BridgeAiCampusInput input,
    required Future<List<BridgeWeek>> Function(BridgeAiRefresh) refresh,
  }) async {
    final agenda = _agendaBackend?.openStore;
    if (_disposed ||
        _sharedAccount == null ||
        accountId != owner ||
        _agendaBackend?.openAccountId != owner ||
        agenda == null) {
      throw const AiException('本账号日程尚未就绪，请稍后重试');
    }
    await turn.bindCampus(
      client: _client,
      agenda: agenda,
      input: input,
      refresh: refresh,
    );
  }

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
  Future<bool> hasSavedSession() => _client.hasSavedSession();

  @override
  Future<BridgeLoginPreparation> prepareLogin() async {
    try {
      return await _client.prepareLogin();
    } on Object catch (error, stack) {
      throwMappedBridgeError(error, stack);
    }
  }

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
    } on Object {}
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
  Future<void> releaseSharedAccountForLogin() =>
      _client.releaseSharedAccountForLogin();

  @override
  Future<void> releaseRevokedSharedAccountForLogin(BridgeSharedAccount scope) =>
      _client.releaseRevokedSharedAccountForLogin(scope: scope);

  @override
  Future<void> clearIbuaaTicket() => _client.clearIbuaaTicket();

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
  void endLocalSession() => _client.endLocalSession();

  @override
  void clearBusinessSessionCache() => _client.clearBusinessSessionCache();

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

  @override
  Future<Object?> readLocalCoreSlot(CoreSlotId id, {String? scopeKey}) async {
    try {
      return await readLiveLocalCoreSlot(
        _client,
        id,
        scopeKey: scopeKey,
        accountId: accountId ?? '',
      );
    } on Object catch (error, stack) {
      throwMappedBridgeError(error, stack);
    }
  }

  @override
  Future<Object?> fetchCoreSlot(
    CoreSlotId id, {
    String? scopeKey,
    bool forceRefresh = false,
    RequestCancellation? cancellation,
  }) async {
    try {
      return await fetchLiveCoreSlot(
        _client,
        id,
        forceRefresh: forceRefresh,
        cancellation: cancellation,
        scopeKey: scopeKey,
        accountId: accountId ?? '',
      );
    } on Object catch (error, stack) {
      throwMappedBridgeError(error, stack);
    }
  }

  @override
  Future<Object?> readLocalDynamicSlot(DynamicResourceKey key) async {
    try {
      return await readLiveLocalDynamicSlot(
        _client,
        key,
        accountId: accountId ?? '',
      );
    } on Object catch (error, stack) {
      throwMappedBridgeError(error, stack);
    }
  }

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
  Future<Object?> fetchDynamicSlot(
    DynamicResourceKey key, {
    bool forceRefresh = false,
    RequestCancellation? cancellation,
  }) async {
    try {
      return await fetchLiveDynamicSlot(
        _client,
        key,
        forceRefresh: forceRefresh,
        cancellation: cancellation,
      );
    } on Object catch (error, stack) {
      throwMappedBridgeError(error, stack);
    }
  }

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
    GradeScoreBaseline? legacy,
    StudentKind? degree,
  }) async {
    try {
      final raw = await _client.updateGradeScoreBaseline(
        latest: _mapBaselineToBridge(latest),
        legacy: legacy == null ? null : _mapBaselineToBridge(legacy),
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
