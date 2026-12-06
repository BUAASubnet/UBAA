import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_platform/ubaa_platform.dart';
import 'package:ubaa_app/src/contracts/backend.dart';
import 'package:ubaa_app/src/contracts/interactive_auth.dart';
import 'package:ubaa_app/src/contracts/progressive.dart';
import 'package:ubaa_app/src/controller/read_scheduler.dart';
import 'package:ubaa_app/src/contracts/query.dart';
import 'package:ubaa_app/src/contracts/routing.dart';
import 'package:ubaa_app/src/contracts/recovery.dart';
import 'package:ubaa_app/src/contracts/session_recovery.dart';
import 'package:ubaa_app/src/contracts/write.dart';
import 'package:ubaa_app/src/write/coordinator.dart';
import 'activity.dart';
import 'recovery_result.dart';
import 'models.dart' show ProgressiveScope, RecoveryRequest;
import 'types.dart' show AppPhase, SessionRecoveryStatus;

abstract class ControllerOperations extends ChangeNotifier {
  void internalSyncHome();
  bool get internalUsesWeeklyHomeSchedule;
  void internalDisposeHome();
  Future<void> internalFlushHomeProjection();
  Future<FeatureResult?> internalReadCachedHomeWeek(DateTime now);
  Future<FeatureResult?> internalReadCachedHomeDay(String date);
  Future<HomeTodoProjection> projectHomeTodos(HomeTodoRequest request);
  bool get homeTodoProjectionBlocked;
  Future<CacheUsageSummary> cacheUsage({required String accountId});
  Future<CacheClearOutcome> clearBusinessCache({required String accountId});
  SessionRecoveryStatus recoveryStatusFor(FeatureId feature);
  Future<bool> rebuildBackend();

  Future<void> recoverSession({
    FeatureId feature = FeatureId.schedule,
    bool refreshHomeAfter = true,
  });

  /// 首页变化检查只读取唯一标为当前的学期；缺失时不猜第一项。
  Future<GradeTermRead?> loadCurrentGrades({
    bool forceRefresh = false,
    bool background = false,
  });

  /// 学习页可在希冀首批交付后结束下拉，其余指定来源仍等待完整结果。
  Future<void> refreshHome({
    Iterable<FeatureId>? only,
    bool judgeFirstBatch = false,
  });

  /// 对支持 [FeatureQueryBackend] 的生产实现执行单领域筛选读取。
  Future<void> refreshFeatureQuery(FeatureId feature, FeatureQuery query);

  /// 提交已确认的一次性意图；不接受任意请求正文，也不自动重试。
  Future<WriteCommitResult> commitWrite(String intentId);

  /// 释放尚未确认的一次性意图；该操作不提交任何上游写请求。
  Future<void> discardWriteIntent(String intentId);

  /// 写入成功后仅刷新关联只读领域，用于结果核对；不会重试写请求。
  Future<void> refreshAfterWrite(
    WriteOperation operation, [
    FeatureQuery? readbackQuery,
  ]);

  /// 在研讨室订单刷新完成后，仅按公开订单编号匹配提交收据。
  ///
  /// 该方法不发起额外请求，调用方必须先等待 [refreshAfterWrite]；读取失败、
  /// 空结果或不匹配均返回 `false`，绝不把写入结果升级为已核对。
  Future<bool> matchesCgyyReceipt(CgyyReservationReceipt receipt);

  /// 在 intent 的实际路线上执行研讨室取消列表+详情双回读。
  Future<bool> verifyCgyyCancellation({
    required int orderId,
    required ConnectionMode expectedRoute,
  });

  /// 在 intent 的实际路线 best-effort 刷新阳光打卡概览与首页记录。
  ///
  /// 冻结来源没有提供记录与本次写入的严格关联规则，因此该方法不
  /// 接收收据也不返回核对结论，更不得将 OutcomeUnknown 升级为成功。
  Future<void> refreshYgdkAfterWrite({required ConnectionMode expectedRoute});

