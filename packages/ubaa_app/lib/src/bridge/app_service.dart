import 'package:ubaa_bindings/ubaa_bindings.dart'
    as rust
    show AppAnnouncementLevel, AppUpdateStatus;
import 'package:ubaa_bindings/ubaa_bindings.dart'
    show
        BridgeAppAnnouncement,
        BridgeAppService,
        BridgeAppServiceConsent,
        EraseAttempt,
        BridgeAppServiceState,
        BridgeAppUpdate,
        BridgeUpdateAsset,
        UpdateActiveSource,
        BridgeUpdateDownloadEvent,
        BridgeUpdateDownloadEventKind,
        UpdateDownloadSource,
        ErrorKind,
        CounterEvent,
        CounterResult,
        ErrorEvent,
        Feature,
        Route,
        TimingBucket,
        TimingMetric;
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/telemetry.dart';

AppServiceView bridgeAppServiceView(BridgeAppServiceState state) =>
    AppServiceView(
      available: state.available,
      telemetryAllowed: state.telemetryAllowed,
      consent: switch (state.consent) {
        BridgeAppServiceConsent.unasked => AppServiceConsent.unasked,
        BridgeAppServiceConsent.agreed => AppServiceConsent.agreed,
        BridgeAppServiceConsent.reconsentRequired =>
          AppServiceConsent.reconsentRequired,
      },
      policyVersion: state.policyVersion,
      agreedPolicyVersion: state.agreedPolicyVersion,
      telemetryEnabled: state.telemetryEnabled,
      canErase: state.canErase,
      erase: state.erasePending
          ? AppServiceEraseStatus.pending
          : AppServiceEraseStatus.idle,
      update: state.update == null ? null : _updateView(state.update!),
      announcements: List.unmodifiable(state.announcements.map(_announcement)),
    );

AppUpdateView _updateView(BridgeAppUpdate update) => AppUpdateView(
  status: switch (update.status) {
    rust.AppUpdateStatus.upToDate => AppUpdateStatus.upToDate,
    rust.AppUpdateStatus.updateAvailable => AppUpdateStatus.updateAvailable,
    rust.AppUpdateStatus.updateRequired => AppUpdateStatus.updateRequired,
    rust.AppUpdateStatus.unknown => AppUpdateStatus.unknown,
  },
  latestVersion: update.latestVersion,
  firstSeenAgeHours: update.firstSeenAgeHours,
  minSupportedVersion: update.minSupportedVersion,
  url: _httpsUrl(update.url),
  releaseNotes: update.releaseNotes,
  gateActive: update.gateActive,
  availableDismissed: update.availableDismissed,
);

AppAnnouncement _announcement(BridgeAppAnnouncement item) => AppAnnouncement(
  id: item.id,
  level: switch (item.level) {
    rust.AppAnnouncementLevel.popup => AppAnnouncementLevel.popup,
    rust.AppAnnouncementLevel.banner => AppAnnouncementLevel.banner,
  },
  title: item.title,
  body: item.body,
  linkUrl: _httpsUrl(item.linkUrl),
  linkText: item.linkText,
  confirmText: item.confirmText,
  startsAt: DateTime.parse(item.startsAt),
  endsAt: item.endsAt == null ? null : DateTime.parse(item.endsAt!),
);

Uri? _httpsUrl(String? value) {
  if (value == null) return null;
  final url = Uri.tryParse(value);
  return url != null && url.isScheme('https') && url.host.isNotEmpty
      ? url
      : null;
}

AppServiceEraseOutcome bridgeAppServiceErase(EraseAttempt outcome) =>
    switch (outcome) {
      EraseAttempt.completed => AppServiceEraseOutcome.succeeded,
      EraseAttempt.pending => AppServiceEraseOutcome.pending,
      EraseAttempt.notAttempted => AppServiceEraseOutcome.unavailable,
    };

Feature telemetryFeatureFromId(FeatureId id) => switch (id) {
  FeatureId.schedule => Feature.schedule,
  FeatureId.exam => Feature.exam,
  FeatureId.grades => Feature.grades,
  FeatureId.bykc => Feature.bykc,
  FeatureId.classroom => Feature.classroom,
  FeatureId.spoc => Feature.spoc,
  FeatureId.judge => Feature.judge,
  FeatureId.libbook => Feature.libbook,
  FeatureId.signin => Feature.signin,
  FeatureId.cgyy => Feature.cgyy,
  FeatureId.hangzhouCgyy => Feature.hangzhouCgyy,
  FeatureId.ygdk => Feature.ygdk,
  FeatureId.evaluation => Feature.evaluation,
};

