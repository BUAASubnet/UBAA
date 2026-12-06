import 'dart:async';

import 'package:flutter/material.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_host/ubaa_host.dart';
import 'package:ubaa_platform/ubaa_platform.dart';
import 'package:ubaa_test_support/privacy.dart';
import 'package:ubaa_ui/ubaa_ui.dart';

/// 每次构造使用独立的已同意隐私协议的内存偏好，场景可传入自己的实例。
UbaaAppHost buildTestHost({
  BridgeAdapter? backend,
  Stream<bool>? networkChanges,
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
  ScheduleWidgetGateway? scheduleWidgetGateway,
  WidgetLaunchChannel? widgetLaunchChannel,
  Future<bool> Function(Uri url)? urlOpener,
  Key? key,
}) => UbaaAppHost(
  backend: backend,
  networkChanges: networkChanges,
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
  scheduleWidgetGateway: scheduleWidgetGateway,
  widgetLaunchChannel: widgetLaunchChannel,
  urlOpener: urlOpener,
  key: key,
);