  /// 在 intent 的实际路线 best-effort 刷新评教课程。
  ///
  /// 该回读只更新 Evaluation 快照，不改写结果，也不会重试提交。
  Future<void> refreshEvaluationAfterWrite({
    required ConnectionMode expectedRoute,
  });
  Future<void> logout({
    bool clearSavedCredential = false,
    Future<void> Function()? clearLocalData,
  });

  void clearError();
  @internal
  void internalClearError();
  @internal
  bool internalRoutePolicyHasSession(
    RoutePolicy policy,
    List<ConnectionMode> activeRoutes,
  );
  @internal
  void internalApplyRouteSettings(BackendRouteSettings settings);
  @internal
  /// 读取路线设置，返回在提交结果时同步执行的状态更新。
  Future<VoidCallback?> internalReadRouteSettings();
  @internal
  Future<void> internalRefreshRouteSettings();
  @internal
  void internalSetPhase(AppPhase phase);
  @internal
  void internalNotify();
  @internal
  void internalNotifyWithoutHomeSync();
  @internal
  Future<void> internalDisposeBackendOnce(UbaaBackend backend);
  @internal
  Future<CgyyLockDisplaySession> internalOpenLockDisplay();
  @internal
  Future<void> internalRefreshHome({
    Iterable<FeatureId>? only,
    bool writeReadback = false,
    bool firstBatch = false,
    bool judgeFirstBatch = false,
  });
  @internal
  Future<void> internalWaitHomeSchoolCache();
  @internal
  /// 对支持 [FeatureQueryBackend] 的生产实现执行单领域筛选读取。
  ///
  /// 不支持查询的 fake backend 明确报 unsupported，不会在 Dart 端拼接请求。
  Future<void> internalRefreshFeatureQuery(
    FeatureId feature,
    FeatureQuery query, {
    bool writeReadback = false,
  });
  @internal
  FeatureReadContext internalBeginFeatureRead(
    FeatureId feature,
    int generation,
    FeatureQuery? query, {
    FeatureSnapshot? seed,
  });
  @internal
  int internalNextFeatureGeneration(FeatureId feature);

  @internal
  bool internalApplyFeatureResultIfCurrent(
    FeatureId feature,
    FeatureResult result,
    int generation,
    int lifecycleEpoch, {
    int? ygdkGeneration,
    FeatureReadContext? readContext,
    bool preservePreviousOnFailure = false,
  });
  @internal
  bool internalIsFeatureLoadCurrent(
    FeatureId feature,
    int generation,
    int lifecycleEpoch,
    int? ygdkGeneration,
  );
  @internal
  void internalResetFeatureSnapshots({bool advanceLifecycle = true});
  @internal
  Future<void>? internalPendingFeatureRead(
    FeatureId feature,
    FeatureQuery? query, {
    bool firstBatch = false,
    bool allowActiveFirstBatch = false,
  });
  @internal
  Future<FeatureResult> internalScheduleAuxiliaryRead(
    UbaaBackend backend,
    FeatureId feature,
    ReadPriority priority,
    bool Function() current,
    Future<FeatureResult> Function() operation, {
    ReadDemand? demand,
  });
  @internal
  bool internalCanRunScheduledRead(ReadPriority priority);
  @internal
  void internalPumpReadTasks();
  @internal
  void internalCancelSegmentedReadScopes(FeatureId feature);
  @internal
  Future<FeatureResult> internalReadScheduledFeature(
    FeatureId feature,
    FeatureQuery? query,
    ProgressiveScope scope, {
    required bool writeReadback,
    required void Function(FeatureReadBatch) onBatch,
  });
  @internal
  void internalPruneScheduleImports();
  @internal
  Future<void> internalSaveScheduleSemester(String term);
  @internal
  void internalCancelScheduleImport(String term);

