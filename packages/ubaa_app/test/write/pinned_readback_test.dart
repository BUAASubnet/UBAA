import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_bindings/src/rust/frb_generated.dart' show RustLibApi;
import 'package:ubaa_domain/ubaa_domain.dart';

import '../support/bridge/recording_client.dart';
import '../support/controller/clock_accounts.dart';

void main() {
  setUpAll(() => RustLib.initMock(api: _ReadbackApi()));

  test('图书馆专用回读绕过已打开的离线库并保留原页参数', () async {
    final client = _ReadbackClient(
      route: BridgeConnectionMode.webVpn,
      readFails: false,
      unknown: false,
      errorRoute: null,
    );
    final controller = AppController(
      backend: BridgeBackend(client, configDirectory: '/synthetic'),
      localAccountStore: ClockAccounts(),
    );
    addTearDown(controller.dispose);
    await controller.initialize();
    await controller.recoverSession(refreshHomeAfter: false);
    expect(controller.sessionRecoveryStatus, SessionRecoveryStatus.ready);
    client.calls.clear();

    const query = FeatureQuery(
      view: FeatureQueryView.libbookBookings,
      page: 2,
      size: 7,
    );
    await controller.refreshAfterWrite(
      WriteOperation.libbookCancelBooking,
      query,
    );

    expect(client.calls.where((call) => call.startsWith('libbookBookings')), [
      'libbookBookings:page=2,limit=7',
    ]);
    final snapshot = controller.snapshots[FeatureId.libbook]!;
    expect(snapshot.status, FeatureLoadStatus.success);
    expect(snapshot.pagination?.page, 2);
    expect(snapshot.pagination?.size, 7);
    expect(snapshot.resolvedRoute, ConnectionMode.webvpn);
  });

  for (final (operation, feature, route, page, size, prepare, query) in [
    (
      BridgeWriteOperation.libbookReserve,
      FeatureId.libbook,
      BridgeConnectionMode.direct,
      1,
      20,
      _prepareLibbookReserve,
      null,
    ),
    (
      BridgeWriteOperation.libbookCancelBooking,
      FeatureId.libbook,
      BridgeConnectionMode.webVpn,
      3,
      12,
      _prepareLibbookCancel,
      null,
    ),
    (
      BridgeWriteOperation.cgyySubmitReservation,
      FeatureId.cgyy,
      BridgeConnectionMode.webVpn,
      0,
      20,
      _prepareCgyyReserve,
      null,
    ),
    (
      BridgeWriteOperation.cgyySubmitReservation,
      FeatureId.cgyy,
      BridgeConnectionMode.direct,
      2,
      15,
      _prepareCgyyReserve,
      const FeatureQuery(view: FeatureQueryView.cgyyOrders, page: 2, size: 15),
    ),
    (
      BridgeWriteOperation.hangzhouCgyySubmitReservation,
      FeatureId.hangzhouCgyy,
      BridgeConnectionMode.direct,
      0,
      20,
      _prepareHangzhouCgyyReserve,
      null,
    ),
    (
      BridgeWriteOperation.hangzhouCgyyCancelOrder,
      FeatureId.hangzhouCgyy,
      BridgeConnectionMode.direct,
      1,
      10,
      _prepareHangzhouCgyyCancel,
      const FeatureQuery(view: FeatureQueryView.cgyyOrders, page: 1, size: 10),
    ),
  ]) {
    final intentRoute = route == BridgeConnectionMode.direct
        ? ConnectionMode.direct
        : ConnectionMode.webvpn;
    for (final (label, unknown, readFails, errorHasRoute) in [
      ('提交成功', false, false, false),
      ('提交成功且回读失败', false, true, false),
      ('结果未知', true, false, true),
      ('结果未知且回读失败', true, true, true),
      if (operation == BridgeWriteOperation.libbookReserve)
        ('结果未知且错误没有带路线', true, false, false),
    ]) {
      test('${operation.name} 第 $page 页 $label，确认后仅回读原路线和指定页', () async {
        final cached =
            unknown && operation == BridgeWriteOperation.libbookCancelBooking;
        final client =
            _ReadbackClient(
                route: route,
                readFails: readFails,
                unknown: unknown,
                errorRoute: errorHasRoute ? route : null,
              )
              ..commitResult = BridgeWriteCommitResult(
                operation: operation,
                success: true,
                message: '提交响应',
                outcomeUnknown: false,
                resolvedRoute: route,
                cgyyReceipt:
                    operation == BridgeWriteOperation.cgyySubmitReservation
                    ? const BridgeCgyyReservationReceipt(
                        orderId: 42,
                        venueSiteId: 7,
                        reservationDate: '2026-09-04',
                        orderStatus: 1,
                      )
                    : null,
              );
        final controller = AppController(
          backend: BridgeBackend(
            client,
            configDirectory: cached ? '/synthetic' : null,
          ),
          localAccountStore: cached ? ClockAccounts() : null,
        );
        addTearDown(controller.dispose);
        await controller.initialize();
        expect(controller.phase, AppPhase.home);
        if (cached) {
          await controller.recoverSession(refreshHomeAfter: false);
          expect(controller.sessionRecoveryStatus, SessionRecoveryStatus.ready);
        }
        final intent = await prepare(controller);
        expect(intent.resolvedRoute, intentRoute);
        final writes = controller.writeCoordinator;
        writes.setIntent(
          query == null ? intent : intent.withReadbackQuery(query),
        );

        // 缓存提交会另行排队普通刷新。切后台只推迟这次刷新，保留写后固定路线回读。
        if (cached) controller.setAppForeground(false);
        final outcome = await writes.confirmForUi();

        final method = switch (feature) {
          FeatureId.libbook => 'libbookBookingsOnRoute',
          FeatureId.hangzhouCgyy => 'hangzhouCgyyOrdersOnRoute',
          _ => 'cgyyOrdersOnRoute',
        };
        if (unknown) {
          expect(outcome?.result, isNull);
          expect(outcome?.error?.code, UbaaErrorCode.outcomeUnknown);
          expect(outcome?.error?.kind, UbaaErrorKind.upstream);
          expect(
            outcome?.error?.resolvedRoute,
            errorHasRoute ? intentRoute : null,
          );
          expect(outcome?.message, allOf(contains('刷新后查看'), contains('勿重复提交')));
        } else {
          expect(outcome?.result?.success, isTrue);
          expect(outcome?.result?.outcomeUnknown, isFalse);
        }
        expect(await writes.confirmForUi(), isNull);
        expect(
          client.calls.where(
            (call) =>
                call.startsWith('commitWrite') ||
                call.startsWith('libbookBookings') ||
                call.startsWith('cgyyOrders') ||
                call.startsWith('hangzhouCgyyOrders'),
          ),
          [
            '${cached ? 'commitWriteCached' : 'commitWrite'}:intentId=${intent.intentId}',
            '$method:route=${route.name},page=$page,size=$size',
          ],
        );
        expect(
          controller.snapshots[feature]?.status,
          readFails
              ? FeatureLoadStatus.failure
              : (feature == FeatureId.cgyy ||
                        feature == FeatureId.hangzhouCgyy) &&
                    page == 0
              ? FeatureLoadStatus.success
              : FeatureLoadStatus.empty,
        );
        if (feature == FeatureId.cgyy && !unknown) {
          expect(outcome?.cgyyReceiptVerified, !readFails && page == 0);
        }
      });
    }
  }

  test('SPOC 作业结果未知时仍触发 list 刷新', () async {
    final refreshed = <(WriteOperation, FeatureQuery?)>[];
    final verifier = WriteReceiptVerifier(
      refreshAfterWrite: (op, query) async => refreshed.add((op, query)),
    );
    const query = FeatureQuery(view: FeatureQueryView.summary);
    final intent = WriteIntent(
      intentId: 'spoc-unknown-1',
      operation: WriteOperation.spocSubmitAssignment,
      targetSummary: '提交 SPOC 作业',
      resolvedRoute: ConnectionMode.direct,
      warnings: const [],
      expiresAt: DateTime.utc(2027),
      requestDigest: 'digest',
      readbackQuery: query,
    );
    await verifier.complete(
      intent,
      error: const UiError(
        code: UbaaErrorCode.outcomeUnknown,
        title: '结果未知',
        message: '提交结果未知',
      ),
      isCurrent: () => true,
    );
    expect(refreshed, [(WriteOperation.spocSubmitAssignment, query)]);
  });
}

