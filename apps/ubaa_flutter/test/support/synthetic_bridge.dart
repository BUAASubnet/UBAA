import 'dart:async';
import 'dart:typed_data';

import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_test_support/ubaa_test_support.dart';

/// 将旧测试支持后端统一适配到 M3b/M4 `BridgeAdapter` + `BridgeSessionClient`。
abstract class SyntheticBridgeBackend implements BridgeAdapter {
  bool signedIn = true;
  int commitCalls = 0;

  Future<UserSummary?> userInfo() async =>
      signedIn ? const UserSummary(username: 'synthetic') : null;

  Future<void> login(LoginInput input) async {
    signedIn = true;
  }

  Future<void> logout() async {
    signedIn = false;
  }

  Future<FeatureResult> loadFeature(FeatureId feature) =>
      loadFeatureQuery(feature, const FeatureQuery());

  Future<FeatureResult> loadFeatureQuery(FeatureId feature, FeatureQuery query);

  Future<List<HomeTodo>> projectHomeTodoList() async => const <HomeTodo>[];

  Future<List<FeatureDetail>> loadLibraryLoans() async =>
      const <FeatureDetail>[];

  Future<CourseHubSnapshot> loadCourseHubSnapshot() async =>
      const CourseHubSnapshot(sources: {});

  Future<ActionResult> handleBykcSelect(int courseId) async =>
      const ActionResult(
        operation: WriteOperation.bykcSelectCourse,
        success: true,
        message: '合成操作已提交',
      );

  Future<ActionResult> handleBykcDeselect(int courseId) async =>
      const ActionResult(
        operation: WriteOperation.bykcDeselectCourse,
        success: true,
        message: '合成操作已提交',
      );

  Future<ActionResult> handleBykcSign({
    required int courseId,
    required BykcSignKind kind,
    double? lat,
    double? lng,
  }) async => const ActionResult(
    operation: WriteOperation.bykcSignCourse,
    success: true,
    message: '合成操作已提交',
  );

  Future<ActionResult> handleLibbookReserve(
    LibbookReserveAction action,
  ) async => const ActionResult(
    operation: WriteOperation.libbookReserve,
    success: true,
    message: '合成操作已提交',
  );

  Future<ActionResult> handleLibbookCancelBooking(
    LibbookCancelAction action,
  ) async => const ActionResult(
    operation: WriteOperation.libbookCancelBooking,
    success: true,
    message: '合成操作已提交',
  );

  Future<ActionResult> handleLibraryLoanRenew(String loanId) async =>
      const ActionResult(
        operation: WriteOperation.libraryLoanRenew,
        success: true,
        message: '合成操作已提交',
      );

  Future<ActionResult> handleYgdkSubmit(YgdkSubmitInput input) async =>
      const ActionResult(
        operation: WriteOperation.ygdkSubmit,
        success: true,
        message: '合成操作已提交',
      );

  Future<ActionResult> handleCgyySubmitReservation(
    CgyySubmitInput input,
  ) async => const ActionResult(
    operation: WriteOperation.cgyySubmitReservation,
    success: true,
    message: '合成操作已提交',
  );

  Future<ActionResult> handleCgyyCancelOrder(int orderId) async =>
      const ActionResult(
        operation: WriteOperation.cgyyCancelOrder,
        success: true,
        message: '合成操作已提交',
      );

  Future<ActionResult> handleHangzhouCgyySubmitReservation(
    HangzhouCgyySubmitInput input,
  ) async => const ActionResult(
    operation: WriteOperation.hangzhouCgyySubmitReservation,
    success: true,
    message: '合成操作已提交',
  );

  Future<ActionResult> handleHangzhouCgyyCancelOrder({
    required int orderId,
    required String reason,
  }) async => const ActionResult(
    operation: WriteOperation.hangzhouCgyyCancelOrder,
    success: true,
    message: '合成操作已提交',
  );

  Future<ActionResult> handleEvaluationSubmitCourses(
    List<EvaluationSubmitTarget> targets,
  ) async => const ActionResult(
    operation: WriteOperation.evaluationSubmitCourses,
    success: true,
    message: '合成操作已提交',
  );

