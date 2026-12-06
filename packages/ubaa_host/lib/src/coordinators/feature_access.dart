import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_platform/ubaa_platform.dart';
import 'package:ubaa_ui/ubaa_ui.dart';

import '../callback_cache.dart';
import '../host_config.dart';
import '../local_data.dart';
import '../session_bindings.dart';
import '../spoc_files.dart';
import 'host_stores.dart';

/// 宿主当前 widget 提供的外部能力与配置快照。
final class HostFeatureInputs {
  const HostFeatureInputs({
    required this.media,
    required this.agendaFileSaver,
    required this.bhpanFilePicker,
    required this.bhpanFileSaver,
    required this.bhpanFilePreviewer,
    required this.appInformation,
    required this.urlOpener,
    required this.openExternalUrl,
  });

  final UbaaHostMedia media;
  final AgendaFileSaver agendaFileSaver;
  final BhpanFilePicker bhpanFilePicker;
  final BhpanFileSaver bhpanFileSaver;
  final BhpanFilePreviewer bhpanFilePreviewer;
  final PlatformAppInformation? appInformation;
  final Future<bool> Function(Uri url)? urlOpener;
  final Future<bool> Function(Uri url) openExternalUrl;
}

/// 宿主与主界面各功能模块的 Access、直接写入与本地数据接线器。
final class HostFeatureAccess {
  HostFeatureAccess({
    required AppSession session,
    required HostSessionBindings bindings,
    required HostCallbackCache cache,
    required HostFeatureInputs Function() inputs,
    required HostLocalData Function() localData,
    required HostStores Function() stores,
    required Future<void> Function(LocalDataOwnerScope, String, String)
    savePlace,
  }) : _session = session,
       _bindings = bindings,
       _cache = cache,
       _inputs = inputs,
       _localData = localData,
       _stores = stores,
       _savePlace = savePlace;

  final AppSession _session;
  final HostSessionBindings _bindings;
  final HostCallbackCache _cache;
  final HostFeatureInputs Function() _inputs;
  final HostLocalData Function() _localData;
  final HostStores Function() _stores;
  final Future<void> Function(LocalDataOwnerScope, String, String) _savePlace;

  PermissionedPhotoPicker? get photoPicker {
    final media = _inputs().media;
    final picker = media.photoPicker;
    final permissions = media.permissionGateway;
    if (picker == null || !picker.isAvailable || permissions == null) {
      return null;
    }
    return PermissionedPhotoPicker(permissions: permissions, picker: picker);
  }

  PlatformLocationProvider get locationProvider {
    final media = _inputs().media;
    return PermissionedLocationProvider(
      permissions:
          media.permissionGateway ?? const UnavailablePermissionGateway(),
      provider: media.locationProvider ?? const UnavailableLocationProvider(),
    );
  }

  Future<String?> scanSigninQr() async {
    try {
      return await _inputs().media.qrScanner.scan();
    } on PlatformQrScanException catch (error) {
      final (code, message) = switch (error.failure) {
        PlatformQrScanFailure.unavailable => (
          UbaaErrorCode.unsupported,
          '当前设备暂时无法扫码',
        ),
        PlatformQrScanFailure.imageTooLarge => (
          UbaaErrorCode.invalidInput,
          '请选择不超过 16 MiB 的 PNG 或 JPEG 图片',
        ),
        PlatformQrScanFailure.unreadableImage => (
          UbaaErrorCode.invalidInput,
          '无法读取所选图片，请重新选择',
        ),
        PlatformQrScanFailure.invalidQrImage => (
          UbaaErrorCode.invalidInput,
          '无法从图片识别二维码，请选择二维码清晰的 PNG 或 JPEG 图片',
        ),
      };
      throw UiError(code: code, title: '无法扫码', message: message);
    }
  }

  Future<T> _guardWrite<T>(Future<T> Function() run) async {
    try {
      return await run();
    } on Object catch (error) {
      throw error is UiError ? error : UbaaErrorMapper.fromObject(error);
    }
  }