Future<WriteIntent> _prepareLibbookReserve(AppController controller) =>
    controller.prepareLibbookReserveWrite(
      const LibbookReserveAction(
        areaId: 'test-area',
        seatId: 'test-seat',
        day: '2026-09-04',
        segment: '1',
        startTime: '08:00',
        endTime: '10:00',
        eligibility: ActionEligibility.allowed,
      ),
    );

Future<WriteIntent> _prepareLibbookCancel(AppController controller) =>
    controller.prepareLibbookCancelWrite(
      const LibbookCancelAction(
        bookingId: 'test-booking',
        page: 3,
        limit: 12,
        eligibility: ActionEligibility.allowed,
      ),
    );

Future<WriteIntent> _prepareCgyyReserve(AppController controller) =>
    controller.prepareCgyySubmitWrite(
      const CgyySubmitInput(
        actions: [
          CgyyReserveAction(
            venueSiteId: 7,
            reservationDate: '2026-09-04',
            spaceId: 8,
            timeId: 9,
            venueSpaceGroupId: 10,
            timeOrdinal: 0,
            eligibility: ActionEligibility.allowed,
          ),
        ],
        phone: '10000000000',
        theme: '课程讨论',
        purposeType: 2,
        joinerNum: 3,
        activityContent: '公开活动摘要',
        joiners: '参与人占位',
        isPhilosophySocialSciences: false,
        isOffSchoolJoiner: false,
      ),
    );

