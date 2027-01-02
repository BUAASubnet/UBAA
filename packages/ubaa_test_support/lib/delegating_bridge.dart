import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_bindings/ubaa_bindings.dart' hide SpocSubmitAction;

class DelegatingBridgeSessionClient implements BridgeSessionClient {
  DelegatingBridgeSessionClient(this.inner);
  final BridgeSessionClient inner;

  @override
  ClassroomService? get classroom => inner.classroom;

  @override
  SpocFilesService? get spocFiles => inner.spocFiles;

  @override
  Stream<AppBridgeEvent> subscribeEvents() => inner.subscribeEvents();

  @override
  Future<Object?> fetchCoreSlot(
    CoreSlotId id, {
    String? scopeKey,
    bool forceRefresh = false,
    RequestCancellation? cancellation,
  }) => inner.fetchCoreSlot(
    id,
    scopeKey: scopeKey,
    forceRefresh: forceRefresh,
    cancellation: cancellation,
  );

  @override
  Future<Object?> readLocalDynamicSlot(DynamicResourceKey key) =>
      inner.readLocalDynamicSlot(key);

  @override
  Future<Object?> fetchDynamicSlot(
    DynamicResourceKey key, {
    bool forceRefresh = false,
    RequestCancellation? cancellation,
  }) => inner.fetchDynamicSlot(
    key,
    forceRefresh: forceRefresh,
    cancellation: cancellation,
  );

  @override
  Future<Object?> readLocalCoreSlot(CoreSlotId id, {String? scopeKey}) =>
      inner.readLocalCoreSlot(id, scopeKey: scopeKey);

  @override
  void supplyL0bCredential(String requestId, String password) =>
      inner.supplyL0bCredential(requestId, password);

  @override
  void declineL0bCredential(String requestId) =>
      inner.declineL0bCredential(requestId);

  @override
  void declineL0bCredentialTransient(String requestId) =>
      inner.declineL0bCredentialTransient(requestId);

  @override
  void prepareManualRetry() => inner.prepareManualRetry();

  @override
  Future<BridgeLoginOutcome> login(String username, String password) =>
      inner.login(username, password);

  @override
  Future<BootstrapData> activateAccount({
    required String accountId,
    required String expectedIdentity,
    required List<int> accountKey,
  }) => inner.activateAccount(
    accountId: accountId,
    expectedIdentity: expectedIdentity,
    accountKey: accountKey,
  );

  @override
  Future<void> logout() => inner.logout();

  @override
  Future<void> dispose() => inner.dispose();

  @override
  void onNetworkChanged({required bool online}) =>
      inner.onNetworkChanged(online: online);

  @override
  void onForegroundResumed({
    required Duration backgroundDuration,
    required bool networkChanged,
  }) => inner.onForegroundResumed(
    backgroundDuration: backgroundDuration,
    networkChanged: networkChanged,
  );

  @override
  Future<void> resetNetworkRouting() => inner.resetNetworkRouting();

  @override
  void bindAccountGeneration({
    required int generation,
    required bool retainSession,
    String? expectedUsername,
  }) => inner.bindAccountGeneration(
    generation: generation,
    retainSession: retainSession,
    expectedUsername: expectedUsername,
  );

  @override
  void revokeAccountGeneration() => inner.revokeAccountGeneration();

  @override
  Future<void> reauthenticateIbuaa(String username, String password) =>
      inner.reauthenticateIbuaa(username, password);

  @override
  Future<String> exportRawDiagnostics() => inner.exportRawDiagnostics();

  @override
  bool rawDiagnosticsEnabled() => inner.rawDiagnosticsEnabled();

  @override
  void setRawDiagnosticsEnabled(bool enabled) =>
      inner.setRawDiagnosticsEnabled(enabled);

  @override
  Future<AccountScope> accountScope() => inner.accountScope();

  @override
  Future<AccountScope> setCampusPreference(CampusPreference preference) =>
      inner.setCampusPreference(preference);

  @override
  Future<ActionResult> bykcSelectCourse(int courseId) =>
      inner.bykcSelectCourse(courseId);

  @override
  Future<ActionResult> bykcDeselectCourse(int courseId) =>
      inner.bykcDeselectCourse(courseId);

  @override
  Future<ActionResult> bykcSignCourse({
    required int courseId,
    required BykcSignKind kind,
    double? lat,
    double? lng,
  }) =>
      inner.bykcSignCourse(courseId: courseId, kind: kind, lat: lat, lng: lng);