  SigninDetailAccess signinAccess(LocalDataOwnerScope owner) {
    final media = _inputs().media;
    final canSave = media.galleryImageSaver.isAvailable;
    final qrScanner = media.qrScanner;
    final saver = media.galleryImageSaver;
    final key = (owner, canSave, qrScanner, saver);
    final cached = _cache.signin;
    if (cached != null && cached.key == key) return cached.value;
    final value = SigninDetailAccess(
      scan: (target, confirmMismatch) async {
        try {
          owner.checkCurrent();
        } on BackendException catch (error) {
          throw UbaaErrorMapper.fromException(error);
        }
        final handle = await _session.prepareSigninScan();
        try {
          final qrRaw = await scanSigninQr();
          if (qrRaw == null) return false;
          final parsed = _session.parseSigninScanQr(qrRaw);
          if (parsed.courseId != target && !await confirmMismatch()) {
            return false;
          }
          final result = await handle.commit(qrRaw);
          if (result.success) {
            await _session.store.refreshCoreSlot(
              CoreSlotId.signinToday,
              userInitiated: false,
            );
          }
          return result.success;
        } finally {
          handle.cancel();
        }
      },
      saveQr: canSave
          ? (png, name) async {
              owner.checkCurrent();
              final result = await saver.save(png, name: name);
              return result == GalleryImageSaveResult.saved;
            }
          : null,
    );
    _cache.signin = (key: key, value: value);
    return value;
  }

  String? get connectionStatus {
    if (_session.offline.value) return '网络已断开，当前页面会保留';
    if (_session.needsInteraction.value != null) return '需要重新登录，当前页面会保留';
    return null;
  }

  YgdkDetailAccess ygdkAccess(LocalDataOwnerScope owner) {
    final picker = photoPicker;
    final canSubmit = picker != null;
    final media = _inputs().media;
    final key = (owner, canSubmit, media.photoPicker, media.permissionGateway);
    final cached = _cache.ygdk;
    if (cached != null && cached.key == key) return cached.value;
    final preferences = owner.accountKey.isEmpty
        ? null
        : YgdkReminderPreferences(
            owner,
            _stores().reminder,
            () => _localData().preferenceMigration,
          );
    final value = YgdkDetailAccess(
      loadReminder: preferences?.read,
      saveReminder: preferences?.save,
      submit: canSubmit
          ? (input) => _guardWrite(() => _session.ygdkSubmit(input))
          : null,
      pickPhoto: canSubmit ? picker.pickPhoto : null,
      capturePhoto: canSubmit && picker.canCapturePhoto
          ? picker.capturePhoto
          : null,
    );
    _cache.ygdk = (key: key, value: value);
    return value;
  }

  CgyyDetailAccess cgyyAccess(LocalDataOwnerScope owner) {
    final cached = _cache.cgyy;
    if (cached != null && identical(cached.owner, owner)) return cached.value;
    final preferences = owner.accountKey.isEmpty
        ? null
        : CgyyDefaultPreferences(
            owner,
            _stores().cgyyDefaults,
            () => _localData().preferenceMigration,
          );
    final value = CgyyDetailAccess(
      hangzhou: HangzhouCgyyShellCallbacks(
        loadCaptcha: _session.hangzhouCgyyCaptcha,
        submit: (input) =>
            _guardWrite(() => _session.hangzhouCgyySubmitReservation(input)),
        cancel: (action, reason) => _guardWrite(
          () => _session.hangzhouCgyyCancelOrder(action, reason: reason),
        ),
      ),
      loadDefaults: preferences?.read,
      saveDefaults: preferences?.save,
      cancel: (action) => _guardWrite(() => _session.cgyyCancelOrder(action)),
      submit: (input) =>
          _guardWrite(() => _session.cgyySubmitReservation(input)),
    );
    _cache.cgyy = (owner: owner, value: value);
    return value;
  }

  LocalDataOwnerScope currentOwnerScope() {
    final generation = _session.accountGeneration;
    final accountKey =
        _session.user.value?.accountScope ??
        _session.user.value?.username ??
        '';
    return LocalDataOwnerScope(
      accountKey: accountKey,
      isCurrent: () =>
          !_session.isDisposed && _session.accountGeneration == generation,
    );
  }

  OwnerBundle ownerBundle() {
    final current = currentOwnerScope();
    final user = _session.user.value;
    final key = (
      current.accountKey,
      user?.accountScope,
      user?.schoolId,
      user?.username,
      _session.accountGeneration,
    );
    final cached = _cache.ownerBundle;
    if (cached != null && cached.key == key) {
      var ownerValid = true;
      try {
        cached.owner.checkCurrent();
      } on BackendException {
        ownerValid = false;
      }
      if (ownerValid) return cached;
    }
    final empty = current.accountKey.isEmpty;
    final localData = _localData();
    final aliases = <String>[
      if (user?.schoolId case final id? when id.isNotEmpty) id,
      if (user != null && user.username.isNotEmpty) user.username,
    ];
    final bundle = OwnerBundle(
      key: key,
      owner: current,
      onSavePlacePreference: empty
          ? null
          : (placeKey, value) => _savePlace(current, placeKey, value),
      onLoadBykcFilters: empty
          ? null
          : () => localData.readBykcFilters(current),
      onSaveBykcFilters: empty
          ? null
          : (value) => localData.saveBykcFilters(current, value),
      onLoadRecentFeatures: empty
          ? null
          : () => localData.readRecentFeatures(current),
      onSaveRecentFeatures: empty
          ? null
          : (value) => localData.saveRecentFeatures(current, value),
      onLogout: () => localData.logoutLocalOwner(current),
      onLogoutAndClearAccount: () =>
          localData.logoutAndClearLocalData(current, aliases: aliases),
    );
    _cache.ownerBundle = bundle;
    return bundle;
  }

