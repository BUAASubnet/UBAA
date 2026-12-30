import 'dart:async';
import 'dart:convert';
import 'dart:io' show Platform;
import 'package:ubaa_bindings/ubaa_bindings.dart'
    show ProviderIssue, BridgeAiFailure;

import 'package:ubaa_app/domain.dart';
import '../../diagnostic_operation.dart';
import 'credentials.dart';
import 'infrastructure/preferences.dart';
import 'secure_material.dart';
import 'media.dart';
import 'infrastructure/agenda_file.dart';

part 'diagnostic_history.dart';

/// 只依赖异常类型和安全诊断，绝不通过异常正文猜测原因。
enum DiagnosticCause {
  none,
  timeout,
  format,
  state,
  argument,
  assertion,
  type,
  credentialStorage,
  secureMaterial,
  platformCapability,
  agenda,
  file,
  operationConflict,
  authentication,
  permission,
  network,
  upstream,
  parse,
  unknown,
  cacheBusy,
}

enum DiagnosticStage { assistant, check, manifest, download, verify }

final _assistantReasons = {
  for (final value in ProviderIssue.values) value.name,
  for (final value in BridgeAiFailure.values) value.name,
};

String diagnosticExceptionType(Object error) {
  final name = error.runtimeType.toString().split('<').first;
  return _exceptionType.hasMatch(name) ? name : 'DartError';
}

final _exceptionType = RegExp(r'^[A-Za-z_][A-Za-z0-9_]{0,63}$');

/// 启动过程中能独立定位的宿主阶段。
enum DiagnosticInitializationStage {
  sdk,
  bridgeCheck,
  platformCapabilities,
  backendOpen,
  backendInstall,
  localAccountRestore,
  sessionState,
  credentialRestore,
}

const _platformNames = {'android', 'ios', 'macos', 'windows', 'linux', 'ohos'};

/// 只含允许字段的不可变诊断事件；不能直接构造或填入任意文本。
final class DiagnosticRecord {
  DiagnosticRecord._({
    required this.issueId,
    required _IssueScope scope,
    this.count = 1,
    this.background = false,
    required this.operation,
    UiError? error,
    required this.cause,
    required this.timestamp,
    required List<String> source,
    this.localReason,
    this.exceptionType,
    this.stage,
    this.providerIssue,
    this.httpStatus,
    this.feature,
    this.writeOperation,
    this.fileIndex,
    this.latency,
    this.initializationStage,
    this.relatedIssueId,
  }) : code = error?.code,
       kind = error?.kind ?? UbaaErrorKind.internal,
       retryable = error?.retryable ?? false,
       route = error?.resolvedRoute,
       authStage = error?.authStage,
       authReason = error?.authReason,
       diagnostic = error?.diagnostic,
       initializationFailure = error?.initializationFailure,
       _scope = scope,
       source = List.unmodifiable(source);

  final _IssueScope _scope;
  final int count;
  final bool background;
  final String issueId;
  final DiagnosticOperation operation;
  final UbaaErrorCode? code;
  final UbaaErrorKind kind;
  final bool retryable;
  final DiagnosticCause cause;
  final String? localReason;
  final DateTime timestamp;
  final List<String> source;
  final ConnectionMode? route;
  final String? exceptionType;
  final DiagnosticStage? stage;
  final String? providerIssue;
  final int? httpStatus;
  final FeatureId? feature;
  final WriteOperation? writeOperation;
  final int? fileIndex;
  final Duration? latency;
  final InitializationFailure? initializationFailure;
  final DiagnosticInitializationStage? initializationStage;
  final AuthFailureStage? authStage;
  final AuthFailureReason? authReason;
  final ErrorDiagnostic? diagnostic;
  final String? relatedIssueId;

  String? get _featureName =>
      feature?.wireName ??
      operation.serviceFeature ??
      writeOperation?.telemetryFeature;

