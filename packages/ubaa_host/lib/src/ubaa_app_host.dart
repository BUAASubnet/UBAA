import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart' show kReleaseMode;
import 'package:flutter/material.dart';
import 'package:ubaa_app/app_service_host.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_platform/ubaa_platform.dart';
import 'package:ubaa_platform/ubaa_platform.dart'
    as platform
    show openExternalUrl;
import 'package:ubaa_ui/ubaa_ui.dart';

import 'callback_cache.dart';
import 'coordinators/app_service_popups.dart';
import 'coordinators/app_service_sync.dart';
import 'coordinators/appearance.dart';
import 'coordinators/feature_access.dart';
import 'coordinators/home_feedback.dart';
import 'coordinators/host_stores.dart';
import 'coordinators/login_presenter.dart';
import 'coordinators/place_preferences.dart';
import 'coordinators/schedule_widgets.dart';
import 'crash_handlers.dart';
import 'host_config.dart';
import 'local_data.dart';
import 'phase_home.dart';
import 'session_bindings.dart';
import 'startup_feedback.dart';

export 'startup_feedback.dart' show UbaaBootSplash;

part 'callbacks.dart';
part 'lifecycle.dart';
part 'startup.dart';

const _expectedBridgeHello = 'UBAA FRB 2.13.0 ready';

/// 按固定顺序初始化平台边界并启动共享宿主。
Future<void> bootstrapUbaaHost({
  required void Function() ensureFlutterInitialized,
  required Future<void> Function() initializeSdk,
  required String Function() debugHello,
  required Future<PlatformCapabilities> Function(GlobalKey<NavigatorState>)
  createCapabilities,
  required void Function(Widget app) runApplication,
  Future<ThemeMode> Function()? readThemeMode,
  Future<UbaaAccent> Function()? readAccent,
  PreferenceValues? preferenceValues,
  PlatformAppInformation? appInformation,
  DiagnosticReportExporter reportExporter = const DiagnosticReportExporter(),
}) async {
  ensureFlutterInitialized();
  final preferences = preferenceValues ?? PluginPreferenceValues();
  final information = appInformation ?? SystemAppInformation();
  final diagnostics = newStartupDiagnostics(preferences);
  unawaited(readDiagnosticVersion(diagnostics, information));
  final (themeMode, accent, resolvedAppearance) = await _readStartupAppearance(
    preferences,
    readThemeMode,
    readAccent,
  );
  if (resolvedAppearance) markStartupAppearanceResolved(diagnostics);
  final navigatorKey = GlobalKey<NavigatorState>();
  var stage = DiagnosticInitializationStage.sdk;
  Future<void> openPlatform() async {
    final capabilities = await createCapabilities(navigatorKey);
    runApplication(
      UbaaAppHost(
        credentialVault: capabilities.credentialVault,
        localAccountStore: capabilities.secureMaterials?.isAvailable == true
            ? SecureLocalAccountStore(capabilities.secureMaterials!)
            : null,
        media: UbaaHostMedia(
          photoPicker: capabilities.photoPicker,
          permissionGateway: capabilities.permissionGateway,
          locationProvider: capabilities.locationProvider,
          galleryImageSaver: capabilities.galleryImageSaver,
          qrScanner: capabilities.qrScanner,
          videoPlayback: capabilities.videoPlayback,
        ),
        initialThemeMode: themeMode,
        initialAccent: accent,
        preferenceValues: preferences,
        appInformation: information,
        navigatorKey: navigatorKey,
        diagnosticReportExporter: reportExporter,
        startupDiagnostics: diagnostics,
        materialRecovery: capabilities.materialRecovery,
      ),
    );
  }

  void showSplash() =>
      runApplication(UbaaBootSplash(themeMode: themeMode, accent: accent));
  void showFailure(Object error, StackTrace stackTrace) {
    final failure = recordStartupError(diagnostics, stage, error, stackTrace);
    runApplication(
      startupApplication(
        themeMode: themeMode,
        accent: accent,
        reportExporter: reportExporter,
        openLink: information.open,
        home: StartupFailure(
          error: failure,
          stage: stage,
          diagnostics: diagnostics,
          showRestartHint: error is! MaterialTransactionUnrecoverable,
          retryLabel: '重试启动',
          onRetry:
              stage == DiagnosticInitializationStage.platformCapabilities &&
                  error is SecureMaterialException &&
                  error is! MaterialTransactionUnrecoverable
              ? () async {
                  showSplash();
                  try {
                    await openPlatform();
                  } on Object catch (error, stackTrace) {
                    showFailure(error, stackTrace);
                  }
                }
              : null,
        ),
      ),
    );
  }

  showSplash();
  try {
    await initializeSdk();
    stage = DiagnosticInitializationStage.bridgeCheck;
    assert(debugHello() == _expectedBridgeHello);
    stage = DiagnosticInitializationStage.platformCapabilities;
    await openPlatform();
  } on Object catch (error, stackTrace) {
    showFailure(error, stackTrace);
    rethrow;
  }
}