  Future<ActionResult> handleSpocSubmitAssignment({
    required SpocSubmitAction action,
    required String path,
    required String name,
  }) async => const ActionResult(
    operation: WriteOperation.spocSubmitAssignment,
    success: true,
    message: '合成操作已提交',
  );

  Future<SigninScanHandle> handlePrepareSigninScan() async =>
      FakeSigninScanHandle();

  ScannedSigninQr handleParseSigninScanQr(String raw) =>
      const ScannedSigninQr(courseId: '1', timestamp: '2026-09-21T08:00:00Z');

  BootstrapData bootstrapSnapshot(String accountId) {
    final base = sampleBootstrapData(
      accountId: accountId,
      todayDetails: const <FeatureDetail>[],
    );
    return BootstrapData(
      todaySchedule: const FeatureResult.empty(),
      weekSchedule: const FeatureResult.empty(),
      homeTodos: const <HomeTodo>[],
      maskedProfile: base.maskedProfile,
      displayProfile: base.displayProfile,
      campusProfile: base.campusProfile,
      mutationSeq: base.mutationSeq,
      accountEpoch: base.accountEpoch,
      fetchedAt: base.fetchedAt,
    );
  }

  @override
  Future<BridgeSessionClient> open({
    required String configDir,
    BridgeAppService? appService,
  }) async => _SyntheticBridgeClient(
    this,
    FakeBridgeSessionClient()..savedSession = signedIn,
  );

  @override
  ({BridgeSessionClient client, BootstrapData snapshot}) openAccount({
    required String configDir,
    BridgeAppService? appService,
    required String accountId,
    required String expectedIdentity,
    required List<int> cacheKey,
  }) {
    final client = FakeBridgeSessionClient(accountId: expectedIdentity)
      ..savedSession = signedIn;
    return (
      client: _SyntheticBridgeClient(this, client),
      snapshot: bootstrapSnapshot(expectedIdentity),
    );
  }
}

final class _SyntheticBridgeClient implements BridgeSessionClient {
  _SyntheticBridgeClient(this._backend, this._delegate);

  final SyntheticBridgeBackend _backend;
  final FakeBridgeSessionClient _delegate;
  final StreamController<AppBridgeEvent> _events =
      StreamController<AppBridgeEvent>.broadcast(sync: true);
  StreamSubscription<AppBridgeEvent>? _delegateSub;
  bool _homeTodosBootstrapped = false;

  @override
  int get contractVersion => _delegate.contractVersion;

  @override
  ClassroomService? get classroom => _delegate.classroom;

  @override
  SpocFilesService? get spocFiles => _delegate.spocFiles;

  @override
  IhomeService? get ihome => _delegate.ihome;

  @override
  BhpanService? get bhpan => _delegate.bhpan;

  @override
  CloudPrintService? get cloudPrint => _delegate.cloudPrint;

  @override
  AgendaBackend? get agendaBackend => _delegate.agendaBackend;

  @override
  Stream<AppBridgeEvent> subscribeEvents() {
    _delegateSub ??= _delegate.subscribeEvents().listen(
      _events.add,
      onError: _events.addError,
    );
    return _events.stream;
  }

  @override
  void supplyL0bCredential(String requestId, String password) =>
      _delegate.supplyL0bCredential(requestId, password);

  @override
  void declineL0bCredential(String requestId) =>
      _delegate.declineL0bCredential(requestId);

  @override
  Future<bool> hasSavedSession() async => _backend.signedIn;

  @override
  Future<BridgeLoginPreparation> prepareLogin() => _delegate.prepareLogin();

  @override
  Future<BridgeLoginOutcome> login(String username, String password) async {
    await _backend.login(LoginInput(username: username, password: password));
    return _delegate.login(username, password);
  }

  @override
  Future<BootstrapData> activateAccount({
    required String accountId,
    required String expectedIdentity,
    required List<int> cacheKey,
  }) async => _backend.bootstrapSnapshot(expectedIdentity);

  @override
  Future<void> logout({BridgeSharedAccount? sharedScope}) async {
    await _backend.logout();
    await _delegate.logout(sharedScope: sharedScope);
  }

  @override
  Future<void> dispose() async {
    await _delegateSub?.cancel();
    _delegateSub = null;
    await _events.close();
    await _delegate.dispose();
  }

  @override
  void onNetworkChanged({required bool online}) =>
      _delegate.onNetworkChanged(online: online);