  Map<String, Object?> toJson() => {
    'issue_id': issueId,
    if (count > 1) 'count': count,
    if (background) 'background': true,
    'operation': operation.name,
    if (code case final code?) 'code': code.wireName,
    'kind': kind.name,
    'retryable': retryable,
    'cause': cause.name,
    if (localReason != null) 'local_reason': localReason,
    if (diagnostic != null) 'diagnostic': diagnostic!.toJson(),
    'stage': ?(authStage?.wireName ?? stage?.name),
    'reason': ?(authReason?.wireName ?? providerIssue),
    'status': ?httpStatus,
    'exception_type': ?exceptionType,
    if (relatedIssueId != null) 'related_issue_id': relatedIssueId,
    'time': timestamp.toUtc().toIso8601String(),
    if (route != null) 'route': route!.name,
    'feature': ?_featureName,
    if (writeOperation != null) 'write_operation': writeOperation!.name,
    if (fileIndex != null) 'file_index': fileIndex,
    if (latency != null) 'latency_ms': latency!.inMilliseconds,
    if (source.isNotEmpty) 'source': source,
    if (initializationFailure != null)
      'initialization_failure': initializationFailure!.name,
    if (initializationStage != null)
      'initialization_stage': initializationStage!.name,
  };
}

/// 默认保存在内存；宿主可提供本机存储，保留七天内最多 capacity 项，不发送网络请求。
final class LocalDiagnostics {
  LocalDiagnostics({int capacity = 100, PreferenceValues? storage})
    : _capacity = capacity,
      _storage = storage {
    if (capacity < 1 || capacity > 1000) {
      throw ArgumentError.value(capacity, 'capacity', '必须在 1 至 1000 之间');
    }
    _saved = _restore();
  }

  static int _runSequence = 0;
  static const _storageKey = 'ubaa.diagnostics.v3';
  final PreferenceValues? _storage;
  Future<void> _saved = Future.value();
  final List<Map<String, Object?>> _history = [];
  Future<void> get flushed => _saved;

  final _startup = _IssueScope('startup');
  final _guest = _IssueScope('guest');
  late _IssueScope _scope = _guest;
  _IssueScope? _lastExitedScope;
  final _accounts = <String, _IssueScope>{};

  void clearExitedAccountScope() {
    _lastExitedScope = null;
  }

  /// 本机随机账号别名只用于定位偏好，不进入事件。无持久账号时仅在内存中绑定。
  void bindAccount(String? alias, {bool persistent = true}) {
    if (alias == null) {
      if (_scope != _guest) _lastExitedScope = _scope;
      _scope = _guest;
      return;
    }
    _lastExitedScope = null;
    _scope = _accounts.putIfAbsent(alias, () {
      final scope = _IssueScope('local-$_runId-${++_sequence}');
      final storage = _storage;
      if (storage != null && persistent) {
        _saved = _saved
            .then((_) async {
              final key = 'ubaa.preferences.$alias.issueScope';
              final saved = await storage.read(key);
              if (saved != null &&
                  RegExp(r'^local-[a-z0-9-]{1,64}$').hasMatch(saved)) {
                scope.tag = saved;
              } else {
                await storage.write(key, scope.tag);
              }
            })
            .catchError((Object _) {});
      }
      return scope;
    });
  }

  bool _visible(Object? tag) =>
      tag == _scope.tag || tag == _startup.tag || tag == _lastExitedScope?.tag;

  void _persist() {
    _prune();
    if (_storage == null) return;
    _saved = _saved
        .then((_) async {
          await _storage.write(_storageKey, jsonEncode(_storedEvents.toList()));
        })
        .catchError((Object _) {});
  }

  final int _capacity;
  final String _runId =
      '${DateTime.now().toUtc().microsecondsSinceEpoch.toRadixString(36)}-${++_runSequence}';
  final _records = <DiagnosticRecord>[];
  int _sequence = 0;
  String? _appVersion;
  String? _platform;
  String? get appVersion => _appVersion;
  String? get platform => _platform;

  ({AppPhase phase, AccountScope scope, bool offline, bool needsInteraction})
  Function()?
  sessionSnapshot;