Future<(ThemeMode, UbaaAccent, bool)> _readStartupAppearance(
  PreferenceValues preferences,
  Future<ThemeMode> Function()? readThemeMode,
  Future<UbaaAccent> Function()? readAccent,
) async {
  final themeStore = ThemePreferenceStore(values: preferences);
  final (theme, accent) = await (
    _readStartupPreference(
      readThemeMode ??
          () async => ThemeMode.values.byName(await themeStore.read()),
      ThemeMode.system,
    ),
    _readStartupPreference(
      readAccent ?? () async => UbaaAccent.parse(await themeStore.readAccent()),
      UbaaAccent.blue,
    ),
  ).wait;
  return (theme.value, accent.value, theme.resolved && accent.resolved);
}

Future<({T value, bool resolved})> _readStartupPreference<T>(
  Future<T> Function() read,
  T fallback,
) async {
  try {
    var timedOut = false;
    final value = await Future<T>.sync(read).timeout(
      const Duration(milliseconds: 300),
      onTimeout: () {
        timedOut = true;
        return fallback;
      },
    );
    return (value: value, resolved: !timedOut);
  } on Object {
    return (value: fallback, resolved: false);
  }
}

/// Flutter 与 HarmonyOS 共用的应用组合根。
class UbaaAppHost extends StatefulWidget {
  const UbaaAppHost({
    this.backend,
    this.backendFactory,
    this.networkChanges,
    this.credentialVault,
    this.localAccountStore,
    this.media = const UbaaHostMedia(),
    this.initialDestination = UiDestination.home,
    this.agendaFileSaver = const SystemAgendaFileSaver(),
    this.diagnosticReportExporter = const DiagnosticReportExporter(),
    this.bhpanFilePicker = const SystemBhpanFilePicker(),
    this.bhpanFileSaver = const SystemBhpanFileSaver(),
    this.bhpanFilePreviewer = const SystemBhpanFilePreviewer(),
    this.initialThemeMode = ThemeMode.system,
    this.initialAccent = UbaaAccent.blue,
    this.nativeThemeSync,
    this.telemetry,
    this.reminderStore,
    this.gradeScoreStore,
    this.bykcFilterStore,
    this.cgyyDefaultsStore,
    this.recentFeatureStore,
    this.preferenceValues,
    this.appInformation,
    this.startupDiagnostics,
    this.materialRecovery,
    this.onReadSchedulerTrace,
    this.onGradeCheckComplete,
    this.scheduleWidgetGateway,
    this.widgetLaunchChannel,
    this.urlOpener,
    this.navigatorKey,
    super.key,
  });

  final BridgeAdapter? backend;
  final Stream<bool>? networkChanges;
  final FutureOr<BridgeAdapter> Function()? backendFactory;
  final CredentialVault? credentialVault;
  final LocalAccountStore? localAccountStore;
  final UbaaHostMedia media;
  final UiDestination initialDestination;
  final AgendaFileSaver agendaFileSaver;
  final DiagnosticReportExporter diagnosticReportExporter;
  final BhpanFilePicker bhpanFilePicker;
  final BhpanFileSaver bhpanFileSaver;
  final BhpanFilePreviewer bhpanFilePreviewer;
  final ThemeMode initialThemeMode;
  final UbaaAccent initialAccent;
  final NativeThemeSync? nativeThemeSync;
  final TelemetryClient? telemetry;
  final YgdkReminderStore? reminderStore;
  final GradeScoreStore? gradeScoreStore;
  final BykcCourseFilterStore? bykcFilterStore;
  final CgyyReservationDefaultsStore? cgyyDefaultsStore;
  final RecentFeatureStore? recentFeatureStore;
  final PreferenceValues? preferenceValues;
  final PlatformAppInformation? appInformation;
  final LocalDiagnostics? startupDiagnostics;
  final MaterialTransactionRecovery? materialRecovery;
  final void Function(Object trace)? onReadSchedulerTrace;
  final void Function(bool persisted)? onGradeCheckComplete;
  final ScheduleWidgetGateway? scheduleWidgetGateway;
  final WidgetLaunchChannel? widgetLaunchChannel;
  final GlobalKey<NavigatorState>? navigatorKey;
  final Future<bool> Function(Uri url)? urlOpener;

  Future<bool> openExternalUrl(Uri url) =>
      (urlOpener ?? platform.openExternalUrl)(url);

  @override
  State<UbaaAppHost> createState() => _UbaaAppHostState();
}
