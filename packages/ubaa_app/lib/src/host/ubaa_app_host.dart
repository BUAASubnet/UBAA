import 'dart:async';
import 'dart:io' show HttpOverrides;

import 'package:clock/clock.dart';
import 'package:flutter/foundation.dart' show kReleaseMode;
import 'package:flutter/material.dart';
import 'package:ubaa_app/app_service_host.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_app/platform.dart' as platform show openExternalUrl;

import 'coordinators/app_service_popups.dart';
import 'coordinators/app_service_sync.dart';
import 'coordinators/appearance.dart';
import 'coordinators/feature_access.dart';
import 'coordinators/home_feedback.dart';
import 'coordinators/host_stores.dart';
import 'coordinators/login_presenter.dart';
import 'coordinators/telemetry_recorder.dart';
import 'crash_handlers.dart';
import 'local_data.dart';
import 'issue_access.dart';
import 'phase_home.dart';
import 'startup_feedback.dart';

export 'startup_feedback.dart' show UbaaBootSplash;

part 'callbacks.dart';
part 'lifecycle.dart';
part 'startup.dart';

const _expectedBridgeHello = 'UBAA FRB 2.13.0';

final class _DirectHttpOverrides extends HttpOverrides {
  @override
  String findProxyFromEnvironment(Uri url, Map<String, String>? environment) =>
      'DIRECT';
}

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
  final startup = Stopwatch()..start();
  ensureFlutterInitialized();
  // 六端 Dart 层 HTTP 客户端也不跟随系统或环境代理，与 Rust 传输层保持一致。
  if (HttpOverrides.current == null) {
    HttpOverrides.global = _DirectHttpOverrides();
  }
  final preferences = preferenceValues ?? PluginPreferenceValues();
  final information = appInformation ?? SystemAppInformation();
  final diagnostics = newStartupDiagnostics(preferences);
  final recorder = HostTelemetryRecorder(diagnostics, startup: startup);
  final handlers = DartCrashHandlers.install(recorder.crash);
  unawaited(readDiagnosticVersion(diagnostics, information));
  final (themeMode, accent, adjustMidnightDeadline, resolvedAppearance) =
      await readStartupAppearance(preferences, readThemeMode, readAccent);
  if (resolvedAppearance) markStartupAppearanceResolved(diagnostics);
  final navigatorKey = GlobalKey<NavigatorState>();
  DateTime? splashShownAt;
  var stage = DiagnosticInitializationStage.sdk;
  Future<void> openPlatform() async {
    final capabilities = await createCapabilities(navigatorKey);
    runApplication(
      UbaaAppHost(
        credentialVault: capabilities.credentialVault,
        localAccountStore:
            capabilities.accountStore ??
            (capabilities.secureMaterials?.isAvailable == true
                ? LocalAccountStateStore(capabilities.secureMaterials!)
                : null),
        media: _platformMedia(capabilities),
        initialThemeMode: themeMode,
        initialAccent: accent,
        initialAdjustMidnightDeadline: adjustMidnightDeadline,
        preferenceValues: preferences,
        appInformation: information,
        navigatorKey: navigatorKey,
        diagnosticReportExporter: reportExporter,
        startupDiagnostics: diagnostics,
        startupRecorder: recorder,
        startupHandlers: handlers,
        materialRecovery: capabilities.materialRecovery,
        splashShownAt: splashShownAt,
        minimumSplashDuration: const Duration(milliseconds: 450),
        splashTransitionDuration: const Duration(milliseconds: 240),
      ),
    );
  }

  void showSplash() {
    splashShownAt ??= clock.now();
    runApplication(UbaaBootSplash(themeMode: themeMode, accent: accent));
  }

  void showFailure(Object error, StackTrace stackTrace) {
    final failure = recordStartupError(diagnostics, stage, error, stackTrace);
    runApplication(
      startupApplication(
        diagnostics: diagnostics,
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

UbaaHostMedia _platformMedia(PlatformCapabilities capabilities) =>
    UbaaHostMedia(
      photoPicker: capabilities.photoPicker,
      permissionGateway: capabilities.permissionGateway,
      locationProvider: capabilities.locationProvider,
      galleryImageSaver: capabilities.galleryImageSaver,
      qrScanner: capabilities.qrScanner,
      videoPlayback: capabilities.videoPlayback,
      webView: capabilities.webView,
    );

/// Flutter 与 HarmonyOS 共用的应用组合根。
class UbaaAppHost extends StatefulWidget {
  const UbaaAppHost({
    this.backend,
    this.backendFactory,
    this.networkChanges,
    this.networkMonitor,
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
    this.initialAdjustMidnightDeadline = false,
    this.nativeThemeSync,
    this.telemetry,
    this.reminderStore,
    this.systemCalendarStore,
    this.gradeScoreStore,
    this.bykcFilterStore,
    this.cgyyDefaultsStore,
    this.recentFeatureStore,
    this.preferenceValues,
    this.appInformation,
    this.startupDiagnostics,
    this.startupRecorder,
    this.startupHandlers,
    this.materialRecovery,
    this.onGradeCheckComplete,
    this.scheduleWidgetGateway,
    this.systemCalendarGateway,
    this.widgetLaunchChannel,
    this.urlOpener,
    this.navigatorKey,
    this.splashShownAt,
    this.minimumSplashDuration = Duration.zero,
    this.splashTransitionDuration = Duration.zero,
    super.key,
  });

  final BridgeAdapter? backend;
  final Stream<bool>? networkChanges;
  final LocalNetworkMonitor? networkMonitor;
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
  final bool initialAdjustMidnightDeadline;
  final NativeThemeSync? nativeThemeSync;
  final TelemetryClient? telemetry;
  final YgdkReminderStore? reminderStore;
  final SystemCalendarSyncStore? systemCalendarStore;
  final GradeScoreStore? gradeScoreStore;
  final BykcCourseFilterStore? bykcFilterStore;
  final CgyyReservationDefaultsStore? cgyyDefaultsStore;
  final RecentFeatureStore? recentFeatureStore;
  final PreferenceValues? preferenceValues;
  final PlatformAppInformation? appInformation;
  final LocalDiagnostics? startupDiagnostics;
  final HostTelemetryRecorder? startupRecorder;
  final DartCrashHandlers? startupHandlers;
  final MaterialTransactionRecovery? materialRecovery;
  final void Function(bool persisted)? onGradeCheckComplete;
  final ScheduleWidgetGateway? scheduleWidgetGateway;
  final SystemCalendarGateway? systemCalendarGateway;
  final WidgetLaunchChannel? widgetLaunchChannel;
  final GlobalKey<NavigatorState>? navigatorKey;
  final Future<bool> Function(Uri url)? urlOpener;
  final DateTime? splashShownAt;
  final Duration minimumSplashDuration;
  final Duration splashTransitionDuration;

  Future<bool> openExternalUrl(Uri url) =>
      (urlOpener ?? platform.openExternalUrl)(url);

  @override
  State<UbaaAppHost> createState() => _UbaaAppHostState();
}