  @override
  Future<void> resetNetworkRouting() => _delegate.resetNetworkRouting();

  @override
  Future<int> checkMutationSeq() => _delegate.checkMutationSeq();

  @override
  Future<void> bindSharedAccount(
    BridgeSharedAccount scope, {
    String? expectedUsername,
  }) => _delegate.bindSharedAccount(scope, expectedUsername: expectedUsername);

  @override
  Future<void> bindIbuaaTicketKey({String? accountId, Uint8List? key}) =>
      _delegate.bindIbuaaTicketKey(accountId: accountId, key: key);

  @override
  Future<void> releaseSharedAccountForLogin() =>
      _delegate.releaseSharedAccountForLogin();

  @override
  Future<void> releaseRevokedSharedAccountForLogin(BridgeSharedAccount scope) =>
      _delegate.releaseRevokedSharedAccountForLogin(scope);

  @override
  Future<void> clearIbuaaTicket() => _delegate.clearIbuaaTicket();

  @override
  Future<void> reauthenticateIbuaa(String username, String password) =>
      _delegate.reauthenticateIbuaa(username, password);

  @override
  Future<String> exportRawDiagnostics() => _delegate.exportRawDiagnostics();

  @override
  void endLocalSession() => _delegate.endLocalSession();

  @override
  void clearBusinessSessionCache() => _delegate.clearBusinessSessionCache();

  @override
  Future<AccountScope> accountScope() => _delegate.accountScope();

  @override
  Future<AccountScope> setCampusPreference(CampusPreference preference) =>
      _delegate.setCampusPreference(preference);

  @override
  Future<Object?> readLocalCoreSlot(CoreSlotId id) => fetchCoreSlot(id);

  @override
  Future<Object?> fetchCoreSlot(
    CoreSlotId id, {
    bool forceRefresh = false,
    RequestCancellation? cancellation,
  }) => _fetchCore(id);

  Future<Object?> _fetchCore(CoreSlotId id) async {
    if (!_homeTodosBootstrapped && id == CoreSlotId.spocAssignments) {
      _homeTodosBootstrapped = true;
      scheduleMicrotask(() {
        if (!_events.isClosed) {
          _events.add(
            const ResourceUpdatedEvent(
              resource: 'spoc',
              mutationSeq: 1,
              batchFinal: true,
            ),
          );
        }
      });
    }
    return switch (id) {
      CoreSlotId.scheduleToday => _backend.loadFeatureQuery(
        FeatureId.schedule,
        const FeatureQuery(),
      ),
      CoreSlotId.scheduleTerms => _backend.loadFeatureQuery(
        FeatureId.schedule,
        const FeatureQuery(view: FeatureQueryView.scheduleTerms),
      ),
      CoreSlotId.scheduleWeeks => _fetchDefaultScheduleWeeks(),
      CoreSlotId.scheduleWeek => _fetchDefaultScheduleWeek(),
      CoreSlotId.importedSchedule => const <CourseHubWeek>[],
      CoreSlotId.exams => _backend.loadFeatureQuery(
        FeatureId.exam,
        const FeatureQuery(),
      ),
      CoreSlotId.grades => _backend.loadFeatureQuery(
        FeatureId.grades,
        const FeatureQuery(),
      ),
      CoreSlotId.bykcChosen => _backend.loadFeatureQuery(
        FeatureId.bykc,
        const FeatureQuery(view: FeatureQueryView.bykcChosenCourses),
      ),
      CoreSlotId.cgyyOrders => _backend.loadFeatureQuery(
        FeatureId.cgyy,
        const FeatureQuery(view: FeatureQueryView.cgyyOrders),
      ),
      CoreSlotId.spocAssignments => _backend.loadFeatureQuery(
        FeatureId.spoc,
        const FeatureQuery(),
      ),
      CoreSlotId.judgeSummaries => _backend.loadFeatureQuery(
        FeatureId.judge,
        const FeatureQuery(),
      ),
      CoreSlotId.ygdk => _backend.loadFeature(FeatureId.ygdk),
      CoreSlotId.evaluation => _backend.loadFeatureQuery(
        FeatureId.evaluation,
        const FeatureQuery(),
      ),
      CoreSlotId.signinToday => _backend.loadFeatureQuery(
        FeatureId.signin,
        const FeatureQuery(),
      ),
      CoreSlotId.homeTodos => _backend.projectHomeTodoList(),
      CoreSlotId.courseHub => _backend.loadCourseHubSnapshot(),
      CoreSlotId.campusProfile =>
        await _backend.userInfo() ?? const UserSummary(username: 'synthetic'),
      CoreSlotId.campusMetrics => CampusMetrics(
        unreadMail: CampusMetricValue(0, fetchedAt: DateTime.utc(2026)),
        cardBalance: CampusMetricValue(
          const CampusAmount(value: '0.00', unit: '元'),
          fetchedAt: DateTime.utc(2026),
        ),
        networkBalance: CampusMetricValue(
          const CampusAmount(value: '0.00', unit: '元'),
          fetchedAt: DateTime.utc(2026),
        ),
        borrowedBooks: CampusMetricValue(0, fetchedAt: DateTime.utc(2026)),
        cloudStorageRemaining: CampusMetricValue(
          const CampusAmount(value: '0', unit: 'GB'),
          fetchedAt: DateTime.utc(2026),
        ),
      ),
      CoreSlotId.spocCourses => _delegate.fetchCoreSlot(CoreSlotId.spocCourses),
      CoreSlotId.examTerms => _backend.loadFeatureQuery(
        FeatureId.exam,
        const FeatureQuery(view: FeatureQueryView.examTerms),
      ),
      CoreSlotId.portalIdentity => _delegate.fetchPortalIdentity(),
      CoreSlotId.networkUsage => _delegate.fetchNetworkUsage(),
    };
  }

