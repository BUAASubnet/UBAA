import 'dart:async';
import 'dart:convert';

import 'package:ubaa_domain/ubaa_domain.dart';
import '../diagnostic_operation.dart';
import 'credentials.dart';
import 'infrastructure/preferences.dart';
import 'local_accounts.dart';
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
    this.requestedPolicy,
    this.recoveryAttempts,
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
  final RoutePolicy? requestedPolicy;
  final int? recoveryAttempts;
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
      (writeOperation == WriteOperation.bhpan
          ? 'bhpan'
          : writeOperation == WriteOperation.libraryLoanRenew
          ? 'library_loans'
          : null);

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
    if (authStage != null) 'stage': authStage!.wireName,
    if (authReason != null) 'reason': authReason!.wireName,
    if (relatedIssueId != null) 'related_issue_id': relatedIssueId,
    'time': timestamp.toUtc().toIso8601String(),
    if (route != null) 'route': route!.name,
    if (requestedPolicy != null) 'requested_policy': requestedPolicy!.name,
    if (recoveryAttempts != null) 'recovery_attempts': recoveryAttempts,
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
  final _accounts = <String, _IssueScope>{};

  /// 本机随机账号别名只用于定位偏好，不进入事件。无持久账号时仅在内存中绑定。
  void bindAccount(String? alias, {bool persistent = true}) {
    if (alias == null) {
      _scope = _guest;
      return;
    }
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

  bool _visible(Object? tag) => tag == _scope.tag || tag == _startup.tag;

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

  /// 记录已提交的启动对账，返回撤销后应显示的登录提示。
  UiError? recordMaterialRecovery(
    MaterialTransactionRecovery recovery, {
    required DiagnosticInitializationStage stage,
  }) {
    if (recovery == MaterialTransactionRecovery.reconciled) {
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
      return null;
    }
    return record(
      operation: DiagnosticOperation.initialization,
      initializationStage: stage,
      cause: recovery,
      error: const UiError(
        code: UbaaErrorCode.authenticationRequired,
        kind: UbaaErrorKind.authentication,
        title: '请重新登录',
        message: '本地登录状态已失效，请重新登录',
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
    RoutePolicy? requestedPolicy,
    DiagnosticInitializationStage? initializationStage,
    bool background = false,
  }) {
    if (error.issueId != null &&
        _records.any(
          (r) => r.issueId == error.issueId && _visible(r._scope.tag),
        )) {
      return error;
    }
    final scope = operation == DiagnosticOperation.initialization
        ? _startup
        : _scope;
    final now = DateTime.now().toUtc();
    final localReason = _localReason(cause);
    final repeated = background && relatedIssueId == null
        ? _records
              .toList()
              .reversed
              .where(
                (r) =>
                    r.background &&
                    r._scope == scope &&
                    r.operation == operation &&
                    r.feature == feature &&
                    r.code == error.code &&
                    r.localReason == localReason &&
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
        requestedPolicy: requestedPolicy,
        recoveryAttempts: relatedIssueId == null ? null : 1,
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
        localReason: localReason,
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
    final visible = {_scope, _startup};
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
  'material_transaction_reset',
  'material_coordination_unavailable',
  'agenda_file_save_failed',
  for (final failure in CacheMaintenanceFailure.values) 'cache_${failure.name}',
  for (final failure in AgendaFailure.values) 'agenda_${failure.name}',
};

String? _localReason(Object? cause) => switch (cause) {
  PlatformCapabilityException(:final permission, :final status) =>
    'permission_${permission.name}_${status.name}',
  CredentialVaultException(:final code) => 'credential_${code.name}',
  MaterialTransactionUnrecoverable() => 'material_transaction_unrecoverable',
  MaterialTransactionRecovery.reset => 'material_transaction_reset',
  SecureMaterialCoordinationException(:final uncertain) ||
  MaterialCoordinationException(:final uncertain) =>
    uncertain
        ? 'material_transaction_uncertain'
        : 'material_coordination_unavailable',
  AgendaFileException() => 'agenda_file_save_failed',
  CacheMaintenanceFailure failure => 'cache_${failure.name}',
  AgendaException(:final failure) => 'agenda_${failure.name}',
  _ => null,
};

DiagnosticCause _classify(Object? cause) => switch (cause) {
  null => DiagnosticCause.none,
  PlatformCapabilityException() => DiagnosticCause.platformCapability,
  CacheMaintenanceFailure.busy => DiagnosticCause.cacheBusy,
  CacheMaintenanceFailure() => DiagnosticCause.file,
  AgendaException(failure: AgendaFailure.busy) => DiagnosticCause.cacheBusy,
  AgendaException() => DiagnosticCause.agenda,
  AgendaFileException() => DiagnosticCause.file,
  MaterialCoordinationException() => DiagnosticCause.secureMaterial,
  MaterialTransactionRecovery.reset => DiagnosticCause.secureMaterial,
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
    r'package:ubaa_(?:app|domain|platform|ui|host|bindings)/[a-zA-Z0-9_/]+\.dart:[0-9]+(?::[0-9]+)?',
  );
  return pattern
      .allMatches(bounded)
      .map((m) => m.group(0)!)
      .toSet()
      .take(8)
      .toList(growable: false);
}
