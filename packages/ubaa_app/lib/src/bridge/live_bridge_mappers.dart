import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart'
    show PanicException;
import 'package:ubaa_bindings/ubaa_bindings.dart'
    as rust
    show InitializationFailure;
import 'package:ubaa_bindings/ubaa_bindings.dart' hide InitializationFailure;
import 'package:ubaa_app/domain.dart';

import '../controller/error_mapper.dart' show UbaaErrorMapper;
import 'agenda/school.dart' show fromAgendaSource;
import 'bridge_adapter.dart';
import 'bridge_exceptions.dart' show BackendException;
import 'features/academic/projection.dart';
import 'features/schedule/projection.dart';
import 'features/schedule/today_result.dart';
import 'home/agenda_projection.dart';
import 'support/mapping.dart';

AppBridgeEvent mapBridgeEvent(BridgeEvent event) => switch (event.kind) {
  BridgeEventKind.resourceNeedsRefresh => ResourceNeedsRefreshEvent(
    event.resource ?? '',
    mutationSeq: event.mutationSeq,
  ),
  BridgeEventKind.resourceUpdated => ResourceUpdatedEvent(
    resource: event.resource ?? '',
    scopeKey: event.scopeKey,
    mutationSeq: event.mutationSeq ?? 0,
    batchFinal: event.batchFinal ?? true,
  ),
  BridgeEventKind.requestL0BCredential => RequestL0bCredentialEvent(
    requestId: event.requestId ?? '',
  ),
  BridgeEventKind.authNeedsInteraction => AuthNeedsInteractionEvent(
    reason: event.reason,
  ),
  BridgeEventKind.sessionChanged => SessionChangedEvent(
    route: event.route,
    authenticated: event.authenticated ?? false,
  ),
  BridgeEventKind.scheduleImportProgress => switch (event.scheduleImport) {
    final progress? => ScheduleImportProgressEvent(
      term: progress.term,
      completedWeeks: progress.completedWeeks,
      totalWeeks: progress.totalWeeks,
    ),
    null => throw const BackendException(
      UbaaErrorCode.internalError,
      kind: UbaaErrorKind.internal,
      retryable: false,
    ),
  },
  BridgeEventKind.accountInvalidated => AccountInvalidatedEvent(
    reason: event.reason ?? 'account_invalidated',
  ),
};

BootstrapData mapBootstrapSnapshot(
  BridgeBootstrapSnapshot snapshot, {
  DateTime? fetchedAt,
  String accountId = '',
}) {
  final now = snapshot.projectedAt == null
      ? fetchedAt ?? DateTime.now()
      : DateTime.parse(snapshot.projectedAt!.rfc3339);
  final home = bridgeHomeTodoProjection(
    snapshot.homeTodos,
    HomeTodoRequest(snapshots: const {}, now: now, accountId: accountId),
    overlayFailure: snapshot.overlayFailure == null
        ? null
        : bridgeAgendaFailure(snapshot.overlayFailure!),
  );
  final persistedAt = fetchedAt ?? DateTime.fromMillisecondsSinceEpoch(0);
  final today = snapshot.todaySchedule;
  FeatureResult? todayResult;
  if (today != null) {
    final evidence = DataEvidence(
      origin: DataOrigin.persisted,
      fetchedAt: DateTime.fromMillisecondsSinceEpoch(today.fetchedAt * 1000),
      complete: today.complete,
      savedForOffline: true,
      accountId: accountId,
      scopeDate: today.date,
    );
    todayResult = bridgeTodayResult(today.classes, evidence: evidence);
  }
  final week = snapshot.weekSchedule;
  final weekResult = week == null
      ? null
      : _mapWeeklySchedule(week, accountId: accountId);
  final masked = snapshot.maskedProfile == null
      ? null
      : bridgeProfileSummary(
          snapshot.maskedProfile!,
          allowSchoolIdIdentity: true,
        );
  final display = snapshot.displayProfile == null
      ? null
      : bridgeProfileSummary(
          snapshot.displayProfile!,
          allowSchoolIdIdentity: true,
        );
  final campus = snapshot.campusProfile == null
      ? null
      : PortalIdentity(
          identity: snapshot.campusProfile!.identity,
          department: snapshot.campusProfile!.department,
          fetchedAt: DateTime.fromMillisecondsSinceEpoch(
            snapshot.campusProfile!.fetchedAt * 1000,
          ),
        );
  return BootstrapData(
    todaySchedule: todayResult,
    weekSchedule: weekResult,
    homeTodos: home.todos,
    homeOverlayFailure: home.overlayFailure,
    homeSources: List.unmodifiable(snapshot.homeSources.map(fromAgendaSource)),
    maskedProfile: masked,
    displayProfile: display,
    campusProfile: campus,
    mutationSeq: snapshot.mutationSeq,
    accountEpoch: snapshot.accountEpoch,
    fetchedAt: persistedAt,
  );
}