  @internal
  String? get internalScheduleWidgetOwner;
  @internal
  Object get internalScheduleWidgetRevision;
  @internal
  Future<ScheduleWidgetSnapshot> internalReadScheduleWidgets(
    bool Function() publisherCurrent,
  );
  @internal
  bool get internalHasScheduledTargetRecovery;
  @internal
  bool get internalLegacyReadSessionBlocked;
  @internal
  bool get internalReadTransitionBlocked;
  @internal
  bool get internalTargetRecoveryOnly;

  @internal
  bool internalReadTargetNeedsRecovery(FeatureId feature);

  @internal
  Future<void> internalScheduleReadAuthentication(
    FeatureId feature,
    ReadPriority priority,
    bool Function() current, {
    bool force = false,
    ReadDemand? demand,
  });
  @internal
  Future<T> internalScheduledRead<T>(
    FeatureId feature,
    ReadPriority priority,
    bool Function() current,
    Future<T> Function() operation, {
    void Function(T)? discard,
    bool writeReadback = false,
    ReadDemand? demand,
  });
  @internal
  void internalInvalidateReadPlansAfterLogin(RecoveryRequest request);
  @internal
  Future<void> internalRefreshAfterWrite(
    WriteOperation operation, [
    FeatureQuery? readbackQuery,
  ]);
  @internal
  Future<FeatureResult> internalLoadAcademicTerms({
    FeatureId feature = FeatureId.schedule,
    required bool forceRefresh,
    ReadPriority priority = ReadPriority.interactive,
  });

  @internal
  FeatureResult internalAcademicTermsConflict();

  @internal
  Future<FeatureResult> internalLoadAcademicWeeks(
    String term, {
    required bool forceRefresh,
    ReadPriority priority = ReadPriority.interactive,
    bool checkLocalCache = true,
  });

  @internal
  void internalOnAcademicWeeksLoaded();

  @internal
  Future<FeatureResult> internalLoadCgyyPurposes({required bool forceRefresh});

  @internal
  Future<FeatureResult> internalLoadHomeDaySchedule(
    String date, {
    required bool forceRefresh,
  });

  @internal
  Future<FeatureResult> internalLoadHomeSupplement(
    HomeSupplement source, {
    required bool forceRefresh,
  });

  @internal
  bool internalIsHomeDefaultCurrent(
    FeatureId feature,
    int generation,
    int lifecycle,
  );
  @internal
  void internalBeginHomeDefault(FeatureId feature, FeatureReadContext context);
  @internal
  void internalAcceptHomeDefault(
    FeatureId feature,
    FeatureResult result,
    FeatureReadContext? context,
  );
  @internal
  Future<FeatureResult>? internalReadSharedGradeQuery(FeatureQuery query);
  @internal
  Future<GradeTermRead?> internalLoadCurrentGrades({
    required bool forceRefresh,
    required ReadPriority priority,
  });
  @internal
  void internalRememberGradeResult(
    FeatureResult result,
    FeatureQuery? query, {
    bool fresh = true,
  });
  @internal
  FeatureResult? internalCachedGradeQuery(FeatureQuery query);

  @internal
  Future<FeatureResult> internalLoadGradeTerm(
    String term, {
    required bool forceRefresh,
  });

  @internal
  Future<GradesAggregate> internalLoadAllGrades({required bool forceRefresh});

  @internal
  WriteCoordinator internalCreateWriteCoordinator(UbaaBackend backend);
  @internal
  ControllerActivity internalBeginOperationTransition(
    ControllerActivityKind kind,
  );
  @internal
  void internalEndOperationTransition(ControllerActivity activity);
  @internal
  void internalReplaceWriteCoordinator(
    UbaaBackend backend, {
    bool sameSession = false,
  });
  @internal
  Future<WriteCommitResult> internalCommitWriteWithBackend(
    UbaaBackend backend,
    String intentId,
  );
  @internal
  Future<void> internalDiscardWriteWithBackend(
    UbaaBackend backend,
    String intentId,
  );
  @internal
  Future<WriteCommitResult> internalCommitWithAccountCache(
    CacheWriteBackend backend,
    String intentId,
    String accountId,
  );