Future<WriteIntent> _prepareHangzhouCgyyReserve(AppController controller) =>
    controller.prepareHangzhouCgyySubmitWrite(
      const HangzhouCgyySubmitInput(
        actions: [
          CgyyReserveAction(
            venueSiteId: 7,
            reservationDate: '2026-09-04',
            spaceId: 8,
            timeId: 9,
            venueSpaceGroupId: 10,
            timeOrdinal: 0,
            eligibility: ActionEligibility.allowed,
          ),
        ],
        phone: '10000000000',
        challengeId: 'challenge-1',
        sliderOffsetX: 120,
        tapX: 100,
        tapY: 200,
      ),
    );

Future<WriteIntent> _prepareHangzhouCgyyCancel(AppController controller) =>
    controller.prepareHangzhouCgyyCancelWrite(
      const HangzhouCgyyCancelAction(
        orderId: 42,
        eligibility: ActionEligibility.allowed,
      ),
      '行程变更',
    );

class _ReadbackClient extends FixtureCharacterizationBridgeClient {
  _ReadbackClient({
    required this.route,
    required this.readFails,
    required this.unknown,
    required this.errorRoute,
  });

  final BridgeConnectionMode route;
  final bool readFails, unknown;
  final BridgeConnectionMode? errorRoute;

  BridgeError get _unknownError => BridgeError(
    code: BridgeErrorCode.outcomeUnknown,
    kind: BridgeErrorKind.upstream,
    retryable: false,
    message: '合成发送后结果未知',
    resolvedRoute: errorRoute,
  );

  @override
  dynamic noSuchMethod(Invocation invocation) {
    final result = super.noSuchMethod(invocation);
    if (result is! Future<BridgeWriteIntent>) return result;
    return result.then(
      (intent) => BridgeWriteIntent(
        intentId: intent.intentId,
        operation: intent.operation,
        targetSummary: intent.targetSummary,
        resolvedRoute: route,
        warnings: intent.warnings,
        expiresAt: intent.expiresAt,
        requestDigest: intent.requestDigest,
      ),
    );
  }

  @override
  Future<BridgeWriteCommitResult> commitWrite({
    required String intentId,
  }) async {
    calls.add('commitWrite:intentId=$intentId');
    if (unknown) throw _unknownError;
    return commitResult;
  }