  ({
    PlatformAppInformation? info,
    Future<String?> Function() loadVersion,
    Future<bool> Function(AppLink) openLink,
  })
  get appInfo => _cache.resolveAppInfo(_inputs().appInformation);

  AssignmentDetailAccess get assignmentAccess {
    final client = _session.activeClient;
    final currentInputs = _inputs();
    final key = (
      client,
      currentInputs.bhpanFilePicker,
      currentInputs.bhpanFileSaver,
      currentInputs.media.videoPlayback,
      currentInputs.urlOpener,
    );
    return _cache.resolveAssignmentAccess(
      key: key,
      create: () {
        final spocFiles = client?.spocFiles;
        final classroom = client?.classroom;
        final delivery = spocFiles == null
            ? null
            : SpocFilesDelivery(
                service: spocFiles,
                saver: currentInputs.bhpanFileSaver,
              );
        final filesAccess = spocFiles == null
            ? null
            : SpocFilesAccess(
                service: spocFiles,
                downloadFile: (file) =>
                    _guardWrite(() => delivery!.downloadAssignment(file)),
                downloadCourseFile: (file) =>
                    _guardWrite(() => delivery!.downloadCourse(file)),
              );
        final classroomAccess = classroom == null || spocFiles == null
            ? null
            : SpocClassroomAccess(
                service: classroom,
                courses: spocFiles.courses,
                openExternal: (uri) async {
                  final opener = currentInputs.urlOpener;
                  if (opener != null) {
                    await opener(uri);
                  } else {
                    await currentInputs.openExternalUrl(uri);
                  }
                },
                playback: currentInputs.media.videoPlayback,
                exportSlides: (slides, {onProgress}) =>
                    prepareClassroomSlideExport(
                      slides: slides,
                      saver: currentInputs.bhpanFileSaver,
                      onProgress: onProgress,
                    ),
              );
        return AssignmentDetailAccess(
          files: filesAccess,
          classroom: classroomAccess,
          submit: (action, path, name) => _guardWrite(
            () => _session.spocSubmitAssignment(
              action: action,
              path: path,
              name: name,
            ),
          ),
          pickFile: () => pickSpocSubmitFile(currentInputs.bhpanFilePicker),
        );
      },
    );
  }

  Future<FeatureResult> _loadScheduleTerms({
    FeatureId feature = FeatureId.schedule,
    bool forceRefresh = false,
  }) async {
    await _session.store.refreshCoreSlot(
      CoreSlotId.scheduleTerms,
      userInitiated: forceRefresh,
      forceRefresh: forceRefresh,
    );
    final slot = _session.store.scheduleTerms.value;
    if (slot.issue != null) throw slot.issue!;
    return slot.data ?? const FeatureResult.empty();
  }

  Future<FeatureResult> _loadScheduleWeeks(
    String termCode, {
    bool forceRefresh = false,
  }) async {
    final trimmed = termCode.trim();
    if (trimmed.isNotEmpty) {
      final key = ScheduleWeeksKey(trimmed);
      await _session.store.refreshDynamicSlot<FeatureResult>(
        key,
        userInitiated: forceRefresh,
        forceRefresh: forceRefresh,
      );
      final slot = _session.store.dynamicSlot<FeatureResult>(key).value;
      if (slot.issue != null) throw slot.issue!;
      return slot.data ?? const FeatureResult.empty();
    }
    await _session.store.refreshCoreSlot(
      CoreSlotId.scheduleWeeks,
      userInitiated: forceRefresh,
      forceRefresh: forceRefresh,
    );
    final slot = _session.store.scheduleWeeks.value;
    if (slot.issue != null) throw slot.issue!;
    return slot.data ?? const FeatureResult.empty();
  }

  ExamDetailAccess get examAccess =>
      _cache.resolveExamAccess(_loadScheduleTerms);

  ScheduleDetailAccess get scheduleAccess => _cache.resolveScheduleAccess(
    imports: const {},
    canSave: true,
    loadTerms: _loadScheduleTerms,
    loadWeeks: _loadScheduleWeeks,
    onSave: (termCode) => _session.store.refreshCoreSlot(
      CoreSlotId.importedSchedule,
      userInitiated: true,
      forceRefresh: true,
    ),
    onCancelImport: (_) {},
  );