  Map<String, Object?> get _runtime {
    final snapshot = sessionSnapshot?.call();
    final scope = snapshot?.scope;
    final campus = scope?.campusPreference == CampusPreference.auto
        ? scope?.detectedCampus
        : scope?.effectiveCampus;
    // 只取系统版本号，不保留主机名、内核构建者或设备描述。
    final osVersion = RegExp(
      r'\b[0-9]+(?:\.[0-9]+){1,3}\b',
    ).firstMatch(Platform.operatingSystemVersion)?.group(0);
    const channel = String.fromEnvironment('UBAA_DISTRIBUTION_CHANNEL');
    return {
      'app_version': _appVersion ?? 'unknown',
      'platform': _platform ?? Platform.operatingSystem,
      'channel': channel.isEmpty ? 'unknown' : channel,
      'os_version': osVersion ?? 'unknown',
      'session_phase': snapshot?.phase.name ?? 'splash',
      'account_scope': {
        'academic': switch (scope?.academic) {
          StudentKind.undergraduate => 'undergrad',
          StudentKind.graduate => 'graduate',
          null => 'unknown',
        },
        'campus': campus?.name ?? 'unknown',
      },
      'network': {
        'status': snapshot?.offline == true ? 'offline' : 'online',
        'needs_interaction': snapshot?.needsInteraction ?? false,
      },
    };
  }

  /// 宿主提供安装包版本和系统名称，不接受设备标识。
  void setEnvironment({String? appVersion, String? platform}) {
    var changed = false;
    if (appVersion != null &&
        appVersion != _appVersion &&
        RegExp(
          r'^[0-9]+\.[0-9]+\.[0-9]+(?:[-+][A-Za-z0-9.+-]+)?$',
        ).hasMatch(appVersion)) {
      _appVersion = appVersion;
      changed = true;
    }
    if (platform != _platform && _platformNames.contains(platform)) {
      _platform = platform;
      changed = true;
    }
    if (changed && _records.isNotEmpty) _persist();
  }

  List<DiagnosticRecord> get records =>
      List.unmodifiable(_records.where((row) => _visible(row._scope.tag)));

  void recordMaterialRecovery({required DiagnosticInitializationStage stage}) {
    _append(
      DiagnosticRecord._(
        scope: _startup,
        issueId: 'UBAA-$_runId-${++_sequence}',
        operation: DiagnosticOperation.initialization,
        cause: DiagnosticCause.none,
        localReason: 'material_transaction_reconciled',
        initializationStage: stage,
        timestamp: DateTime.now().toUtc(),
        source: const [],
      ),
    );
  }

  UiError record({
    required DiagnosticOperation operation,
    required UiError error,
    FeatureId? feature,
    WriteOperation? writeOperation,
    int? fileIndex,
    Duration? latency,
    Object? cause,
    StackTrace? stackTrace,
    String? relatedIssueId,
    DiagnosticStage? stage,
    String? providerIssue,
    String? localReason,
    int? httpStatus,
    DiagnosticInitializationStage? initializationStage,
    bool background = false,
  }) {
    if (operation != DiagnosticOperation.crash &&
        error.issueId != null &&
        _records.any(
          (r) => r.issueId == error.issueId && _visible(r._scope.tag),
        )) {
      return error;
    }
    final scope = operation == DiagnosticOperation.initialization
        ? _startup
        : _scope;
    final now = DateTime.now().toUtc();
    final resolvedLocalReason =
        _localReason(cause) ??
        (_localReasons.contains(localReason) ? localReason : null);
    final repeated = background && relatedIssueId == null
        ? _records
              .toList()
              .reversed
              .where(
                (r) =>
                    r.background &&
                    r._scope == scope &&
                    r.operation == operation &&
                    r.stage == stage &&
                    r.feature == feature &&
                    r.code == error.code &&
                    r.localReason == resolvedLocalReason &&
                    r.fileIndex == fileIndex &&
                    r.kind == error.kind &&
                    r.route == error.resolvedRoute &&
                    r.writeOperation == writeOperation &&
                    r.authReason == error.authReason &&
                    r.authStage == error.authStage &&
                    r.diagnostic?.stage == error.diagnostic?.stage &&
                    r.diagnostic?.reason == error.diagnostic?.reason &&
                    r.diagnostic?.toJson()['source'] ==
                        error.diagnostic?.toJson()['source'] &&
                    r.diagnostic?.toJson()['status'] ==
                        error.diagnostic?.toJson()['status'] &&
                    r.relatedIssueId == null &&
                    now.difference(r.timestamp) < const Duration(minutes: 5),
              )
              .firstOrNull
        : null;
    if (repeated != null) _records.remove(repeated);
    final issueId = repeated?.issueId ?? 'UBAA-$_runId-${++_sequence}';
    _append(
      DiagnosticRecord._(
        issueId: issueId,
        scope: scope,
        count: (repeated?.count ?? 0) + 1,
        background: background,
        operation: operation,
        error: error,
        stage: stage,
        providerIssue: _assistantReasons.contains(providerIssue)
            ? providerIssue
            : null,
        httpStatus: httpStatus != null && httpStatus >= 100 && httpStatus <= 599
            ? httpStatus
            : null,
        exceptionType: operation == DiagnosticOperation.crash && cause != null
            ? diagnosticExceptionType(cause)
            : null,
        feature: feature,
        writeOperation: writeOperation,
        fileIndex: fileIndex,
        latency: latency,
        initializationStage: initializationStage,
        relatedIssueId:
            _records.any(
              (r) => r.issueId == relatedIssueId && r._scope == scope,
            )
            ? relatedIssueId
            : null,
        cause:
            error.code == UbaaErrorCode.timeout &&
                error.kind == UbaaErrorKind.internal &&
                error.diagnostic?.isCacheBusy == true
            ? DiagnosticCause.cacheBusy
            : _classify(cause),
        localReason: resolvedLocalReason,
        timestamp: now,
        source: _safeSource(stackTrace),
      ),
    );
    return error.withIssueId(issueId);
  }

