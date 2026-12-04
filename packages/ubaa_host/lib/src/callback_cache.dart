import 'package:flutter/foundation.dart' show mapEquals;
import 'package:flutter/material.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_platform/ubaa_platform.dart';
import 'package:ubaa_ui/ubaa_ui.dart';

class OwnerBundle {
  const OwnerBundle({
    required this.key,
    required this.owner,
    required this.onSavePlacePreference,
    required this.onLoadBykcFilters,
    required this.onSaveBykcFilters,
    required this.onLoadRecentFeatures,
    required this.onSaveRecentFeatures,
    required this.onLogout,
    required this.onLogoutAndClearAccount,
  });

  final Object key;
  final LocalDataOwnerScope owner;
  final Future<void> Function(String key, String value)? onSavePlacePreference;
  final Future<BykcCourseFilters?> Function()? onLoadBykcFilters;
  final Future<void> Function(BykcCourseFilters)? onSaveBykcFilters;
  final Future<List<FeatureId>> Function()? onLoadRecentFeatures;
  final Future<void> Function(List<FeatureId>)? onSaveRecentFeatures;
  final Future<void> Function() onLogout;
  final Future<void> Function() onLogoutAndClearAccount;
}

class HostCallbackCache {
  OwnerBundle? ownerBundle;
  ({Object key, SigninDetailAccess value})? signin;
  ({Object key, YgdkDetailAccess value})? ygdk;
  ({LocalDataOwnerScope owner, CgyyDetailAccess value})? cgyy;
  ({Object key, SpocFilesAccess value})? spocFiles;
  ({Object key, SpocClassroomAccess value})? spocClassroom;
  ({Object service, CloudPrintAccess value})? cloudPrint;
  ({
    SpocFilesAccess? files,
    SpocClassroomAccess? classroom,
    AssignmentDetailAccess value,
  })?
  assignment;
  ({
    AgendaService? service,
    AgendaFailure? failure,
    String term,
    bool hasEnsure,
    AgendaFileSaver saver,
    AgendaAccess value,
  })?
  agenda;
  ExamDetailAccess? exam;
  ({
    Map<String, ScheduleImportState> imports,
    bool canSave,
    ScheduleDetailAccess value,
  })?
  schedule;
  ({GradeScoreNotice? notice, ConnectionMode? route, GradesDetailAccess value})?
  grades;
  ({ThemeMode mode, UbaaAccent accent, UiAppearanceSettings value})? appearance;
  LibbookDetailAccess? libbook;
  ({bool canPrepare, EvaluationDetailAccess value})? evaluation;
  ({
    PlatformAppInformation? info,
    Future<String?> Function() loadVersion,
    Future<bool> Function(AppLink) openLink,
  })?
  appInfo;

  VoidCallback? _reconnect;
  Future<CacheUsageSummary> Function(String)? _readCacheUsage;
  Future<void> Function(FeatureId, FeatureQuery)? _featureQuery;
  Future<WriteIntent> Function(WriteOperation, int)? _prepareBykcWrite;
  BykcSignPreparer? _prepareBykcSignWrite;
  ValueChanged<RoutePolicy>? _routePolicyChanged;
  Future<FeatureResult> Function(bool)? _loadCgyyPurposes;

  void reset() {
    ownerBundle = null;
    signin = null;
    ygdk = null;
    cgyy = null;
    spocFiles = null;
    spocClassroom = null;
    cloudPrint = null;
    assignment = null;
    agenda = null;
    exam = null;
    schedule = null;
    grades = null;
    appearance = null;
    libbook = null;
    evaluation = null;
    appInfo = null;
    _reconnect = null;
    _readCacheUsage = null;
    _featureQuery = null;
    _prepareBykcWrite = null;
    _prepareBykcSignWrite = null;
    _routePolicyChanged = null;
    _loadCgyyPurposes = null;
  }

  Future<FeatureResult> Function(bool) loadCgyyPurposes(
    Future<FeatureResult> Function(bool) builder,
  ) => _loadCgyyPurposes ??= builder;

  VoidCallback resolveReconnect(VoidCallback builder) => _reconnect ??= builder;

  Future<CacheUsageSummary> Function(String) resolveReadCacheUsage(
    Future<CacheUsageSummary> Function(String) builder,
  ) => _readCacheUsage ??= builder;

  Future<void> Function(FeatureId, FeatureQuery) resolveFeatureQuery(
    Future<void> Function(FeatureId, FeatureQuery) builder,
  ) => _featureQuery ??= builder;

  Future<WriteIntent> Function(WriteOperation, int) resolvePrepareBykcWrite(
    Future<WriteIntent> Function(WriteOperation, int) builder,
  ) => _prepareBykcWrite ??= builder;

  BykcSignPreparer resolvePrepareBykcSignWrite(BykcSignPreparer builder) =>
      _prepareBykcSignWrite ??= builder;

  ValueChanged<RoutePolicy> resolveRoutePolicyChanged(
    ValueChanged<RoutePolicy> builder,
  ) => _routePolicyChanged ??= builder;

  ({
    PlatformAppInformation? info,
    Future<String?> Function() loadVersion,
    Future<bool> Function(AppLink) openLink,
  })
  resolveAppInfo(PlatformAppInformation? info) {
    final cached = appInfo;
    if (cached != null && identical(cached.info, info)) return cached;
    final resolved = info ?? SystemAppInformation();
    final next = (
      info: info,
      loadVersion: resolved.version,
      openLink: resolved.open,
    );
    appInfo = next;
    return next;
  }