  @override
  ScannedSigninQr parseSigninScanQr(String raw) => inner.parseSigninScanQr(raw);

  @override
  Future<SigninScanHandle> prepareSigninScan() => inner.prepareSigninScan();

  @override
  Future<ActionResult> libbookReserve(LibbookReserveAction action) =>
      inner.libbookReserve(action);

  @override
  Future<ActionResult> libbookCancelBooking(LibbookCancelAction action) =>
      inner.libbookCancelBooking(action);

  @override
  Future<ActionResult> libraryLoanRenew(
    LibraryLoanRenewRequest request, {
    ConnectionMode? expectedRoute,
  }) => inner.libraryLoanRenew(request, expectedRoute: expectedRoute);

  @override
  Future<ActionResult> ygdkSubmit(YgdkSubmitInput input) =>
      inner.ygdkSubmit(input);

  @override
  Future<ActionResult> cgyySubmitReservation(
    CgyySubmitInput input, {
    ConnectionMode? expectedRoute,
  }) => inner.cgyySubmitReservation(input, expectedRoute: expectedRoute);

  @override
  Future<ActionResult> cgyyCancelOrder(int orderId) =>
      inner.cgyyCancelOrder(orderId);

  @override
  Future<HangzhouCgyyCaptcha> hangzhouCgyyCaptcha() =>
      inner.hangzhouCgyyCaptcha();

  @override
  Future<ActionResult> hangzhouCgyySubmitReservation(
    HangzhouCgyySubmitInput input,
  ) => inner.hangzhouCgyySubmitReservation(input);

  @override
  Future<ActionResult> hangzhouCgyyCancelOrder({
    required int orderId,
    required String reason,
  }) => inner.hangzhouCgyyCancelOrder(orderId: orderId, reason: reason);

  @override
  Future<ActionResult> evaluationSubmitCourses(
    List<EvaluationSubmitTarget> targets,
  ) => inner.evaluationSubmitCourses(targets);

  @override
  Future<ActionResult> spocSubmitAssignment({
    required SpocSubmitAction action,
    required String path,
    required String name,
  }) => inner.spocSubmitAssignment(action: action, path: path, name: name);

  @override
  Future<void> ihomeSetReaction({
    required int id,
    required IhomeReaction reaction,
    required bool enabled,
    required ConnectionMode expectedRoute,
  }) => inner.ihomeSetReaction(
    id: id,
    reaction: reaction,
    enabled: enabled,
    expectedRoute: expectedRoute,
  );

  @override
  Future<List<UiError?>> cloudPrintUpload({
    required List<PrintSource> files,
    required PrintOptions options,
  }) => inner.cloudPrintUpload(files: files, options: options);

  @override
  Future<List<UiError?>> cloudPrintDelete({
    required bool scans,
    required List<String> ids,
  }) => inner.cloudPrintDelete(scans: scans, ids: ids);

  @override
  Future<ActionResult> bhpanWrite(BhpanMutation request) =>
      inner.bhpanWrite(request);

  @override
  Future<ActionResult> bhpanUpload({
    required String parent,
    required String path,
    required String name,
  }) => inner.bhpanUpload(parent: parent, path: path, name: name);

  @override
  Future<void> setCourseHubLink({
    required String term,
    required String courseId,
    required bool linked,
  }) => inner.setCourseHubLink(term: term, courseId: courseId, linked: linked);

  @override
  IhomeService? get ihome => inner.ihome;

  @override
  MailService? get mail => inner.mail;

  @override
  RepairService? get repair => inner.repair;

  @override
  BhpanService? get bhpan => inner.bhpan;

  @override
  CloudPrintService? get cloudPrint => inner.cloudPrint;

  @override
  AgendaBackend? get agendaBackend => inner.agendaBackend;

  @override
  CloudSyncBackend? get cloudSyncBackend => inner.cloudSyncBackend;

  @override
  Future<BridgeCacheUsage> cacheUsage() => inner.cacheUsage();

  @override
  Future<CacheClearOutcome> clearBusinessCache() => inner.clearBusinessCache();

  @override
  Future<List<String>> readJudgeOverrides({required String term}) =>
      inner.readJudgeOverrides(term: term);