  void _append(DiagnosticRecord record) {
    _records.add(record);
    _persist();
  }

  String formatSummaryText(String issueId) {
    final item = issue(issueId);
    if (item == null) return '本次问题已过期或已清空';
    final row = item.event;
    final diagnostic = row['diagnostic'] as Map?;
    final reason =
        row['reason'] ??
        row['local_reason'] ??
        diagnostic?['reason'] ??
        row['exception_type'];
    final stage =
        row['stage'] ?? row['initialization_stage'] ?? diagnostic?['stage'];
    final status = row['status'] ?? diagnostic?['status'];
    return [
      'UBAA ${row["app_version"] ?? appVersion ?? "未知版本"} · ${row["platform"] ?? platform ?? Platform.operatingSystem}',
      '时间：${item.time.toString().split(".").first}',
      '操作：${item.title}',
      '错误：${item.code.wireName}${status == null ? "" : " · HTTP $status"}',
      '连接：${item.route?.label ?? "未确定"}${row["latency_ms"] == null ? "" : " · ${row["latency_ms"]} 毫秒"}',
      if (stage != null || reason != null)
        '原因：${[?stage, ?reason].join(" / ")}',
      '编号：$issueId',
    ].join('\n');
  }

  String exportText({String? issueId}) {
    _prune();
    final related = _relatedIssueIds(issueId);
    bool selected(Map<String, Object?> event) =>
        issueId == null ||
        related.contains(event['issue_id']) ||
        related.contains(event['related_issue_id']);
    final history = _visibleHistory.where(selected).toList(growable: false);
    final current = records
        .map((event) => event.toJson())
        .where(selected)
        .toList(growable: false);
    return const JsonEncoder.withIndent('  ').convert({
      'schema_version': 3,
      'runtime': _runtime,
      if (_appVersion != null) 'app_version': _appVersion,
      if (_platform != null) 'platform': _platform,
      if (issueId == null && history.isNotEmpty) 'previous_events': history,
      'events': issueId == null ? current : [...history, ...current],
    });
  }

  Set<String?> _relatedIssueIds(String? issueId) {
    if (issueId == null) return <String?>{null};
    final events = <Map<String, Object?>>[
      ..._visibleHistory,
      ...records.map((event) => event.toJson()),
    ];
    final ids = <String>{issueId};
    var changed = true;
    while (changed) {
      changed = false;
      for (final event in events) {
        final eventId = event['issue_id'];
        final relatedId = event['related_issue_id'];
        if (eventId is String && ids.contains(eventId) && relatedId is String) {
          changed |= ids.add(relatedId);
        }
        if (relatedId is String &&
            ids.contains(relatedId) &&
            eventId is String) {
          changed |= ids.add(eventId);
        }
      }
    }
    return ids;
  }

