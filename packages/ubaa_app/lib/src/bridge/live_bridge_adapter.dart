import 'dart:async';
import 'dart:typed_data';

import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_domain/ubaa_domain.dart';

import '../store/resource_keys.dart';
import 'bridge_adapter.dart';
import 'features/spoc/classroom.dart';
import 'features/spoc/files.dart';
import 'live_bridge_dynamic_reads.dart';
import 'live_bridge_mappers.dart';
import 'live_bridge_reads.dart';
import 'live_bridge_writes.dart';

/// 生产环境 FRB v104 `BridgeClient` 适配器。
final class LiveBridgeAdapter implements BridgeAdapter {
  const LiveBridgeAdapter();

  @override
  Future<BridgeSessionClient> open({
    required String configDir,
    BridgeAppService? appService,
  }) async {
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
        expectedIdentity: expectedIdentity,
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

final class LiveBridgeSessionClient implements BridgeSessionClient {
  LiveBridgeSessionClient(
    this._client, {
    required this.configDir,
    this.accountId,
    this.expectedIdentity,
  });

  final BridgeClient _client;
  final String configDir;
  String? accountId;
  String? expectedIdentity;
  BridgeOfflineCache? _cache;

  Future<BridgeOfflineCache?> _ensureCache(List<int>? key) async {
    if (_cache != null) return _cache;
    if (accountId == null || expectedIdentity == null || key == null) {
      return null;
    }
    _cache = await BridgeOfflineCache.open(
      configDir: configDir,
      accountId: accountId!,
      expectedIdentity: expectedIdentity!,
      key: key,
    );
    return _cache;
  }

  @override
  int get contractVersion => _client.contractVersion();

  @override
  ClassroomService get classroom => BridgeClassroomService(_client);

  @override
  SpocFilesService get spocFiles => BridgeSpocFilesService(_client);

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
    final keyForCache = Uint8List.fromList(cacheKey);
    try {
      this.accountId = accountId;
      this.expectedIdentity = expectedIdentity;
      final snapshot = await _client.activateAccount(
        accountId: accountId,
        expectedIdentity: expectedIdentity,
        cacheKey: keyForBridge,
      );
      await _ensureCache(keyForCache);
      return mapBootstrapSnapshot(snapshot);
    } on Object catch (error, stack) {
      throwMappedBridgeError(error, stack);
    } finally {
      keyForBridge.fillRange(0, keyForBridge.length, 0);
      keyForCache.fillRange(0, keyForCache.length, 0);
    }
  }

  @override
  Future<void> logout({BridgeSharedAccount? sharedScope}) async {
    try {
      if (sharedScope != null) {
        await _client.logoutWithSharedAccount(scope: sharedScope);
      } else {
        await _client.logout();
      }
    } on Object catch (error, stack) {
      throwMappedBridgeError(error, stack);
    } finally {
      final cache = _cache;
      _cache = null;
      if (cache != null) {
        try {
          await cache.close();
        } on Object {}
      }
    }
  }

  @override
  Future<void> dispose() async {
    final cache = _cache;
    _cache = null;
    if (cache != null) {
      try {
        await cache.close();
      } on Object {}
    }
    await _client.dispose();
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
  Future<int> checkMutationSeq() async {
    try {
      return (await _client.checkMutationSeq()).toInt();
    } on Object catch (error, stack) {
      throwMappedBridgeError(error, stack);
    }
  }

  @override
  void cancelNetworkReads() => _client.cancelNetworkReads();

  @override
  Future<void> bindSharedAccount(
    BridgeSharedAccount scope, {
    String? expectedUsername,
  }) => _client.bindSharedAccount(
    scope: scope,
    expectedDiagnosticsUsername: expectedUsername,
  );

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
  Future<Object?> readLocalCoreSlot(CoreSlotId id) async {
    final cache = _cache;
    if (cache == null) return null;
    try {
      return await readLiveLocalCoreSlot(cache, id, accountId: accountId ?? '');
    } on Object catch (error, stack) {
      throwMappedBridgeError(error, stack);
    }
  }

  @override
  Future<Object?> fetchCoreSlot(
    CoreSlotId id, {
    bool forceRefresh = false,
    RequestCancellation? cancellation,
  }) async {
    try {
      return await fetchLiveCoreSlot(
        _client,
        _cache,
        id,
        forceRefresh: forceRefresh,
        cancellation: cancellation,
        accountId: accountId ?? '',
      );
    } on Object catch (error, stack) {
      throwMappedBridgeError(error, stack);
    }
  }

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
        cancellation: cancellation,
      );
    } on Object catch (error, stack) {
      throwMappedBridgeError(error, stack);
    }
  }

  @override
  Future<ActionResult> bykcSelectCourse(int courseId) => executeLiveWrite(
    WriteOperation.bykcSelectCourse,
    () => _client.bykcSelectCourse(
      request: BridgeBykcCourseRequest(courseId: courseId),
    ),
  );

  @override
  Future<ActionResult> bykcDeselectCourse(int courseId) => executeLiveWrite(
    WriteOperation.bykcDeselectCourse,
    () => _client.bykcDeselectCourse(
      request: BridgeBykcCourseRequest(courseId: courseId),
    ),
  );

  @override
  Future<ActionResult> bykcSignCourse({
    required int courseId,
    required BykcSignKind kind,
    double? lat,
    double? lng,
  }) => executeLiveWrite(
    WriteOperation.bykcSignCourse,
    () => _client.bykcSignCourse(
      request: BridgeBykcSignCourseRequest(
        courseId: courseId,
        lat: lat,
        lng: lng,
        signType: kind.signType,
      ),
    ),
  );

  @override
  ScannedSigninQr parseSigninScanQr(String raw) {
    final parsed = BridgeClient.parseSigninScanQr(raw: raw);
    return ScannedSigninQr(
      courseId: parsed.courseId,
      timestamp: parsed.timestamp,
    );
  }

  @override
  Future<SigninScanHandle> prepareSigninScan() async {
    try {
      final prep = await _client.prepareSigninScan();
      return LiveSigninScanHandle(_client, prep);
    } on Object catch (error, stack) {
      throwMappedBridgeError(error, stack);
    }
  }

  @override
  Future<ActionResult> libbookReserve(LibbookReserveAction action) =>
      executeLiveWrite(
        WriteOperation.libbookReserve,
        () => _client.libbookReserve(
          request: BridgeLibbookReserveRequest(
            areaId: action.areaId,
            seatId: action.seatId,
            day: action.day,
            segment: action.segment,
            startTime: action.startTime,
            endTime: action.endTime,
          ),
        ),
      );

  @override
  Future<ActionResult> libbookCancelBooking(LibbookCancelAction action) =>
      executeLiveWrite(
        WriteOperation.libbookCancelBooking,
        () => _client.libbookCancelBooking(
          request: BridgeLibbookCancelBookingRequest(
            id: action.bookingId,
            page: action.page,
            limit: action.limit,
          ),
        ),
      );

  @override
  Future<ActionResult> libraryLoanRenew(String loanId) => executeLiveWrite(
    WriteOperation.libraryLoanRenew,
    () => _client.libraryLoanRenew(
      request: BridgeLibraryLoanRenewRequest(loanId: loanId),
    ),
  );

  @override
  Future<ActionResult> ygdkSubmit(YgdkSubmitInput input) => executeLiveWrite(
    WriteOperation.ygdkSubmit,
    () => _client.ygdkSubmit(request: mapYgdkSubmitRequest(input)),
  );

  @override
  Future<ActionResult> cgyySubmitReservation(CgyySubmitInput input) =>
      executeLiveWrite(
        WriteOperation.cgyySubmitReservation,
        () =>
            _client.cgyySubmitReservation(request: mapCgyySubmitRequest(input)),
      );

  @override
  Future<ActionResult> cgyyCancelOrder(int orderId) => executeLiveWrite(
    WriteOperation.cgyyCancelOrder,
    () => _client.cgyyCancelOrder(
      request: BridgeCgyyCancelOrderRequest(orderId: orderId),
    ),
  );

  @override
  Future<HangzhouCgyyCaptcha> hangzhouCgyyCaptcha() async {
    try {
      final res = await _client.hangzhouCgyyCaptcha();
      return HangzhouCgyyCaptcha(
        challengeId: res.data.challengeId,
        originalImage: res.data.originalImage,
        jigsawImage: res.data.jigsawImage,
      );
    } on Object catch (error, stack) {
      throwMappedBridgeError(error, stack);
    }
  }

  @override
  Future<ActionResult> hangzhouCgyySubmitReservation(
    HangzhouCgyySubmitInput input,
  ) => executeLiveWrite(
    WriteOperation.hangzhouCgyySubmitReservation,
    () => _client.hangzhouCgyySubmitReservation(
      request: mapHangzhouCgyyRequest(input),
    ),
  );

  @override
  Future<ActionResult> hangzhouCgyyCancelOrder({
    required int orderId,
    required String reason,
  }) => executeLiveWrite(
    WriteOperation.hangzhouCgyyCancelOrder,
    () => _client.hangzhouCgyyCancelOrder(
      request: BridgeHangzhouCgyyCancelRequest(
        orderId: orderId,
        reason: reason,
      ),
    ),
  );

  @override
  Future<ActionResult> evaluationSubmitCourses(
    List<EvaluationSubmitTarget> targets,
  ) => executeLiveWrite(
    WriteOperation.evaluationSubmitCourses,
    () => _client.evaluationSubmitCourses(
      request: BridgeEvaluationSubmitCoursesRequest(
        targets: [
          for (final t in targets)
            BridgeEvaluationSubmitTarget(
              rwid: t.rwid,
              wjid: t.wjid,
              kcdm: t.kcdm,
              bpdm: t.bpdm,
            ),
        ],
      ),
    ),
  );

  @override
  Future<ActionResult> spocSubmitAssignment({
    required SpocSubmitAction action,
    required String path,
    required String name,
  }) async {
    final transfer = BridgeBhpanTransfer();
    try {
      final receipt = await _client.spocSubmitAssignment(
        action: BridgeSpocSubmitAction(
          assignmentId: action.assignmentId,
          courseId: action.courseId,
          allowedExtensions: action.allowedExtensions,
          maxSubmissions: action.maxSubmissions,
          dueTime: action.dueTime,
          lateSubmissionDeadline: action.lateSubmissionDeadline,
        ),
        path: path,
        name: name,
        transfer: transfer,
      );
      return ActionResult(
        operation: WriteOperation.spocSubmitAssignment,
        success: true,
        message: '提交成功',
        spocReceipt: SpocSubmitReceipt(
          fileId: receipt.fileId,
          fileName: receipt.fileName,
          submittedAt: receipt.submittedAt,
        ),
      );
    } on Object catch (error, stack) {
      throwMappedBridgeError(error, stack);
    } finally {
      transfer.dispose();
    }
  }

  @override
  Future<void> ihomeSetReaction({
    required int id,
    required IhomeReaction reaction,
    required bool enabled,
  }) async {
    try {
      await _client.ihomeSetReaction(
        id: id,
        reaction: BridgeIhomeReaction.values[reaction.index],
        enabled: enabled,
      );
    } on Object catch (error, stack) {
      throwMappedBridgeError(error, stack);
    }
  }

  @override
  Future<List<UiError?>> cloudPrintUpload({
    required List<PrintSource> files,
    required PrintOptions options,
  }) async {
    try {
      final raw = await _client.cloudPrintUpload(
        files: [
          for (final f in files) BridgePrintFile(path: f.path, name: f.name),
        ],
        options: BridgePrintOptions(
          color: options.color,
          paper: BridgePrintPaper.values[options.paper.index],
          duplex: BridgePrintDuplex.values[options.duplex.index],
          copies: options.copies,
          fromPage: options.from,
          toPage: options.to,
        ),
      );
      return mapCloudPrintErrors(raw);
    } on Object catch (error, stack) {
      throwMappedBridgeError(error, stack);
    }
  }

  @override
  Future<List<UiError?>> cloudPrintDelete({
    required bool scans,
    required List<String> ids,
  }) async {
    try {
      return mapCloudPrintErrors(
        await _client.cloudPrintDelete(scans: scans, ids: ids),
      );
    } on Object catch (error, stack) {
      throwMappedBridgeError(error, stack);
    }
  }

  @override
  Future<ActionResult> bhpanWrite(BhpanMutation request) async {
    try {
      final receipt = await _client.bhpanWrite(request: mapBhpanWrite(request));
      return mapBhpanReceiptResult(receipt);
    } on Object catch (error, stack) {
      throwMappedBridgeError(error, stack);
    }
  }

  @override
  Future<ActionResult> bhpanUpload({
    required String parent,
    required String path,
    required String name,
  }) async {
    final transfer = BridgeBhpanTransfer();
    try {
      final receipt = await _client.bhpanUpload(
        parent: parent,
        path: path,
        name: name,
        transfer: transfer,
      );
      return mapBhpanReceiptResult(receipt);
    } on Object catch (error, stack) {
      throwMappedBridgeError(error, stack);
    } finally {
      transfer.dispose();
    }
  }

  @override
  Future<void> setCourseHubLink({
    required String term,
    required String courseId,
    required bool linked,
  }) async {
    final cache = _cache;
    if (cache == null) return;
    try {
      await cache.setJudgeLink(term: term, courseId: courseId, linked: linked);
    } on Object catch (error, stack) {
      throwMappedBridgeError(error, stack);
    }
  }
}
