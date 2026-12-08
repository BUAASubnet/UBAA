import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_domain/ubaa_domain.dart';

import '../controller/error_mapper.dart' show UbaaErrorMapper;
import 'agenda/school.dart' show fromAgendaSource;
import 'bridge_adapter.dart';
import 'features/academic/projection.dart';
import 'features/schedule/projection.dart';
import 'features/schedule/today_result.dart';
import 'home/agenda_projection.dart';
import 'support/mapping.dart';

AppBridgeEvent mapBridgeEvent(BridgeEvent event) => switch (event.kind) {
  BridgeEventKind.resourceNeedsRefresh => ResourceNeedsRefreshEvent(
    event.resource ?? '',
    mutationSeq: event.mutationSeq?.toInt(),
  ),
  BridgeEventKind.resourceUpdated => ResourceUpdatedEvent(
    resource: event.resource ?? '',
    scopeKey: event.scopeKey,
    mutationSeq: event.mutationSeq?.toInt() ?? 0,
    batchFinal: event.batchFinal ?? true,
  ),
  BridgeEventKind.requestL0BCredential => RequestL0bCredentialEvent(
    requestId: event.requestId ?? '',
  ),
  BridgeEventKind.authNeedsInteraction => AuthNeedsInteractionEvent(
    reason: event.reason,
  ),
  BridgeEventKind.sessionChanged => SessionChangedEvent(
    route: event.route == null ? null : bridgeToConnectionMode(event.route!),
    authenticated: event.authenticated ?? false,
  ),
  BridgeEventKind.scheduleImportProgress => ScheduleImportProgressEvent(
    term: event.scheduleImport!.term,
    completedWeeks: event.scheduleImport!.completedWeeks,
    totalWeeks: event.scheduleImport!.totalWeeks,
  ),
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
      fetchedAt: DateTime.fromMillisecondsSinceEpoch(
        today.fetchedAt.toInt() * 1000,
      ),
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
            snapshot.campusProfile!.fetchedAt.toInt() * 1000,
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
    mutationSeq: snapshot.mutationSeq.toInt(),
    agendaChangeFingerprint: snapshot.agendaChangeFingerprint
        .toSigned(64)
        .toInt(),
    accountEpoch: snapshot.accountEpoch.toInt(),
    fetchedAt: persistedAt,
  );
}

FeatureResult _mapWeeklySchedule(
  BridgeBootstrapWeekSchedule observation, {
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
      observation.fetchedAt.toInt() * 1000,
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
  BridgeActionResult raw,
) => ActionResult(
  operation: operation,
  success: raw.success,
  message: raw.message,
  resolvedRoute: raw.resolvedRoute == null
      ? null
      : bridgeToConnectionMode(raw.resolvedRoute!),
  cgyyReceipt: raw.cgyyReceipt == null
      ? null
      : CgyyReservationReceipt(
          orderId: raw.cgyyReceipt!.orderId,
          venueSiteId: raw.cgyyReceipt!.venueSiteId,
          reservationDate: raw.cgyyReceipt!.reservationDate,
          orderStatus: raw.cgyyReceipt!.orderStatus,
        ),
  hangzhouReceipt: raw.hangzhouReceipt == null
      ? null
      : HangzhouCgyyReservationReceipt(
          orderId: raw.hangzhouReceipt!.orderId.toInt(),
          tradeNo: raw.hangzhouReceipt!.tradeNo,
          reservationStartDate: raw.hangzhouReceipt!.reservationStartDate,
          reservationEndDate: raw.hangzhouReceipt!.reservationEndDate,
        ),
  ygdkReceipt: raw.ygdkReceipt == null
      ? null
      : YgdkSubmitReceipt(recordId: raw.ygdkReceipt!.recordId),
  evaluationResult: raw.evaluationResult == null
      ? null
      : _mapEvaluationBatch(raw.evaluationResult!),
  spocReceipt: raw.spocReceipt == null
      ? null
      : SpocSubmitReceipt(
          fileId: raw.spocReceipt!.fileId,
          fileName: raw.spocReceipt!.fileName,
          submittedAt: raw.spocReceipt!.submittedAt,
        ),
);

EvaluationBatchResult _mapEvaluationBatch(BridgeEvaluationBatchResult raw) =>
    EvaluationBatchResult(
      success: raw.success,
      outcomeUnknown: raw.outcomeUnknown,
      stoppedForUpdate: raw.stoppedForUpdate,
      items: List<EvaluationCourseResult>.unmodifiable(
        raw.items.map(
          (item) => EvaluationCourseResult(
            target: EvaluationSubmitTarget(
              rwid: item.target.rwid,
              wjid: item.target.wjid,
              kcdm: item.target.kcdm,
              bpdm: item.target.bpdm,
            ),
            courseName: item.courseName,
            outcome: switch (item.outcome) {
              BridgeEvaluationCourseOutcome.success =>
                EvaluationCourseOutcome.success,
              BridgeEvaluationCourseOutcome.failure =>
                EvaluationCourseOutcome.failure,
              BridgeEvaluationCourseOutcome.outcomeUnknown =>
                EvaluationCourseOutcome.outcomeUnknown,
              BridgeEvaluationCourseOutcome.unattempted =>
                EvaluationCourseOutcome.unattempted,
            },
            message: item.message,
          ),
        ),
      ),
    );

AccountScope mapBridgeAccountScope(BridgeAccountScope raw) => AccountScope(
  academic: switch (raw.academic) {
    BridgeStudentKind.undergraduate => StudentKind.undergraduate,
    BridgeStudentKind.graduate => StudentKind.graduate,
    null => null,
  },
  detectedCampus: switch (raw.detectedCampus) {
    BridgeCampusArea.beijing => CampusArea.beijing,
    BridgeCampusArea.hangzhou => CampusArea.hangzhou,
    null => null,
  },
  campusPreference: switch (raw.campusPreference) {
    BridgeCampusPreference.auto => CampusPreference.auto,
    BridgeCampusPreference.beijing => CampusPreference.beijing,
    BridgeCampusPreference.hangzhou => CampusPreference.hangzhou,
  },
);

InitializationFailure mapBridgeInitFailure(BridgeInitializationFailure f) =>
    switch (f) {
      BridgeInitializationFailure.configuration =>
        InitializationFailure.configuration,
      BridgeInitializationFailure.session => InitializationFailure.session,
      BridgeInitializationFailure.resourceBusy =>
        InitializationFailure.resourceBusy,
      BridgeInitializationFailure.componentUnavailable =>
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
    m.fetchedAt.toInt() * 1000,
    isUtc: true,
  );
  if (m.value case final val?) {
    return CampusMetricValue(
      CampusAmount(value: val.value, unit: val.unit),
      fetchedAt: fetchedAt,
    );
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
    m.fetchedAt.toInt() * 1000,
    isUtc: true,
  );
  if (m.value case final val?) {
    return CampusMetricValue(val.toInt(), fetchedAt: fetchedAt);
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