  Future<FeatureResult> _fetchDefaultScheduleWeeks() async {
    final terms = await _backend.loadFeatureQuery(
      FeatureId.schedule,
      const FeatureQuery(view: FeatureQueryView.scheduleTerms),
    );
    final selectedTerms = terms.details
        .map((d) => d.presentation)
        .whereType<TermPresentation>()
        .where((t) => t.selected)
        .toList(growable: false);
    if (selectedTerms.length != 1) {
      return const FeatureResult.empty();
    }
    return _backend.loadFeatureQuery(
      FeatureId.schedule,
      FeatureQuery(
        view: FeatureQueryView.scheduleWeeks,
        term: selectedTerms.single.code,
      ),
    );
  }

  Future<FeatureResult> _fetchDefaultScheduleWeek() async {
    final terms = await _backend.loadFeatureQuery(
      FeatureId.schedule,
      const FeatureQuery(view: FeatureQueryView.scheduleTerms),
    );
    final selectedTerms = terms.details
        .map((d) => d.presentation)
        .whereType<TermPresentation>()
        .where((t) => t.selected)
        .toList(growable: false);
    if (selectedTerms.length != 1) {
      return const FeatureResult.empty();
    }
    final termCode = selectedTerms.single.code;
    final weeks = await _backend.loadFeatureQuery(
      FeatureId.schedule,
      FeatureQuery(view: FeatureQueryView.scheduleWeeks, term: termCode),
    );
    final currentWeeks = weeks.details
        .map((d) => d.presentation)
        .whereType<WeekPresentation>()
        .where((w) => w.current)
        .toList(growable: false);
    if (currentWeeks.length != 1) {
      return const FeatureResult.empty();
    }
    return _backend.loadFeatureQuery(
      FeatureId.schedule,
      FeatureQuery(
        view: FeatureQueryView.scheduleWeek,
        term: termCode,
        week: currentWeeks.single.number,
      ),
    );
  }

  @override
  Future<Object?> readLocalDynamicSlot(DynamicResourceKey key) async => null;

  @override
  Future<Object?> fetchDynamicSlot(
    DynamicResourceKey key, {
    bool forceRefresh = false,
    RequestCancellation? cancellation,
  }) => _fetchDynamic(key, forceRefresh);