String telemetryFeatureWireName(Feature feature) => switch (feature) {
  Feature.app => 'app',
  Feature.auth => 'auth',
  Feature.schedule => 'schedule',
  Feature.exam => 'exam',
  Feature.grades => 'grades',
  Feature.bykc => 'bykc',
  Feature.classroom => 'classroom',
  Feature.spoc => 'spoc',
  Feature.judge => 'judge',
  Feature.libbook => 'libbook',
  Feature.signin => 'signin',
  Feature.cgyy => 'cgyy',
  Feature.hangzhouCgyy => 'hangzhou_cgyy',
  Feature.ygdk => 'ygdk',
  Feature.evaluation => 'evaluation',
  Feature.cloudPrint => 'cloud_print',
  Feature.bhpan => 'bhpan',
  Feature.ihome => 'ihome',
  Feature.portal => 'portal',
  Feature.network => 'network',
  Feature.finance => 'finance',
  Feature.healthCloud => 'health_cloud',
  Feature.libraryLoans => 'library_loans',
  Feature.dormitory => 'dormitory',
  Feature.repair => 'repair',
  Feature.mail => 'mail',
  Feature.assistant => 'assistant',
  Feature.agenda => 'agenda',
  Feature.courseHub => 'course_hub',
  Feature.appUpdate => 'app_update',
  Feature.widget => 'widget',
};

final _featureByWire = <String, Feature>{
  for (final feature in Feature.values)
    telemetryFeatureWireName(feature): feature,
};

Feature? telemetryFeatureFromWire(Object? wireName) => _featureByWire[wireName];

CounterEvent? _counterEvent(String name) => switch (name) {
  TelemetryEvents.appStarted => CounterEvent.appStarted,
  TelemetryEvents.authStarted => CounterEvent.authStarted,
  TelemetryEvents.authSucceeded => CounterEvent.authSucceeded,
  TelemetryEvents.sessionExpired => CounterEvent.sessionExpired,
  TelemetryEvents.routeResolved => CounterEvent.routeResolved,
  TelemetryEvents.routeFallback => CounterEvent.routeFallback,
  TelemetryEvents.authRecovered => CounterEvent.authRecovered,
  TelemetryEvents.cacheRead => CounterEvent.cacheRead,
  TelemetryEvents.featureLoaded => CounterEvent.featureLoaded,
  TelemetryEvents.writeCompleted => CounterEvent.writeCompleted,
  TelemetryEvents.featureOpened => CounterEvent.featureOpened,
  _ => null,
};

ErrorEvent? _errorEvent(String name) => switch (name) {
  TelemetryEvents.authFailed => ErrorEvent.authFailed,
  TelemetryEvents.featureFailed => ErrorEvent.featureFailed,
  TelemetryEvents.writeFailed => ErrorEvent.writeFailed,
  TelemetryEvents.uiErrorShown => ErrorEvent.uiErrorShown,
  TelemetryEvents.crash => ErrorEvent.crash,
  _ => null,
};

TimingMetric? _timingMetric(String name) => switch (name) {
  TelemetryMetrics.coldStart => TimingMetric.coldStart,
  TelemetryMetrics.firstContent => TimingMetric.firstContent,
  TelemetryMetrics.auth => TimingMetric.auth,
  TelemetryMetrics.featureLoad => TimingMetric.featureLoad,
  TelemetryMetrics.writeCommit => TimingMetric.writeCommit,
  TelemetryMetrics.assistantTurn => TimingMetric.assistantTurn,
  _ => null,
};

Route? _route(Object? value) => switch (value) {
  'direct' => Route.direct,
  'webvpn' => Route.webvpn,
  'none' => Route.none,
  _ => null,
};

CounterResult? _counterResult(Object? value) => switch (value) {
  'success' => CounterResult.success,
  'empty' => CounterResult.empty,
  'failure' => CounterResult.failure,
  'partial' => CounterResult.partial,
  _ => null,
};

ErrorKind? _errorKind(Object? value) => switch (value) {
  'input' => ErrorKind.input,
  'authentication' => ErrorKind.authentication,
  'network' => ErrorKind.network,
  'upstream' => ErrorKind.upstream,
  'parse' => ErrorKind.parse,
  'internal' => ErrorKind.internal,
  _ => null,
};

