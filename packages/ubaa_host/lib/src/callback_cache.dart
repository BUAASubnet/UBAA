import 'package:flutter/foundation.dart' show ValueListenable, mapEquals;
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
  ({Object key, AssignmentDetailAccess value})? assignment;
  ExamDetailAccess? exam;
  ({
    ValueListenable<AgendaLiveState> liveState,
    AgendaService? service,
    AgendaFailure? failure,
    String term,
    int revision,
    bool hasEnsure,
    AgendaFileSaver saver,
    AgendaAccess value,
  })?
  agenda;
  ({CloudPrintService service, CloudPrintAccess value})? cloudPrint;
  ({
    Map<String, ScheduleImportState> imports,
    bool canSave,
    ScheduleDetailAccess value,
  })?
  schedule;
  ({GradeScoreNotice? notice, GradesDetailAccess value})? grades;
  ({ThemeMode mode, UbaaAccent accent, UiAppearanceSettings value})? appearance;
  LibbookDetailAccess? libbook;
  EvaluationDetailAccess? evaluation;
  ({
    PlatformAppInformation? info,
    Future<String?> Function() loadVersion,
    Future<bool> Function(AppLink) openLink,
  })?
  appInfo;

  VoidCallback? _reconnect;
  Future<CacheUsageSummary> Function(String)? _readCacheUsage;
  Future<void> Function(FeatureId, FeatureQuery)? _featureQuery;
  Future<ActionResult> Function(WriteOperation, int)? _bykcCourseAction;
  BykcSignExecutor? _bykcSign;

  void reset() {
    ownerBundle = null;
    signin = null;
    ygdk = null;
    cgyy = null;
    assignment = null;
    exam = null;
    schedule = null;
    grades = null;
    agenda = null;
    cloudPrint = null;
    appearance = null;
    libbook = null;
    evaluation = null;
    appInfo = null;
    _reconnect = null;
    _readCacheUsage = null;
    _featureQuery = null;
    _bykcCourseAction = null;
    _bykcSign = null;
  }

  VoidCallback resolveReconnect(VoidCallback builder) => _reconnect ??= builder;

  Future<CacheUsageSummary> Function(String) resolveReadCacheUsage(
    Future<CacheUsageSummary> Function(String) builder,
  ) => _readCacheUsage ??= builder;

  Future<void> Function(FeatureId, FeatureQuery) resolveFeatureQuery(
    Future<void> Function(FeatureId, FeatureQuery) builder,
  ) => _featureQuery ??= builder;

  Future<ActionResult> Function(WriteOperation, int) resolveBykcCourseAction(
    Future<ActionResult> Function(WriteOperation, int) builder,
  ) => _bykcCourseAction ??= builder;

  BykcSignExecutor resolveBykcSign(BykcSignExecutor builder) =>
      _bykcSign ??= builder;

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

  AssignmentDetailAccess resolveAssignmentAccess({
    required Object key,
    required AssignmentDetailAccess Function() create,
  }) {
    final cached = assignment;
    if (cached != null && cached.key == key) return cached.value;
    final value = create();
    assignment = (key: key, value: value);
    return value;
  }

  AgendaAccess resolveAgendaAccess({
    required ValueListenable<AgendaLiveState> liveState,
    required VoidCallback onChanged,
    required AgendaSyncPrepare prepareSync,
    required Future<void> Function()? ensureSchedule,
    required AgendaFileSaver saver,
  }) {
    final hasEnsure = ensureSchedule != null;
    final live = liveState.value;
    final cached = agenda;
    if (cached != null &&
        identical(cached.liveState, liveState) &&
        identical(cached.service, live.service) &&
        cached.failure == live.failure &&
        cached.term == live.term &&
        cached.revision == live.revision &&
        cached.hasEnsure == hasEnsure &&
        identical(cached.saver, saver)) {
      return cached.value;
    }
    final value = AgendaAccess(
      service: live.service,
      failure: live.failure,
      term: live.term,
      liveState: liveState,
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
      liveState: liveState,
      service: live.service,
      failure: live.failure,
      term: live.term,
      revision: live.revision,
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
    GradeScoreNotice? scoreNotice,
    VoidCallback? consumeNotice,
  }) {
    final cached = grades;
    if (cached != null && cached.notice == scoreNotice) {
      return cached.value;
    }
    final value = GradesDetailAccess(
      loadAllGrades: (forceRefresh, onProgress) =>
          loadAllGrades(forceRefresh: forceRefresh, onProgress: onProgress),
      scoreNotice: scoreNotice,
      consumeNotice: consumeNotice,
    );
    grades = (notice: scoreNotice, value: value);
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
    required Future<ActionResult> Function(LibbookReserveAction) reserve,
    required Future<ActionResult> Function(LibbookCancelAction) cancel,
  }) => libbook ??= LibbookDetailAccess(reserve: reserve, cancel: cancel);

  EvaluationDetailAccess resolveEvaluationAccess({
    required Future<ActionResult> Function(List<EvaluationSubmitTarget>) submit,
  }) => evaluation ??= EvaluationDetailAccess(submit: submit);
}