  Future<Object?> _fetchDynamic(DynamicResourceKey key, bool forceRefresh) =>
      switch (key) {
        ScheduleWeeksKey(:final term) => _backend.loadFeatureQuery(
          FeatureId.schedule,
          FeatureQuery(view: FeatureQueryView.scheduleWeeks, term: term),
        ),
        ScheduleWeekKey(:final term, :final week) => _backend.loadFeatureQuery(
          FeatureId.schedule,
          FeatureQuery(
            view: FeatureQueryView.scheduleWeek,
            term: term,
            week: week,
          ),
        ),
        ExamArrangementKey(:final term) => _backend.loadFeatureQuery(
          FeatureId.exam,
          FeatureQuery(term: term),
        ),
        GradesTermKey(:final term) => _backend.loadFeatureQuery(
          FeatureId.grades,
          FeatureQuery(term: term),
        ),
        BykcCoursesKey(:final page, :final size) => _backend.loadFeatureQuery(
          FeatureId.bykc,
          FeatureQuery(view: FeatureQueryView.summary, page: page, size: size),
        ),
        BykcCourseDetailKey(:final courseId, :final full) =>
          _backend.loadFeatureQuery(
            FeatureId.bykc,
            FeatureQuery(
              view: full
                  ? FeatureQueryView.bykcDetail
                  : FeatureQueryView.bykcChosenCourses,
              courseId: '$courseId',
            ),
          ),
        ClassroomsKey(:final campus, :final date) => _backend.loadFeatureQuery(
          FeatureId.classroom,
          FeatureQuery(campus: campus, date: DateTime.tryParse(date)),
        ),
        SpocDetailKey(:final assignmentId) => _backend.loadFeatureQuery(
          FeatureId.spoc,
          FeatureQuery(
            view: FeatureQueryView.spocDetail,
            assignmentId: assignmentId,
          ),
        ),
        JudgeDetailKey(:final courseId, :final assignmentId) =>
          _backend.loadFeatureQuery(
            FeatureId.judge,
            FeatureQuery(
              view: FeatureQueryView.judgeDetail,
              courseId: courseId,
              assignmentId: assignmentId,
            ),
          ),
        YgdkRecordsKey(:final classifyId, :final page, :final size) =>
          _backend.loadFeatureQuery(
            FeatureId.ygdk,
            FeatureQuery(
              view: FeatureQueryView.ygdkRecords,
              siteId: classifyId,
              page: page,
              size: size,
            ),
          ),
        _ => _fetchVenueAndFileDynamic(key, forceRefresh),
      };