FeatureResult _mapWeeklySchedule(
  CachedWeekSchedule observation, {
  String accountId = '',
}) {
  final week = observation.schedule;
  final details = <FeatureDetail>[
    for (final course in week.arrangedList)
      bridgeMapScheduleCourseDetail(course),
  ];
  final overview = bridgeScheduleOverview(week, details);
  final evidence = DataEvidence(
    origin: DataOrigin.persisted,
    fetchedAt: DateTime.fromMillisecondsSinceEpoch(
      observation.fetchedAt * 1000,
    ),
    complete: observation.complete,
    savedForOffline: true,
    accountId: accountId,
  );
  return details.isEmpty
      ? FeatureResult.empty(overview: overview, evidence: evidence)
      : FeatureResult.success(
          summary: '${details.length}门课程',
          overview: overview,
          details: details,
          evidence: evidence,
        );
}

ActionResult mapBridgeActionResult(
  WriteOperation operation,
  BridgeActionResult raw, {
  CgyyReservationReceipt? cgyyReceipt,
  HangzhouCgyyReservationReceipt? hangzhouReceipt,
  YgdkSubmitReceipt? ygdkReceipt,
  EvaluationBatchResult? evaluationResult,
  SpocSubmitReceipt? spocReceipt,
}) => ActionResult(
  operation: operation,
  success: raw.success,
  message: raw.message,
  resolvedRoute: raw.resolvedRoute,
  cgyyReceipt: cgyyReceipt,
  hangzhouReceipt: hangzhouReceipt,
  ygdkReceipt: ygdkReceipt,
  evaluationResult: evaluationResult,
  spocReceipt: spocReceipt,
);

InitializationFailure mapBridgeInitFailure(rust.InitializationFailure f) =>
    switch (f) {
      rust.InitializationFailure.configuration =>
        InitializationFailure.configuration,
      rust.InitializationFailure.session => InitializationFailure.session,
      rust.InitializationFailure.resourceBusy =>
        InitializationFailure.resourceBusy,
      rust.InitializationFailure.componentUnavailable =>
        InitializationFailure.componentUnavailable,
    };

CampusMetrics mapBridgeCampusMetrics(BridgeCampusMetrics raw) => CampusMetrics(
  networkBalance: _amountMetric(raw.networkBalance),
  cardBalance: _amountMetric(raw.cardBalance),
  unreadMail: _countMetric(raw.unreadMail),
  borrowedBooks: _countMetric(raw.borrowedBooks),
  cloudStorageRemaining: _amountMetric(raw.cloudStorageRemaining),
);

CampusMetric<CampusAmount>? _amountMetric(BridgeCampusAmountMetric m) {
  final fetchedAt = DateTime.fromMillisecondsSinceEpoch(
    m.fetchedAt * 1000,
    isUtc: true,
  );
  if (m.value case final val?) {
    return CampusMetricValue(val, fetchedAt: fetchedAt);
  }
  final failure = m.failure;
  if (failure == null) return null;
  return CampusMetricFailure(
    failure.message,
    fetchedAt: fetchedAt,
    error: UbaaErrorMapper.fromCode(bridgeTypedErrorCode(failure.code)),
  );
}

CampusMetric<int>? _countMetric(BridgeCampusCountMetric m) {
  final fetchedAt = DateTime.fromMillisecondsSinceEpoch(
    m.fetchedAt * 1000,
    isUtc: true,
  );
  if (m.value case final val?) {
    return CampusMetricValue(val, fetchedAt: fetchedAt);
  }
  final failure = m.failure;
  if (failure == null) return null;
  return CampusMetricFailure(
    failure.message,
    fetchedAt: fetchedAt,
    error: UbaaErrorMapper.fromCode(bridgeTypedErrorCode(failure.code)),
  );
}

Never throwMappedBridgeError(Object error, StackTrace stack) {
  if (error is PanicException) {
    Error.throwWithStackTrace(
      const BackendException(
        UbaaErrorCode.internalError,
        kind: UbaaErrorKind.internal,
        retryable: false,
      ),
      stack,
    );
  }
  if (error is BridgeError) {
    Error.throwWithStackTrace(bridgeMapError(error), stack);
  }
  if (error is BridgeInitializationError) {
    Error.throwWithStackTrace(
      InitializationException(mapBridgeInitFailure(error.failure)),
      stack,
    );
  }
  Error.throwWithStackTrace(error, stack);
}
