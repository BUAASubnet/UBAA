import 'dart:async';
import 'dart:convert';

import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/telemetry.dart';

import '../../bridge/bridge_exceptions.dart';
import '../../controller/error_mapper.dart';
import '../../platform/diagnostics.dart';
import '../../../diagnostic_operation.dart';

/// 宿主只在确认隐私协议后接通出口。启动前只暂存耗时与净化后的崩溃位置。
final class HostTelemetryRecorder {
  HostTelemetryRecorder(this.diagnostics, {Stopwatch? startup})
    : _startup = startup ?? (Stopwatch()..start());

  static const _maxShownIssueIds = 64;
  static const _nonTelemetryFeatures = {'home_todos', 'cache', 'app_service'};

  final LocalDiagnostics diagnostics;
  final Stopwatch _startup;
  Duration? _cold, _content;
  bool _installed = false;
  bool _started = false;
  final _crashes = <(String, String?)>{};
  final _shownIssueIds = <String>{};
  final _pending = <(String, String?)>[];
  TelemetryClient? _client;

  void connect(TelemetryClient client) {
    _client = client;
    for (final crash in _pending) {
      _sendCrash(crash);
    }
    _pending.clear();
    _flushStartup();
  }

  void installed() {
    if (_installed) return;
    _installed = true;
    _cold = _startup.elapsed;
    _flushStartup();
  }

  void firstContent() {
    if (_started) return;
    _content ??= _startup.elapsed;
    _startup.stop();
    _flushStartup();
  }

  void _flushStartup() {
    if (_client == null || _started) return;
    if (_cold case final duration?) {
      _timing(TelemetryMetrics.coldStart, 'app', null, duration);
      _cold = null;
    }
    if (_content case final duration?) {
      _started = true;
      _send(TelemetryEvents.appStarted, 'app');
      _timing(TelemetryMetrics.firstContent, 'app', null, duration);
    }
  }

  void _send(
    String event,
    String feature, {
    ConnectionMode? route,
    String? result,
    Map<String, Object?>? fields,
  }) {
    unawaited(
      _client?.track(
        event,
        properties: {
          'feature': feature,
          'route': route?.name.toLowerCase() ?? 'none',
          'result': ?result,
          ...?fields,
        },
      ),
    );
  }

  void _timing(
    String name,
    String feature,
    ConnectionMode? route,
    Duration elapsed,
  ) => _send(
    name,
    feature,
    route: route,
    fields: {'bucket': TelemetryMetrics.bucket(elapsed)},
  );

  void _failure(
    String event,
    String feature,
    UiError error,
    StackTrace? stack, {
    ConnectionMode? route,
  }) {
    _send(
      event,
      feature,
      route: error.resolvedRoute ?? route,
      fields: {
        'error_code': error.code.wireName,
        'error_kind': error.kind == UbaaErrorKind.unknown
            ? 'internal'
            : error.kind.name,
        'retryable': error.retryable,
        'source': ?telemetrySource(stack),
        if (error.diagnostic case final diagnostic?)
          'diagnostic': jsonEncode(diagnostic.toJson()),
      },
    );
  }

  void opened(String feature) => _send(TelemetryEvents.featureOpened, feature);
  void authStarted() => _send(TelemetryEvents.authStarted, 'auth');
  void expired() => _send(TelemetryEvents.sessionExpired, 'auth');
  void authSucceeded(ConnectionMode? route, Duration elapsed) {
    _send(TelemetryEvents.authSucceeded, 'auth', route: route);
    if (route != null) {
      _send(
        TelemetryEvents.routeResolved,
        'auth',
        route: route,
        result: 'success',
      );
    }
    _timing(TelemetryMetrics.auth, 'auth', route, elapsed);
  }

  void authFailed(UiError error, StackTrace stack, Object cause) {
    if (!_cancelled(error, cause)) {
      _failure(TelemetryEvents.authFailed, 'auth', error, stack);
    }
  }

  bool _cancelled(UiError? error, Object? cause) =>
      error?.code == UbaaErrorCode.operationConflict ||
      cause is BackendException && cause.clientDisposed;