  Future<Object?> _fetchVenueAndFileDynamic(
    DynamicResourceKey key,
    bool forceRefresh,
  ) => switch (key) {
    CgyyDayKey(:final siteId, :final date, :final hangzhou) =>
      _backend.loadFeatureQuery(
        hangzhou ? FeatureId.hangzhouCgyy : FeatureId.cgyy,
        FeatureQuery(
          view: siteId == 0
              ? FeatureQueryView.summary
              : FeatureQueryView.cgyyDayInfo,
          siteId: siteId == 0 ? null : siteId,
          date: DateTime.tryParse(date),
        ),
      ),
    CgyyOrderDetailKey(:final orderId) => _backend.loadFeatureQuery(
      FeatureId.cgyy,
      FeatureQuery(view: FeatureQueryView.cgyyOrderDetail, orderId: orderId),
    ),
    CgyyOrdersKey(:final page, :final size, :final hangzhou) =>
      _backend.loadFeatureQuery(
        hangzhou ? FeatureId.hangzhouCgyy : FeatureId.cgyy,
        FeatureQuery(view: FeatureQueryView.cgyyOrders, page: page, size: size),
      ),
    LibbookLibrariesKey(:final day) => _backend.loadFeatureQuery(
      FeatureId.libbook,
      FeatureQuery(
        view: FeatureQueryView.summary,
        date: DateTime.tryParse(day),
      ),
    ),
    LibbookAreasKey(:final premisesId, :final storeyId, :final day) =>
      _backend.loadFeatureQuery(
        FeatureId.libbook,
        FeatureQuery(
          view: FeatureQueryView.libbookAreas,
          premisesId: premisesId,
          storeyId: storeyId,
          date: DateTime.tryParse(day),
        ),
      ),
    LibbookAreaDetailKey(:final areaId) => _backend.loadFeatureQuery(
      FeatureId.libbook,
      FeatureQuery(view: FeatureQueryView.libbookAreaDetail, areaId: areaId),
    ),
    LibbookSeatsKey(
      :final areaId,
      :final day,
      :final segment,
      :final startTime,
      :final endTime,
    ) =>
      _backend.loadFeatureQuery(
        FeatureId.libbook,
        FeatureQuery(
          view: FeatureQueryView.libbookSeats,
          areaId: areaId,
          date: DateTime.tryParse(day),
          segment: segment,
          startTime: startTime,
          endTime: endTime,
        ),
      ),
    LibbookBookingsKey(:final page, :final limit) => _backend.loadFeatureQuery(
      FeatureId.libbook,
      FeatureQuery(
        view: FeatureQueryView.libbookBookings,
        page: page,
        size: limit,
      ),
    ),
    LibraryLoansKey() => _backend.loadLibraryLoans(),
    BhpanDirKey(:final dirId, :final page, :final size) =>
      _delegate.fetchDynamicSlot(
        BhpanDirKey(dirId: dirId, page: page, size: size),
        forceRefresh: forceRefresh,
      ),
    CloudPrintKey(:final scans) => _delegate.fetchDynamicSlot(
      CloudPrintKey(scans: scans),
      forceRefresh: forceRefresh,
    ),
    CgyySitesKey(:final hangzhou) => _backend.loadFeatureQuery(
      hangzhou ? FeatureId.hangzhouCgyy : FeatureId.cgyy,
      const FeatureQuery(view: FeatureQueryView.summary),
    ),
    BykcStatisticsKey() => _backend.loadFeatureQuery(
      FeatureId.bykc,
      const FeatureQuery(view: FeatureQueryView.bykcStatistics),
    ),
    BykcProfileKey() => _backend.loadFeatureQuery(
      FeatureId.bykc,
      const FeatureQuery(view: FeatureQueryView.bykcProfile),
    ),
    BykcChosenDetailKey(:final courseId) => _backend.loadFeatureQuery(
      FeatureId.bykc,
      FeatureQuery(
        view: FeatureQueryView.bykcChosenCourses,
        courseId: '$courseId',
      ),
    ),
    JudgeSummariesKey(:final includeExpired) => _backend.loadFeatureQuery(
      FeatureId.judge,
      FeatureQuery(includeExpired: includeExpired),
    ),
    GradesOverviewKey() => _backend.loadFeatureQuery(
      FeatureId.grades,
      const FeatureQuery(view: FeatureQueryView.gradesOverview),
    ),
    _ => Future<Object?>.value(const FeatureResult.empty()),
  };

  @override
  Future<ActionResult> bykcSelectCourse(int courseId) =>
      _backend.handleBykcSelect(courseId);

  @override
  Future<ActionResult> bykcDeselectCourse(int courseId) =>
      _backend.handleBykcDeselect(courseId);

  @override
  Future<ActionResult> bykcSignCourse({
    required int courseId,
    required BykcSignKind kind,
    double? lat,
    double? lng,
  }) => _backend.handleBykcSign(
    courseId: courseId,
    kind: kind,
    lat: lat,
    lng: lng,
  );

  @override
  ScannedSigninQr parseSigninScanQr(String raw) =>
      _backend.handleParseSigninScanQr(raw);

  @override
  Future<SigninScanHandle> prepareSigninScan() =>
      _backend.handlePrepareSigninScan();

  @override
  Future<ActionResult> libbookReserve(LibbookReserveAction action) =>
      _backend.handleLibbookReserve(action);

  @override
  Future<ActionResult> libbookCancelBooking(LibbookCancelAction action) =>
      _backend.handleLibbookCancelBooking(action);

  @override
  Future<ActionResult> libraryLoanRenew(String loanId) =>
      _backend.handleLibraryLoanRenew(loanId);

  @override
  Future<ActionResult> ygdkSubmit(YgdkSubmitInput input) =>
      _backend.handleYgdkSubmit(input);

  @override
  Future<ActionResult> cgyySubmitReservation(CgyySubmitInput input) =>
      _backend.handleCgyySubmitReservation(input);

  @override
  Future<ActionResult> cgyyCancelOrder(int orderId) =>
      _backend.handleCgyyCancelOrder(orderId);

  @override
  Future<HangzhouCgyyCaptcha> hangzhouCgyyCaptcha() =>
      _delegate.hangzhouCgyyCaptcha();

