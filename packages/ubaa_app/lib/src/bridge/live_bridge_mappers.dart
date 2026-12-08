import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_domain/ubaa_domain.dart';

import '../controller/error_mapper.dart' show UbaaErrorMapper;
import 'bridge_adapter.dart';
import 'features/academic/projection.dart';
import 'features/schedule/projection.dart';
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
  BridgeEventKind.accountInvalidated => AccountInvalidatedEvent(
    reason: event.reason ?? 'account_invalidated',
  ),
};

BootstrapData mapBootstrapSnapshot(
  BridgeBootstrapSnapshot snapshot, {
  DateTime? fetchedAt,
  String accountId = '',
}) {
  final now = fetchedAt ?? DateTime.now();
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
    final details = today.classes
        .map(bridgeTodayDetail)
        .toList(growable: false);
    todayResult = !today.complete
        ? FeatureResult.partial(
            error: const UiError(
              code: UbaaErrorCode.upstreamUnavailable,
              title: "课表不完整",
              message: "今日课表只读取到部分数据。",
              retryable: true,
            ),
            details: details,
            evidence: evidence,
          )
        : details.isEmpty
        ? FeatureResult.empty(evidence: evidence)
        : FeatureResult.success(
            summary: '${details.length}门今日课程',
            details: details,
            evidence: evidence,
          );
  }
  final week = snapshot.weekSchedule;
  final weekResult = week == null
      ? null
      : _mapWeeklySchedule(week, persistedAt, accountId: accountId);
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
    homeTodos: List<HomeTodo>.unmodifiable(
      snapshot.homeTodos.map((item) => _mapHomeTodoPreview(item, now)),
    ),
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
  BridgeWeeklySchedule week,
  DateTime now, {
  String accountId = '',
}) {
  final details = <FeatureDetail>[
    for (final course in week.arrangedList)
      bridgeMapScheduleCourseDetail(course),
  ];
  final overview = bridgeScheduleOverview(week, details);
  final evidence = DataEvidence(
    origin: DataOrigin.persisted,
    fetchedAt: now,
    complete: true,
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

HomeTodo _mapHomeTodoPreview(BridgeHomeTodoPreviewItem item, DateTime now) {
  final dueTime = item.dueAt == null
      ? null
      : DateTime.tryParse(item.dueAt!)?.toLocal();
  final feature = switch (item.source) {
    BridgeHomeTodoSource.user => FeatureId.schedule,
    BridgeHomeTodoSource.spoc => FeatureId.spoc,
    BridgeHomeTodoSource.judge => FeatureId.judge,
    BridgeHomeTodoSource.evaluation => FeatureId.evaluation,
  };
  final timeLabel = dueTime == null
      ? (item.source == BridgeHomeTodoSource.user ? '无日期' : '')
      : '${dueTime.month}月${dueTime.day}日 '
            '${dueTime.hour.toString().padLeft(2, '0')}:'
            '${dueTime.minute.toString().padLeft(2, '0')} 截止';
  return HomeTodo(
    id: item.id,
    feature: feature,
    title: item.title,
    subtitle: item.subtitle ?? '',
    statusLabel: item.completed
        ? '已完成'
        : (item.source == BridgeHomeTodoSource.user ? '待办' : ''),
    timeLabel: timeLabel,
    sortTime: dueTime ?? DateTime.utc(9999),
    navigation: _homeTodoPreviewNavigation(item),
    deadline: dueTime,
    localKind: item.source == BridgeHomeTodoSource.user
        ? AgendaKind.task
        : null,
  );
}

FeatureReadNavigation? _homeTodoPreviewNavigation(
  BridgeHomeTodoPreviewItem item,
) => switch (item.source) {
  BridgeHomeTodoSource.user => null,
  BridgeHomeTodoSource.spoc => _spocPreviewNav(item.id),
  BridgeHomeTodoSource.judge => _judgePreviewNav(item.id),
  BridgeHomeTodoSource.evaluation => const FeatureReadNavigation(
    feature: FeatureId.evaluation,
    query: FeatureQuery(view: FeatureQueryView.evaluationPending),
  ),
};

FeatureReadNavigation _spocPreviewNav(String rawId) {
  final id = rawId.startsWith('spoc:') ? rawId.substring(5).trim() : '';
  return FeatureReadNavigation(
    feature: FeatureId.spoc,
    query: id.isEmpty
        ? const FeatureQuery()
        : FeatureQuery(view: FeatureQueryView.spocDetail, assignmentId: id),
  );
}

FeatureReadNavigation _judgePreviewNav(String rawId) {
  final rest = rawId.startsWith('judge:') ? rawId.substring(6) : '';
  final split = rest.indexOf(':');
  if (split <= 0 || split >= rest.length - 1) {
    return const FeatureReadNavigation(
      feature: FeatureId.judge,
      query: FeatureQuery(),
    );
  }
  final courseId = rest.substring(0, split).trim();
  final assignmentId = rest.substring(split + 1).trim();
  if (courseId.isEmpty || assignmentId.isEmpty) {
    return const FeatureReadNavigation(
      feature: FeatureId.judge,
      query: FeatureQuery(),
    );
  }
  return FeatureReadNavigation(
    feature: FeatureId.judge,
    query: FeatureQuery(
      view: FeatureQueryView.judgeDetail,
      courseId: courseId,
      assignmentId: assignmentId,
    ),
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