  void serviceRead(
    DiagnosticOperation op,
    Duration elapsed, {
    Object? data,
    UiError? error,
    Object? cause,
    StackTrace? stack,
  }) {
    final primaryRead = switch (op) {
      DiagnosticOperation.ihomeList ||
      DiagnosticOperation.ihomeDetail ||
      DiagnosticOperation.ihomeNotices ||
      DiagnosticOperation.ihomeNotice ||
      DiagnosticOperation.mailFolders ||
      DiagnosticOperation.mailList ||
      DiagnosticOperation.mailDetail ||
      DiagnosticOperation.mailAttachment ||
      DiagnosticOperation.repairList ||
      DiagnosticOperation.repairDetail ||
      DiagnosticOperation.cloudPrintDocuments ||
      DiagnosticOperation.cloudPrintPreview ||
      DiagnosticOperation.cloudPrintScan ||
      DiagnosticOperation.cloudPrintRecords ||
      DiagnosticOperation.cloudPrintStations ||
      DiagnosticOperation.bhpanList ||
      DiagnosticOperation.bhpanDownload ||
      DiagnosticOperation.bhpanLogin ||
      DiagnosticOperation.bhpanShares ||
      DiagnosticOperation.bhpanShareLink ||
      DiagnosticOperation.spocCourses ||
      DiagnosticOperation.spocFiles ||
      DiagnosticOperation.spocDownload ||
      DiagnosticOperation.classroomCatalog ||
      DiagnosticOperation.classroomPlayback ||
      DiagnosticOperation.classroomSlides ||
      DiagnosticOperation.classroomSummary ||
      DiagnosticOperation.classroomTranscript ||
      DiagnosticOperation.signinQr ||
      DiagnosticOperation.cgyyLock ||
      DiagnosticOperation.financeRefresh ||
      DiagnosticOperation.dormitoryRead => true,
      _ => false,
    };
    if (!primaryRead) return;
    final voidOp = switch (op) {
      DiagnosticOperation.bhpanLogin ||
      DiagnosticOperation.mailAttachment ||
      DiagnosticOperation.cloudPrintScan => true,
      _ => false,
    };
    read(
      op.serviceFeature,
      elapsed,
      data: error == null && data == null && voidOp ? true : data,
      error: error,
      stack: stack,
      cause: cause,
    );
  }

  void cacheRead(String? feature, {required TelemetryOutcome result}) {
    if (feature == null || feature == 'health_cloud') return;
    _send(TelemetryEvents.cacheRead, feature, result: result.wireName);
  }

  static TelemetryOutcome classifyCacheRead(
    Object? data, {
    bool stale = false,
  }) {
    if (data == null || (data is CampusAccountSnapshot && data.isEmpty)) {
      return TelemetryOutcome.empty;
    }
    if (stale) return TelemetryOutcome.partial;
    if (data is ReadMetadata &&
        (data.partialError != null || data.evidence?.complete == false)) {
      return TelemetryOutcome.partial;
    }
    return TelemetryOutcome.success;
  }

  void read(
    String? feature,
    Duration elapsed, {
    Object? data,
    UiError? error,
    Object? cause,
    StackTrace? stack,
  }) {
    if (feature == null ||
        feature == 'health_cloud' ||
        _cancelled(error, cause) ||
        error?.code == UbaaErrorCode.authenticationRequired ||
        error?.code == UbaaErrorCode.unsupported) {
      return;
    }
    final hasCacheFailure =
        (cause is BackendException && cause.cacheFailure != null) ||
        error?.cacheFailure != null;
    final meta = data is ReadMetadata ? data : null;
    final origin =
        meta?.evidence?.origin ??
        (data is UserSummary ? data.profileEvidence?.origin : null);
    final route =
        error?.resolvedRoute ??
        error?.routeDecision?.resolvedRoute ??
        (cause is BackendException
            ? cause.resolvedRoute ?? cause.routeDecision?.resolvedRoute
            : null) ??
        meta?.resolvedRoute ??
        (data is UserSummary ? data.profileRoute : null);
    if (hasCacheFailure &&
        route == null &&
        origin != DataOrigin.online &&
        origin != DataOrigin.mixed) {
      _send(TelemetryEvents.cacheRead, feature, result: 'failure');
      return;
    }
    final switchedFallback =
        meta?.switchedFallback == true ||
        error?.routeDecision?.switchedFallback == true ||
        (cause is BackendException &&
            cause.routeDecision?.switchedFallback == true);
    final authRecovered = error != null
        ? (error.routeDecision?.authRecovered == true ||
              (cause is BackendException &&
                  cause.routeDecision?.authRecovered == true))
        : meta?.authRecovered == true;
    if (error == null && data == null) return;
    if (error == null && origin == DataOrigin.persisted) {
      final degraded =
          meta?.partialError != null || meta?.evidence?.complete == false;
      _send(
        TelemetryEvents.cacheRead,
        feature,
        result: degraded ? 'partial' : 'success',
      );
      if (authRecovered) {
        _send(
          TelemetryEvents.authRecovered,
          feature,
          route: route,
          result: 'success',
        );
      }
      if (switchedFallback) {
        _send(
          TelemetryEvents.routeFallback,
          feature,
          route: route,
          result: 'success',
        );
      }
      return;
    }
    final value = data is ReadResult ? data.data : data;
    final empty = switch (value) {
      Iterable items => items.isEmpty,
      BridgeTodaySchedule(:final classes) => classes.isEmpty,
      WeeklySchedule(:final arrangedList) => arrangedList.isEmpty,
      EvaluationCoursesResponse(:final courses) => courses.isEmpty,
      GradeData(:final grades) => grades.isEmpty,
      LibraryLoans(:final entries) => entries.isEmpty,
      FinanceIncomes(:final entries) => entries.isEmpty,
      FinancePrivateReimbursements(:final entries) => entries.isEmpty,
      CgyyOrdersPage(:final content) => content.isEmpty,
      ExamArrangement(:final arranged, :final notArranged) =>
        arranged.isEmpty && notArranged.isEmpty,
      SpocAssignments(:final assignments) => assignments.isEmpty,
      IhomePage(:final entries) => entries.isEmpty,
      RepairPage(:final items) => items.isEmpty,
      BhpanPage(:final items) => items.isEmpty,
      PrintRecords(:final items) => items.isEmpty,
      _ => meta?.pagination?.total == 0,
    };
    final partial = origin == DataOrigin.mixed || meta?.partialError != null;
    _send(
      TelemetryEvents.featureLoaded,
      feature,
      route: route,
      result: error != null
          ? 'failure'
          : partial
          ? 'partial'
          : empty
          ? 'empty'
          : 'success',
    );
    if (error != null) {
      _failure(TelemetryEvents.featureFailed, feature, error, stack);
    }
    if (error == null || route != null) {
      _timing(TelemetryMetrics.featureLoad, feature, route, elapsed);
    }
    if (route != null) {
      _send(
        TelemetryEvents.routeResolved,
        feature,
        route: route,
        result: error == null ? 'success' : 'failure',
      );
    }
    if (switchedFallback) {
      _send(
        TelemetryEvents.routeFallback,
        feature,
        route: route,
        result: error == null ? 'success' : 'failure',
      );
    }
    if (authRecovered) {
      _send(
        TelemetryEvents.authRecovered,
        feature,
        route: route,
        result: 'success',
      );
    }
  }