  @override
  Future<ActionResult> hangzhouCgyySubmitReservation(
    HangzhouCgyySubmitInput input,
  ) => _backend.handleHangzhouCgyySubmitReservation(input);

  @override
  Future<ActionResult> hangzhouCgyyCancelOrder({
    required int orderId,
    required String reason,
  }) =>
      _backend.handleHangzhouCgyyCancelOrder(orderId: orderId, reason: reason);

  @override
  Future<ActionResult> evaluationSubmitCourses(
    List<EvaluationSubmitTarget> targets,
  ) => _backend.handleEvaluationSubmitCourses(targets);

  @override
  Future<ActionResult> spocSubmitAssignment({
    required SpocSubmitAction action,
    required String path,
    required String name,
  }) => _backend.handleSpocSubmitAssignment(
    action: action,
    path: path,
    name: name,
  );

  @override
  Future<void> ihomeSetReaction({
    required int id,
    required IhomeReaction reaction,
    required bool enabled,
  }) =>
      _delegate.ihomeSetReaction(id: id, reaction: reaction, enabled: enabled);

  @override
  Future<List<UiError?>> cloudPrintUpload({
    required List<PrintSource> files,
    required PrintOptions options,
  }) => _delegate.cloudPrintUpload(files: files, options: options);

  @override
  Future<List<UiError?>> cloudPrintDelete({
    required bool scans,
    required List<String> ids,
  }) => _delegate.cloudPrintDelete(scans: scans, ids: ids);

  @override
  Future<ActionResult> bhpanWrite(BhpanMutation request) =>
      _delegate.bhpanWrite(request);

  @override
  Future<ActionResult> bhpanUpload({
    required String parent,
    required String path,
    required String name,
  }) => _delegate.bhpanUpload(parent: parent, path: path, name: name);

  @override
  Future<void> setCourseHubLink({
    required String term,
    required String courseId,
    required bool linked,
  }) => _delegate.setCourseHubLink(
    term: term,
    courseId: courseId,
    linked: linked,
  );

  @override
  Future<CacheUsageSummary> cacheUsage() => _delegate.cacheUsage();

  @override
  Future<CacheClearOutcome> clearBusinessCache() =>
      _delegate.clearBusinessCache();

  @override
  Future<List<String>> readJudgeOverrides({required String term}) =>
      _delegate.readJudgeOverrides(term: term);

  @override
  Future<GradeScoreBaseline?> readGradeScoreBaseline({required String term}) =>
      _delegate.readGradeScoreBaseline(term: term);

  @override
  Future<GradeScoreBaseline?> updateGradeScoreBaseline({
    required GradeScoreBaseline latest,
    GradeScoreBaseline? legacy,
  }) => _delegate.updateGradeScoreBaseline(latest: latest, legacy: legacy);

  @override
  Future<CampusAccountSnapshot> readCachedCampusAccount() =>
      _delegate.readCachedCampusAccount();

  @override
  Future<PortalIdentity> fetchPortalIdentity() =>
      _delegate.fetchPortalIdentity();

  @override
  Future<NetworkUsage> fetchNetworkUsage() => _delegate.fetchNetworkUsage();

  @override
  Future<FinanceSnapshot?> readCachedFinance() => _delegate.readCachedFinance();

  @override
  Future<FinanceSnapshot> fetchFinanceIncomes() =>
      _delegate.fetchFinanceIncomes();

  @override
  Future<HealthCloudPage> fetchHealthCloudPage({String? year}) =>
      _delegate.fetchHealthCloudPage(year: year);

  @override
  Future<List<HomeTodo>?> projectHomeTodos({
    required HomeTodoRequest request,
  }) => _backend.projectHomeTodoList();

  @override
  Future<String> signinQr(String courseId, {int offsetMs = 0}) =>
      _delegate.signinQr(courseId, offsetMs: offsetMs);

  @override
  Future<FeatureResult> cgyyPurposeTypes({bool forceRefresh = false}) =>
      _delegate.cgyyPurposeTypes(forceRefresh: forceRefresh);

  @override
  Future<CgyyLockDisplaySession> openCgyyLockDisplay() =>
      _delegate.openCgyyLockDisplay();

  @override
  void setImportedScheduleTerm(String? term) =>
      _delegate.setImportedScheduleTerm(term);
}