TimingBucket? _timingBucket(Object? value) => switch (value) {
  'lt_250' => TimingBucket.lt250,
  'lt_500' => TimingBucket.lt500,
  'lt_1000' => TimingBucket.lt1000,
  'lt_2000' => TimingBucket.lt2000,
  'lt_5000' => TimingBucket.lt5000,
  'lt_10000' => TimingBucket.lt10000,
  'ge_10000' => TimingBucket.ge10000,
  _ => null,
};

Future<void> bridgeRecordAppService(
  BridgeAppService service,
  TelemetryRecord record,
) async {
  final fields = record.properties;
  final feature = telemetryFeatureFromWire(fields['feature'] ?? 'app');
  final route = _route(fields['route'] ?? 'none');
  if (feature == null ||
      route == null ||
      (feature == Feature.healthCloud &&
          record.name != TelemetryEvents.featureOpened)) {
    return;
  }
  if (_counterEvent(record.name) case final event?) {
    final result = _counterResult(fields['result'] ?? 'success');
    if (result == null) return;
    await service.enqueueCounter(
      event: event,
      feature: feature,
      route: route,
      result: result,
    );
  } else if (_errorEvent(record.name) case final event?) {
    final kind = _errorKind(fields['error_kind']);
    final code = fields['error_code'];
    final retryable = fields['retryable'];
    if (kind == null || code is! String || retryable is! bool) return;
    await service.enqueueError(
      event: event,
      feature: feature,
      route: route,
      errorCode: code,
      errorKind: kind,
      retryable: retryable,
      source: fields['source'] as String?,
      diagnosticJson: fields['diagnostic'] as String?,
    );
  } else if (_timingMetric(record.name) case final metric?) {
    final bucket = _timingBucket(fields['bucket']);
    if (bucket == null) return;
    await service.enqueueTiming(
      metric: metric,
      feature: feature,
      route: route,
      bucket: bucket,
    );
  }
}

AppUpdateAsset bridgeUpdateAsset(BridgeUpdateAsset asset) => AppUpdateAsset(
  version: asset.version,
  build: asset.build,
  name: asset.name,
  sizeBytes: asset.sizeBytes,
  sha256: asset.sha256,
  hasBhpan: asset.hasBhpan,
  hasMirror: asset.hasMirror,
);

UpdateDownloadSource bridgeUpdateSource(AppUpdateDownloadSource source) =>
    switch (source) {
      AppUpdateDownloadSource.bhpanOnly => UpdateDownloadSource.bhpanOnly,
      AppUpdateDownloadSource.bhpanWithMirrorFallback =>
        UpdateDownloadSource.bhpanWithMirrorFallback,
      AppUpdateDownloadSource.mirrorOnly => UpdateDownloadSource.mirrorOnly,
    };

/// 在同步读取结束时释放句柄，流中只传递 Dart 值。
AppUpdateDownloadEvent consumeUpdateEvent(BridgeUpdateDownloadEvent event) {
  try {
    return AppUpdateDownloadEvent(
      kind: switch (event.kind) {
        BridgeUpdateDownloadEventKind.resolving =>
          AppUpdateDownloadEventKind.resolving,
        BridgeUpdateDownloadEventKind.downloading =>
          AppUpdateDownloadEventKind.downloading,
        BridgeUpdateDownloadEventKind.verifying =>
          AppUpdateDownloadEventKind.verifying,
        BridgeUpdateDownloadEventKind.ready => AppUpdateDownloadEventKind.ready,
        BridgeUpdateDownloadEventKind.cancelled =>
          AppUpdateDownloadEventKind.cancelled,
        BridgeUpdateDownloadEventKind.failed =>
          AppUpdateDownloadEventKind.failed,
      },
      source: switch (event.source) {
        UpdateActiveSource.bhpan => AppUpdateActiveSource.bhpan,
        UpdateActiveSource.mirror => AppUpdateActiveSource.mirror,
        null => null,
      },
      downloadedBytes: event.downloadedBytes,
      totalBytes: event.totalBytes,
      speedBytesPerSec: event.speedBytesPerSec,
      filePath: event.filePath,
      code: event.code,
      message: event.message,
      canFallbackMirror: event.canFallbackMirror,
    );
  } finally {
    event.dispose();
  }
}