  AssignmentDetailAccess resolveAssignmentAccess(
    SpocFilesAccess? files,
    SpocClassroomAccess? classroom,
    SpocSubmitPreparer prepare,
    SpocSubmitFilePicker pickFile,
  ) {
    final cached = assignment;
    if (cached != null &&
        identical(cached.files, files) &&
        identical(cached.classroom, classroom)) {
      return cached.value;
    }
    final value = AssignmentDetailAccess(
      files: files,
      classroom: classroom,
      prepare: prepare,
      pickFile: pickFile,
    );
    assignment = (files: files, classroom: classroom, value: value);
    return value;
  }

  AgendaAccess resolveAgendaAccess({
    required AgendaService? service,
    required AgendaFailure? failure,
    required String term,
    required VoidCallback onChanged,
    required AgendaSyncPrepare prepareSync,
    required Future<void> Function()? ensureSchedule,
    required AgendaFileSaver saver,
  }) {
    final hasEnsure = ensureSchedule != null;
    final cached = agenda;
    if (cached != null &&
        identical(cached.service, service) &&
        cached.failure == failure &&
        cached.term == term &&
        cached.hasEnsure == hasEnsure &&
        identical(cached.saver, saver)) {
      return cached.value;
    }
    final value = AgendaAccess(
      service: service,
      failure: failure,
      term: term,
      onChanged: onChanged,
      prepareSync: prepareSync,
      ensureSchedule: ensureSchedule,
      saveFile: (result, name, current) async {
        final saved = await saver.save(result.ics, name, current);
        return switch (saved) {
          AgendaFileResult.saved => '日历文件已保存',
          AgendaFileResult.cancelled => '已取消保存',
          AgendaFileResult.superseded => null,
          AgendaFileResult.savedBeforeScopeChange => null,
        };
      },
    );
    agenda = (
      service: service,
      failure: failure,
      term: term,
      hasEnsure: hasEnsure,
      saver: saver,
      value: value,
    );
    return value;
  }

  ExamDetailAccess resolveExamAccess(
    Future<FeatureResult> Function({FeatureId feature, bool forceRefresh})
    loadTerms,
  ) => exam ??= ExamDetailAccess(
    loadTerms: (forceRefresh) =>
        loadTerms(feature: FeatureId.exam, forceRefresh: forceRefresh),
  );

  ScheduleDetailAccess resolveScheduleAccess({
    required Map<String, ScheduleImportState> imports,
    required bool canSave,
    required Future<FeatureResult> Function({
      FeatureId feature,
      bool forceRefresh,
    })
    loadTerms,
    required Future<FeatureResult> Function(
      String termCode, {
      bool forceRefresh,
    })
    loadWeeks,
    required Future<void> Function(String termCode) onSave,
    required void Function(String termCode) onCancelImport,
  }) {
    final cached = schedule;
    if (cached != null &&
        cached.canSave == canSave &&
        mapEquals(cached.imports, imports)) {
      return cached.value;
    }
    final frozen = Map<String, ScheduleImportState>.unmodifiable(imports);
    final value = ScheduleDetailAccess(
      loadTerms: (forceRefresh) => loadTerms(forceRefresh: forceRefresh),
      loadWeeks: (term, forceRefresh) =>
          loadWeeks(term, forceRefresh: forceRefresh),
      imports: frozen,
      onSave: canSave ? onSave : null,
      onCancelImport: onCancelImport,
    );
    schedule = (imports: frozen, canSave: canSave, value: value);
    return value;
  }

  GradesDetailAccess resolveGradesAccess({
    required Future<GradesAggregate> Function({
      bool forceRefresh,
      void Function(GradesAggregate)? onProgress,
    })
    loadAllGrades,
    required GradeScoreNotice? scoreNotice,
    required ConnectionMode? checkRoute,
    required VoidCallback consumeNotice,
  }) {
    final cached = grades;
    if (cached != null &&
        cached.notice == scoreNotice &&
        cached.route == checkRoute) {
      return cached.value;
    }
    final value = GradesDetailAccess(
      loadAllGrades: (forceRefresh, onProgress) =>
          loadAllGrades(forceRefresh: forceRefresh, onProgress: onProgress),
      scoreNotice: scoreNotice,
      checkRoute: checkRoute,
      consumeNotice: consumeNotice,
    );
    grades = (notice: scoreNotice, route: checkRoute, value: value);
    return value;
  }

  UiAppearanceSettings resolveAppearance({
    required ThemeMode themeMode,
    required UbaaAccent accent,
    required ValueChanged<ThemeMode> onThemeModeChanged,
    required ValueChanged<UbaaAccent> onAccentChanged,
  }) {
    final cached = appearance;
    if (cached != null && cached.mode == themeMode && cached.accent == accent) {
      return cached.value;
    }
    final value = UiAppearanceSettings(
      themeMode: themeMode,
      onThemeModeChanged: onThemeModeChanged,
      accent: accent,
      onAccentChanged: onAccentChanged,
    );
    appearance = (mode: themeMode, accent: accent, value: value);
    return value;
  }

  LibbookDetailAccess resolveLibbookAccess({
    required Future<WriteIntent> Function(LibbookReserveAction) prepareReserve,
    required Future<WriteIntent> Function(LibbookCancelAction) prepareCancel,
  }) => libbook ??= LibbookDetailAccess(
    prepareReserve: prepareReserve,
    prepareCancel: prepareCancel,
  );

  EvaluationDetailAccess resolveEvaluationAccess({
    required bool canPrepare,
    required Future<WriteIntent> Function(List<EvaluationSubmitTarget>)
    prepareWrite,
  }) {
    final cached = evaluation;
    if (cached != null && cached.canPrepare == canPrepare) return cached.value;
    final value = EvaluationDetailAccess(
      prepareWrite: canPrepare ? prepareWrite : null,
    );
    evaluation = (canPrepare: canPrepare, value: value);
    return value;
  }
}