  @override
  Future<BridgeCachedWriteCommit> commitWriteCached({
    required BridgeOfflineCache cache,
    required String intentId,
  }) async {
    expect(cache, isA<_ReadbackCache>());
    calls.add('commitWriteCached:intentId=$intentId');
    return BridgeCachedWriteCommit(error: _unknownError);
  }

  @override
  Future<BridgeRequiredSession> recoverRequiredSessionControlled({
    required BridgeRecoveryFeature feature,
    required BridgeRequiredRecoveryControl control,
  }) async => BridgeRequiredSession(
    route: route,
    profile: const BridgeUserProfile(username: 'fixture-user'),
  );

  @override
  Future<BridgeRoutedUserProfile> userInfo() async =>
      const BridgeRoutedUserProfile(
        data: BridgeUserProfile(username: 'fixture-user', name: '测试用户'),
        route: fixtureWebVpnRoute,
      );

  @override
  Future<BridgePinnedLibbookBookings> libbookBookingsOnRoute({
    required BridgeConnectionMode route,
    required int page,
    required int limit,
  }) async {
    calls.add(
      'libbookBookingsOnRoute:route=${route.name},page=$page,size=$limit',
    );
    if (readFails) throw _readError;
    return BridgePinnedLibbookBookings(
      data: BridgeLibBookBookingsPage(
        bookings: const [],
        page: page,
        limit: limit,
        total: 0,
      ),
      pinnedRoute: route,
    );
  }

  @override
  Future<BridgeCallerPinnedCgyyOrders> cgyyOrdersOnRoute({
    required BridgeConnectionMode route,
    required int page,
    required int size,
  }) async {
    calls.add('cgyyOrdersOnRoute:route=${route.name},page=$page,size=$size');
    if (readFails) throw _readError;
    return BridgeCallerPinnedCgyyOrders(
      data: BridgeCgyyOrdersPage(
        content: page == 0
            ? const [
                BridgeCgyyOrder(
                  id: 42,
                  orderStatus: 1,
                  checkStatus: 2,
                  cancelEligibility: BridgeActionEligibility.denied,
                ),
              ]
            : const [],
        totalElements: 1,
        totalPages: 1,
        size: size,
        number: page,
      ),
      pinnedRoute: route,
    );
  }

  @override
  Future<BridgeCallerPinnedCgyyOrders> hangzhouCgyyOrdersOnRoute({
    required BridgeConnectionMode route,
    required int page,
    required int size,
  }) async {
    calls.add(
      'hangzhouCgyyOrdersOnRoute:route=${route.name},page=$page,size=$size',
    );
    if (readFails) throw _readError;
    return BridgeCallerPinnedCgyyOrders(
      data: BridgeCgyyOrdersPage(
        content: page == 0
            ? const [
                BridgeCgyyOrder(
                  id: 42,
                  orderStatus: 1,
                  checkStatus: 2,
                  cancelEligibility: BridgeActionEligibility.denied,
                ),
              ]
            : const [],
        totalElements: 1,
        totalPages: 1,
        size: size,
        number: page,
      ),
      pinnedRoute: route,
    );
  }
}

const _readError = BridgeError(
  code: BridgeErrorCode.upstreamUnavailable,
  kind: BridgeErrorKind.upstream,
  retryable: true,
  message: '只读请求失败',
);

class _ReadbackApi implements RustLibApi {
  @override
  Future<BridgeOfflineCache> crateApiOfflineBridgeOfflineCacheOpen({
    required String configDir,
    required String accountId,
    required String expectedIdentity,
    required List<int> key,
  }) async => _ReadbackCache();

  @override
  BridgeRequiredRecoveryControl
  crateApiRecoveryControlBridgeRequiredRecoveryControlNew({
    required int timeoutMillis,
  }) => _RecoveryControl();

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _RecoveryControl implements BridgeRequiredRecoveryControl {
  @override
  void cancel() {}
  @override
  void dispose() {}
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _ReadbackCache implements BridgeOfflineCache {
  @override
  Future<void> activate() async {}
  @override
  Future<void> deactivate() async {}
  @override
  Future<void> close() async {}
  @override
  void dispose() {}
  @override
  Future<List<BridgeWriteReadbackHint>> writeReadbackHints() async => [];
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