  @internal
  void internalDrainWriteRefreshes();

  @internal
  Future<void> internalLoadWriteReadbacks({bool force = false});
  bool internalReadbackCurrent(UbaaBackend backend, String account, int epoch);
  @internal
  Future<void> internalDismissControllerReadback(String id);
  @internal
  void internalClearWriteReadbacks();
  @internal
  UiError internalRecordFailure(
    Object cause,
    DiagnosticOperation operation, {
    StackTrace? stackTrace,
    FeatureId? feature,
    WriteOperation? writeOperation,
    int? fileIndex,
    DiagnosticInitializationStage? initializationStage,
    Duration? latency,
    String? relatedIssueId,
    int? recoveryAttempts,
  });
  @internal
  Future<void> internalRecordAppOpen();
  @internal
  Future<void> internalRecordFeature(
    FeatureId feature, {
    bool success = false,
    bool empty = false,
    UiError? error,
    Duration? latency,
    ConnectionMode? route,
    StackTrace? stackTrace,
  });
  @internal
  void internalRecordOperationOutcome(
    String feature, {
    bool write = false,
    UiError? error,
    ConnectionMode? route,
  });

  @internal
  Future<AppServiceView> refreshAppService();
  void internalRecordColdStart();
  void internalRecordFirstContent();
  void internalRecordVisibleError(UiError error);
  void internalBeginAuthTelemetry();
  void internalEndAuthTelemetry({
    UiError? error,
    ConnectionMode? route,
    StackTrace? stackTrace,
  });
  void internalCancelAuthTelemetry();
  void internalRecordSessionExpired(FeatureId feature, ConnectionMode? route);
  Future<void> internalTrackTelemetry(
    String event, {
    Map<String, Object?> properties = const {},
  });

  @internal
  Future<bool> internalInitializeLocalHome();
  @internal
  Future<void> internalRecoverSession({
    FeatureId feature = FeatureId.schedule,
    bool refreshHomeAfter = true,
    bool forceConnectionCheck = false,
    bool checkRouteSettings = true,
  });
  @internal
  bool internalRecoveryIsCurrent(int epoch);
  @internal
  Future<bool> internalEndDisposedCurrentSession(
    UbaaBackend backend,
    bool Function() current,
  );
  @internal
  Future<ControllerRecoveryResult?> internalPerformSessionRecovery(
    RecoveryRequest request, {
    bool allowRebuild = true,
  });
  @internal
  Future<void> internalRequireReadSession({FeatureId? feature});
  @internal
  Future<bool> internalRetainCurrentAccount({
    required String username,
    required bool retainSession,
    LocalAccountState? retainedState,
  });
  @internal
  Future<void> internalRestoreCachedHome(LocalAccount account);
  @internal
  void internalOpenAgenda(LocalAccount account);
  @internal
  Future<void> internalCloseAgenda();

  @internal
  Future<void> internalCloseOfflineAccount({bool remove = false});
  @internal
  Future<void> internalRevokeAccountForLogin(bool Function() current);
  @internal
  Future<void> internalRejectMismatchedAccount();
  @internal
  Future<void> internalLogoutController({
    required bool clearSavedCredential,
    Future<void> Function()? clearLocalData,
  });

  @internal
  Future<CacheUsageSummary> internalReadCacheUsage(String accountId);
  @internal
  Future<CacheClearOutcome> internalClearControllerCache(String accountId);

  @internal
  Future<void> internalRestoreCachedProfile(
    UbaaBackend backend,
    LocalAccount account,
    int epoch,
  );
  @internal
  Future<void> internalQueueProfileRefresh({bool force = false});

