import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_test_support/recovery.dart' show pumpRecoveryUntil;
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_app/host.dart';
import 'package:ubaa_app/platform.dart';
import 'package:ubaa_test_support/privacy.dart';
import 'package:ubaa_app/ui.dart';

/// 每次构造使用独立的已同意隐私协议的内存偏好，场景可传入自己的实例。
UbaaAppHost buildTestHost({
  BridgeAdapter? backend,
  Stream<bool>? networkChanges,
  LocalNetworkMonitor? networkMonitor,
  FutureOr<BridgeAdapter> Function()? backendFactory,
  CredentialVault? credentialVault,
  LocalAccountStore? localAccountStore,
  PlatformPhotoPicker? photoPicker,
  PlatformQrScanner qrScanner = const UnavailableQrScanner(),
  GalleryImageSaver galleryImageSaver = const UnavailableGalleryImageSaver(),
  VideoPlaybackCapability videoPlayback = const UnavailableVideoPlayback(),
  PlatformPermissionGateway? permissionGateway,
  PlatformLocationProvider? locationProvider,
  UiDestination initialDestination = UiDestination.home,
  DiagnosticReportExporter diagnosticReportExporter =
      const DiagnosticReportExporter(),
  BhpanFilePicker bhpanFilePicker = const SystemBhpanFilePicker(),
  BhpanFileSaver bhpanFileSaver = const SystemBhpanFileSaver(),
  BhpanFilePreviewer bhpanFilePreviewer = const SystemBhpanFilePreviewer(),
  ThemeMode initialThemeMode = ThemeMode.system,
  NativeThemeSync? nativeThemeSync,
  TelemetryClient? telemetry,
  YgdkReminderStore? reminderStore,
  GradeScoreStore? gradeScoreStore,
  BykcCourseFilterStore? bykcFilterStore,
  CgyyReservationDefaultsStore? cgyyDefaultsStore,
  RecentFeatureStore? recentFeatureStore,
  PreferenceValues? preferenceValues,
  PlatformAppInformation? appInformation,
  LocalDiagnostics? startupDiagnostics,
  MaterialTransactionRecovery? materialRecovery,
  ScheduleWidgetGateway? scheduleWidgetGateway,
  SystemCalendarGateway? systemCalendarGateway,
  SystemCalendarSyncStore? systemCalendarStore,
  WidgetLaunchChannel? widgetLaunchChannel,
  Future<bool> Function(Uri url)? urlOpener,
  DateTime? splashShownAt,
  Duration minimumSplashDuration = Duration.zero,
  Duration splashTransitionDuration = Duration.zero,
  Key? key,
}) => UbaaAppHost(
  backend: backend,
  networkChanges: networkChanges,
  networkMonitor: networkMonitor,
  backendFactory: backendFactory,
  credentialVault: credentialVault,
  localAccountStore: localAccountStore,
  media: UbaaHostMedia(
    photoPicker: photoPicker,
    permissionGateway: permissionGateway,
    locationProvider: locationProvider,
    qrScanner: qrScanner,
    galleryImageSaver: galleryImageSaver,
    videoPlayback: videoPlayback,
  ),
  initialDestination: initialDestination,
  diagnosticReportExporter: diagnosticReportExporter,
  bhpanFilePicker: bhpanFilePicker,
  bhpanFileSaver: bhpanFileSaver,
  bhpanFilePreviewer: bhpanFilePreviewer,
  initialThemeMode: initialThemeMode,
  nativeThemeSync: nativeThemeSync,
  telemetry: telemetry,
  reminderStore: reminderStore,
  gradeScoreStore: gradeScoreStore,
  bykcFilterStore: bykcFilterStore,
  cgyyDefaultsStore: cgyyDefaultsStore,
  recentFeatureStore: recentFeatureStore,
  preferenceValues: preferenceValues ?? acceptedPrivacyPreferences(),
  appInformation: appInformation,
  startupDiagnostics: startupDiagnostics,
  materialRecovery: materialRecovery,
  scheduleWidgetGateway: scheduleWidgetGateway,
  systemCalendarGateway: systemCalendarGateway,
  systemCalendarStore: systemCalendarStore,
  widgetLaunchChannel: widgetLaunchChannel,
  urlOpener: urlOpener,
  splashShownAt: splashShownAt,
  minimumSplashDuration: minimumSplashDuration,
  splashTransitionDuration: splashTransitionDuration,
  key: key,
);

Future<void> pumpHostLogout(
  WidgetTester tester,
  Future<void> Function() logout,
) async {
  await tester.runAsync(() async {
    var finished = false;
    final closing = logout().whenComplete(() => finished = true);
    await pumpRecoveryUntil(tester, () => finished, settle: false);
    await closing;
  });
}