  void clear() {
    final visible = {_scope, _startup, ?_lastExitedScope};
    _lastExitedScope = null;
    _records.removeWhere((row) => visible.contains(row._scope));
    void clearHistory() => _history.removeWhere(
      (row) => visible.any((scope) => row['_scope'] == scope.tag),
    );
    clearHistory();
    _saved = _saved.then((_) => clearHistory());
    _persist();
  }
}

final _localReasons = <String>{
  for (final permission in PlatformPermission.values)
    for (final status in PlatformPermissionStatus.values)
      'permission_${permission.name}_${status.name}',
  for (final code in CredentialVaultErrorCode.values) 'credential_${code.name}',
  'material_transaction_uncertain',
  'material_transaction_unrecoverable',
  'material_transaction_reconciled',
  'agenda_file_save_failed',
  for (final failure in CacheError.values) 'cache_${failure.name}',
  for (final failure in AgendaFailure.values) 'agenda_${failure.name}',
  'l0b_captcha_required',
  'l0b_invalid_credentials',
  'l0b_declined',
  'l0b_keystore_unavailable',
  'l0b_timeout',
  'l0b_missing_username',
  'l0b_login_failed',
  'needs_interaction',
  'account_invalidated',
};

String? _localReason(Object? cause) => switch (cause) {
  PlatformCapabilityException(:final permission, :final status) =>
    'permission_${permission.name}_${status.name}',
  CredentialVaultException(:final code) => 'credential_${code.name}',
  MaterialTransactionUnrecoverable() => 'material_transaction_unrecoverable',
  AgendaFileException() => 'agenda_file_save_failed',
  CacheError failure => 'cache_${failure.name}',
  AgendaException(:final failure) => 'agenda_${failure.name}',
  _ => null,
};

DiagnosticCause _classify(Object? cause) => switch (cause) {
  null => DiagnosticCause.none,
  PlatformCapabilityException() => DiagnosticCause.platformCapability,
  CacheError.busy => DiagnosticCause.cacheBusy,
  CacheError() => DiagnosticCause.file,
  AgendaException(failure: AgendaFailure.busy) => DiagnosticCause.cacheBusy,
  AgendaException() => DiagnosticCause.agenda,
  AgendaFileException() => DiagnosticCause.file,

  CredentialVaultException() => DiagnosticCause.credentialStorage,
  SecureMaterialException() => DiagnosticCause.secureMaterial,
  TimeoutException() => DiagnosticCause.timeout,
  FormatException() => DiagnosticCause.format,
  StateError() => DiagnosticCause.state,
  ArgumentError() => DiagnosticCause.argument,
  AssertionError() => DiagnosticCause.assertion,
  TypeError() => DiagnosticCause.type,
  UiError error => _classifyCode(error.code),
  _ => DiagnosticCause.unknown,
};

DiagnosticCause _classifyCode(UbaaErrorCode code) => switch (code) {
  UbaaErrorCode.operationConflict ||
  UbaaErrorCode.intentExpired => DiagnosticCause.operationConflict,
  UbaaErrorCode.authenticationRequired ||
  UbaaErrorCode.invalidCredentials ||
  UbaaErrorCode.passwordRiskConfirmationFailed =>
    DiagnosticCause.authentication,
  UbaaErrorCode.permissionDenied => DiagnosticCause.permission,
  UbaaErrorCode.networkError ||
  UbaaErrorCode.timeout => DiagnosticCause.network,
  UbaaErrorCode.upstreamUnavailable ||
  UbaaErrorCode.businessUnavailable ||
  UbaaErrorCode.businessRejected ||
  UbaaErrorCode.upstreamChanged ||
  UbaaErrorCode.outcomeUnknown => DiagnosticCause.upstream,
  UbaaErrorCode.parseError => DiagnosticCause.parse,
  _ => DiagnosticCause.unknown,
};

List<String> _safeSource(StackTrace? stackTrace) {
  if (stackTrace == null) return const [];
  final text = stackTrace.toString();
  final bounded = text.length > 8192 ? text.substring(0, 8192) : text;
  final pattern = RegExp(
    r'package:ubaa_(?:app|flutter|ohos|domain|platform|ui|host|bindings)/[a-zA-Z0-9_/]+\.dart:[0-9]+(?::[0-9]+)?',
  );
  return pattern
      .allMatches(bounded)
      .map((m) => m.group(0)!)
      .toSet()
      .take(8)
      .toList(growable: false);
}