  @internal
  Future<FeatureSnapshot?> internalPeekCachedQuery(
    FeatureId feature,
    FeatureQuery query, {
    bool waitForCache = false,
  });
  @internal
  Future<void> internalRestoreCachedDefault(
    FeatureId feature,
    int generation,
    int lifecycle,
    int? ygdkGeneration,
  );
  @internal
  Future<void> internalRestoreCachedQuery(
    FeatureId feature,
    FeatureQuery query,
    int generation,
    int lifecycle,
    int? ygdkGeneration,
  );
  @internal
  Future<FeatureResult> internalLocalFirstOptions(
    FeatureQuery query,
    bool forceRefresh,
    Future<FeatureResult> Function() read, {
    FeatureId feature = FeatureId.schedule,
  });
  @internal
  Future<GradesAggregate> internalLoadGradesWithCache({
    required bool forceRefresh,
    void Function(GradesAggregate)? onProgress,
  });

  @internal
  bool get internalRecoveryMustWait;
  @internal
  void internalCancelDeferredRecovery();
  @internal
  void internalDrainDeferredRecovery();
  @internal
  void internalStartNextRecovery();
  @internal
  Future<bool> internalRebuildDuringRecovery(RecoveryRequest request);

  @internal
  void internalClearRecoveryRetries();
  @internal
  void internalFinishRecoveryRetry(
    RecoveryRequest request,
    ControllerRecoveryResult? result,
  );
  @internal
  void internalSyncRecoveryRetries();
  @internal
  void internalWakeNetworkRecovery();
  void internalHandleNetworkChange({required bool online});
  void internalCancelNetworkChange();
  Future<void> internalAwaitNetworkReady();
  @internal
  void internalClearBusinessRetries();
  @internal
  void internalBeginBusinessAttempt(
    FeatureId feature,
    FeatureQuery? query,
    int revision,
  );
  @internal
  void internalFinishBusinessAttempt(
    FeatureId feature,
    FeatureQuery? query,
    int revision,
    int epoch,
    UiError? error,
  );

  @internal
  void internalSyncBusinessRetries();

  @internal
  Future<RecoveryResult?> internalRecoverTargetSession(
    RequiredSessionBackend backend,
    RecoveryTarget target,
    int epoch, {
    required bool publishReusedSession,
  });
  @internal
  Future<RecoveryResult?> internalRecoverRequiredProfile(
    RequiredSessionBackend backend,
    FeatureId feature,
    int epoch,
  );
  @internal
  Future<UserSummary?> internalRecoverLegacyProfile(int epoch);
  @internal
  bool get internalCanEditLoginOptions;

  @internal
  void internalReleaseLoginSecret();
  @internal
  bool internalNeedsManualLogin(int formRevision);
  @internal
  Future<void> internalInitializeController({UiError? previousLoginError});

  @internal
  Future<void> internalSubmitLoginController({bool preserveHome = false});
  @internal
  Future<void> internalCompleteAuthenticatedLogin(
    LoginInput input,
    UserSummary? profile,
    int epoch, {
    ConnectionMode? resolvedRoute,
    Future<void> Function(bool)? finishDiagnostics,
  });
  @internal
  Future<void> internalMutateCredential(
    int epoch,
    Future<void> Function() action,
  );
  @internal
  Future<void> internalSetRoutePolicyController(RoutePolicy value);
  @internal
  void internalDisposeAppService();

  @internal
  Future<void> internalSubmitInteractiveLogin(InteractiveLoginBackend backend);

  @internal
  Future<void> internalResumeRequiredCaptcha(
    LoginInput input,
    ConnectionMode route,
  );

  @internal
  Future<LoginInput?> internalApprovedRecoveryInput(int epoch);

  @internal
  void internalSetCaptchaAnswer(ConnectionMode route, String answer);

  @internal
  Future<void> internalRefreshCaptcha(ConnectionMode route);
  @internal
  Future<void> internalContinueReadyLogin(
    ConnectionMode route, {
    bool pinRoute = false,
  });

  @internal
  Future<bool> internalRecoverAgendaBhpanAuth(
    Object error,
    void Function() onStart,
  );

  @internal
  void internalCancelLoginVerification({
    bool releasePassword = true,
    bool notify = true,
  });
}