  void write(
    String? feature, {
    ConnectionMode? route,
    Duration? elapsed,
    UiError? error,
    Object? cause,
    StackTrace? stack,
  }) {
    if (feature == null ||
        feature == 'health_cloud' ||
        _cancelled(error, cause) ||
        error?.code == UbaaErrorCode.invalidInput ||
        error?.code == UbaaErrorCode.authenticationRequired) {
      return;
    }
    final effectiveRoute = route ?? error?.resolvedRoute;
    _send(
      TelemetryEvents.writeCompleted,
      feature,
      route: effectiveRoute,
      result: error == null ? 'success' : 'failure',
    );
    if (error != null) {
      _failure(
        TelemetryEvents.writeFailed,
        feature,
        error,
        stack,
        route: effectiveRoute,
      );
    }
    if (elapsed != null &&
        (error == null || effectiveRoute != null || feature == 'agenda')) {
      _timing(TelemetryMetrics.writeCommit, feature, effectiveRoute, elapsed);
    }
  }

  void assistantTurn(Duration elapsed, {required bool empty, UiError? error}) {
    if (error?.code == UbaaErrorCode.operationConflict) return;
    _send(
      TelemetryEvents.featureLoaded,
      'assistant',
      result: error != null
          ? 'failure'
          : empty
          ? 'empty'
          : 'success',
    );
    if (error != null) {
      _failure(TelemetryEvents.featureFailed, 'assistant', error, null);
    }
    _timing(TelemetryMetrics.assistantTurn, 'assistant', null, elapsed);
  }

  void uiErrorShown(UiError error, {String? feature}) {
    if (error.code == UbaaErrorCode.operationConflict) {
      return;
    }
    final diagnosticSource = error.diagnostic?.source;
    final issueId = error.issueId;
    final issueFeature = issueId == null
        ? null
        : diagnostics.featureForIssue(issueId);
    if (feature == 'health_cloud' ||
        issueFeature == 'health_cloud' ||
        (diagnosticSource != null &&
            diagnosticSource.contains('health_cloud'))) {
      return;
    }
    final resolvedFeature =
        feature ??
        (issueFeature != null && !_nonTelemetryFeatures.contains(issueFeature)
            ? issueFeature
            : null) ??
        'app';
    if (_client == null) return;
    if (issueId != null && issueId.isNotEmpty) {
      if (!_shownIssueIds.add(issueId)) return;
      if (_shownIssueIds.length > _maxShownIssueIds) {
        _shownIssueIds.remove(_shownIssueIds.first);
      }
    }
    _failure(TelemetryEvents.uiErrorShown, resolvedFeature, error, null);
  }

  Future<void> crash(Object error, StackTrace? stack) async {
    diagnostics.record(
      operation: DiagnosticOperation.crash,
      error: UbaaErrorMapper.fromObject(error),
      cause: error,
      stackTrace: stack,
    );
    if (error is BackendException || error is UiError) return;
    final key = (diagnosticExceptionType(error), telemetrySource(stack));
    if (_client == null && _pending.length >= 4 || !_crashes.add(key)) return;
    if (_client == null) {
      _pending.add(key);
    } else {
      _sendCrash(key);
    }
  }

  void _sendCrash((String, String?) key) => _send(
    TelemetryEvents.crash,
    'app',
    fields: {
      'error_code': key.$1,
      'error_kind': 'internal',
      'retryable': false,
      'source': ?key.$2,
    },
  );
}