  GradesDetailAccess get gradesAccess => _cache.resolveGradesAccess(
    loadAllGrades: ({bool forceRefresh = false, onProgress}) async {
      await _session.store.refreshCoreSlot(
        CoreSlotId.grades,
        userInitiated: forceRefresh,
        forceRefresh: forceRefresh,
      );
      final slot = _session.store.grades.value;
      if (slot.issue != null) throw slot.issue!;
      final res = slot.data;
      if (res?.overview is GraduateGradesOverview) {
        return projectGraduateAggregate(
          res!.overview! as GraduateGradesOverview,
          res.resolvedRoute,
          evidence: res.evidence,
        );
      }
      return GradesAggregate(
        currentTermCode: null,
        termsEvidence: res?.evidence,
        terms: [
          if (res != null) GradeTermRead(code: '', name: '当前学期', result: res),
        ],
      );
    },
  );

  LibbookDetailAccess get libbookAccess => _cache.resolveLibbookAccess(
    reserve: (action) => _guardWrite(() => _session.libbookReserve(action)),
    cancel: (action) =>
        _guardWrite(() => _session.libbookCancelBooking(action)),
  );

  EvaluationDetailAccess get evaluationAccess => _cache.resolveEvaluationAccess(
    submit: (targets) =>
        _guardWrite(() => _session.evaluationSubmitCourses(targets)),
  );

  ShellWriteInputs get shellWrite => ShellWriteInputs(
    enabled: true,
    onBhpanWrite: (mutation) =>
        _guardWrite(() => _session.bhpanWrite(mutation)),
  );

  ShellFileInputs get shellFiles {
    final currentInputs = _inputs();
    return ShellFileInputs(
      onPickBhpanFile: currentInputs.bhpanFilePicker.pick,
      onPickBhpanDownload: currentInputs.bhpanFileSaver.select,
      onPreviewBhpanFile: currentInputs.bhpanFilePreviewer.isAvailable
          ? currentInputs.bhpanFilePreviewer.select
          : null,
    );
  }

  ShellCampusInputs get shellCampus => ShellCampusInputs(
    campusAccountService: _bindings.campusAccountService,
    campusOverview: _bindings.campusOverview,
  );

  ShellLibraryInputs get shellLoans => ShellLibraryInputs(
    readLibraryLoans: _bindings.readLibraryLoans,
    onLibraryLoanRenew: (loanId) =>
        _guardWrite(() => _session.libraryLoanRenew(loanId)),
    libbookAccess: libbookAccess,
  );

  ShellReadInputs get shellReads => ShellReadInputs(
    snapshots: _bindings.initialSnapshots,
    snapshotListenables: _bindings.snapshotListenables,
    onRefresh: _bindings.refreshHome,
    onRetryFeature: _bindings.onRetryFeature,
    onFeatureQuery: _cache.resolveFeatureQuery(_bindings.onFeatureQuery),
  );

  ShellDetailInputs shellDetails(LocalDataOwnerScope owner) =>
      ShellDetailInputs(
        agenda: AgendaAccess(term: ''),
        examAccess: examAccess,
        scheduleAccess: scheduleAccess,
        gradesAccess: gradesAccess,
        ygdkAccess: ygdkAccess(owner),
        cgyyAccess: cgyyAccess(owner),
        signinAccess: signinAccess(owner),
        evaluationAccess: evaluationAccess,
        assignmentAccess: assignmentAccess,
        onBykcCourseAction: _cache.resolveBykcCourseAction(
          (operation, courseId) => _guardWrite(() async {
            final res = operation == WriteOperation.bykcSelectCourse
                ? await _session.bykcSelectCourse(
                    BykcSelectAction(
                      courseId: courseId,
                      eligibility: ActionEligibility.allowed,
                    ),
                  )
                : await _session.bykcDeselectCourse(
                    BykcDeselectAction(
                      courseId: courseId,
                      eligibility: ActionEligibility.allowed,
                    ),
                  );
            if (res.success) {
              _bindings.markBykcDynamicInvalidated();
            }
            return res;
          }),
        ),
        onBykcSign: _cache.resolveBykcSign(
          (action, {lat, lng}) => _guardWrite(() async {
            var nextLat = lat;
            var nextLng = lng;
            if (action.requiresCoordinates &&
                (nextLat == null || nextLng == null)) {
              final coords = await locationProvider.currentLocation();
              nextLat = coords?.lat;
              nextLng = coords?.lng;
            }
            return _session.bykcSignCourse(action, lat: nextLat, lng: nextLng);
          }),
        ),
      );
}