  @override
  Future<GradeComparison> compareAndUpdateUndergraduateGradeBaseline({
    required ConnectionMode route,
    required String termCode,
    required String termName,
    required GradeData data,
  }) => inner.compareAndUpdateUndergraduateGradeBaseline(
    route: route,
    termCode: termCode,
    termName: termName,
    data: data,
  );
  @override
  Future<List<GradeComparison>> compareAndUpdateGraduateGradeBaselines({
    required ConnectionMode route,
    required GradeOverview data,
  }) => inner.compareAndUpdateGraduateGradeBaselines(route: route, data: data);
  @override
  Future<GradeComparison> compareAndUpdateGradeBaseline({
    required ConnectionMode route,
    required GradeScoreBaseline baseline,
    required GradeBaselineDegree degree,
  }) => inner.compareAndUpdateGradeBaseline(
    route: route,
    baseline: baseline,
    degree: degree,
  );
  @override
  Future<List<SeededGradeBaseline>> listGradeScoreBaselines() =>
      inner.listGradeScoreBaselines();
  @override
  Future<List<GradeScoreNotice>> consumeBackgroundGradeEvents({
    required String configDir,
    required String accountId,
    required List<int> notificationsDbKey,
  }) => inner.consumeBackgroundGradeEvents(
    configDir: configDir,
    accountId: accountId,
    notificationsDbKey: notificationsDbKey,
  );
  @override
  Future<List<BridgeLocalReminderItem>> projectLocalReminders({
    required BridgeAgendaStore agenda,
    required BridgeAgendaQuery query,
    ConnectionMode? route,
  }) => inner.projectLocalReminders(agenda: agenda, query: query, route: route);
  @override
  Future<List<BridgeLocalReminderItem>> projectAccountLocalReminders({
    required AgendaQuery query,
    ConnectionMode? route,
  }) => inner.projectAccountLocalReminders(query: query, route: route);
  @override
  Future<BootstrapData> activateEphemeralAccount({
    required String accountId,
    required String expectedIdentity,
  }) => inner.activateEphemeralAccount(
    accountId: accountId,
    expectedIdentity: expectedIdentity,
  );
  @override
  Future<CampusAccountSnapshot> readCachedCampusAccount() =>
      inner.readCachedCampusAccount();

  @override
  Future<ReadResult<FinanceIncomes>?> readCachedFinance() =>
      inner.readCachedFinance();

  @override
  Future<ReadResult<FinanceIncomes>> fetchFinanceIncomes() =>
      inner.fetchFinanceIncomes();

  @override
  Future<ReadResult<FinancePrivateReimbursements>?>
  readCachedFinancePrivateReimbursements() =>
      inner.readCachedFinancePrivateReimbursements();

  @override
  Future<ReadResult<FinancePrivateReimbursements>>
  fetchFinancePrivateReimbursements() =>
      inner.fetchFinancePrivateReimbursements();

  @override
  Future<ReadResult<HealthCloudPage>> fetchHealthCloudPage({String? year}) =>
      inner.fetchHealthCloudPage(year: year);

  @override
  Future<ReadResult<DormitorySnapshot>> fetchDormitorySnapshot() =>
      inner.fetchDormitorySnapshot();

  @override
  Future<List<BridgeCachedDormitoryMeter>> readCachedDormitoryMeters() =>
      inner.readCachedDormitoryMeters();

  @override
  Future<HomeTodoProjection?> projectHomeTodos({
    required HomeTodoRequest request,
  }) => inner.projectHomeTodos(request: request);

  @override
  Future<ReadResult<String>> signinQr(String courseId, {int offsetMs = 0}) =>
      inner.signinQr(courseId, offsetMs: offsetMs);

  @override
  Future<BykcCourseImage> bykcCourseImage(String src) =>
      inner.bykcCourseImage(src);

  @override
  Future<ReadResult<CgyyPurposeTypes>> cgyyPurposeTypes({
    bool forceRefresh = false,
  }) => inner.cgyyPurposeTypes(forceRefresh: forceRefresh);

  @override
  Future<CgyyLockDisplaySession> openCgyyLockDisplay() =>
      inner.openCgyyLockDisplay();

  @override
  UndergraduateGradeStatistics combineUndergraduateStatistics(
    List<UndergraduateGradeStatistics> terms,
  ) => inner.combineUndergraduateStatistics(terms);

  @override
  GradeStatistics combineGraduateStatistics(List<GradeStatistics> terms) =>
      inner.combineGraduateStatistics(terms);
}
