part of 'diagnostics.dart';

final class _IssueScope {
  _IssueScope(this.tag);
  final String tag;
}

/// 最近问题只从已通过白名单的摘要重建，不保存界面文案或业务目标。
final class DiagnosticIssue {
  DiagnosticIssue._(this.event);
  final Map<String, Object?> event;
  String get issueId => event['issue_id'] as String;
  DateTime get time => DateTime.parse(event['time'] as String).toLocal();
  int get count => event['count'] as int? ?? 1;
  DiagnosticOperation get operation =>
      DiagnosticOperation.values.byName(event['operation'] as String);
  WriteOperation? get writeOperation => WriteOperation.values
      .where((v) => v.name == event['write_operation'])
      .firstOrNull;
  FeatureId? get feature =>
      FeatureId.values.where((v) => v.wireName == event['feature']).firstOrNull;
  String get title =>
      writeOperation?.title ??
      (operation == DiagnosticOperation.read ? feature?.title : null) ??
      operation.title;
  ConnectionMode? get route =>
      ConnectionMode.values.where((r) => r.name == event['route']).firstOrNull;

  UbaaErrorCode get code =>
      UbaaErrorCode.values.firstWhere((v) => v.wireName == event['code']);
}

extension DiagnosticHistory on LocalDiagnostics {
  Iterable<Map<String, Object?>> get _visibleHistory => _history
      .where((row) => _visible(row['_scope']))
      .map((row) => Map.of(row)..remove('_scope'));

  DiagnosticIssue? issue(String id) {
    _prune();
    for (final row in [..._visibleHistory, ...records.map((r) => r.toJson())]) {
      if (row['issue_id'] == id && row['code'] != null) {
        return DiagnosticIssue._(Map.unmodifiable(row));
      }
    }
    return null;
  }

  /// 通过已记录的 `issueId` 反查业务功能域，供遥测归属与隔离使用（不触发持久化剪裁）。
  String? featureForIssue(String issueId) {
    for (final row in _records.reversed) {
      if (row.issueId == issueId && _visible(row._scope.tag)) {
        return row._featureName ?? _operationFallbackFeature(row.operation);
      }
    }
    for (final row in _visibleHistory.toList().reversed) {
      if (row['issue_id'] == issueId) {
        if (row['feature'] case final String feature when feature.isNotEmpty) {
          return feature;
        }
        final op = DiagnosticOperation.values
            .where((v) => v.name == row['operation'])
            .firstOrNull;
        return op == null ? null : _operationFallbackFeature(op);
      }
    }
    return null;
  }

  /// 核对用的是普通读入口。只有发起核对的调用方能把实际返回的读错误与写入关联。
  void markReadback(WriteOperation write, UiError read, UiError? original) {
    final index = _records.indexWhere(
      (row) => row._scope == _scope && row.issueId == read.issueId,
    );
    if (index < 0) return;
    final row = _records[index];
    if (row.writeOperation != null ||
        row.relatedIssueId != null ||
        row.count > 1) {
      return;
    }
    final source = _records
        .where(
          (r) =>
              r._scope == _scope &&
              r.issueId == original?.issueId &&
              r.writeOperation == write &&
              r.code == UbaaErrorCode.outcomeUnknown,
        )
        .firstOrNull;
    _records[index] = DiagnosticRecord._(
      scope: _scope,
      issueId: row.issueId,
      operation: DiagnosticOperation.readback,
      error: read,
      feature: row.feature ?? write.feature,
      writeOperation: write,
      cause: row.cause,
      localReason: row.localReason,
      timestamp: row.timestamp,
      source: row.source,
      latency: row.latency,
      background: row.background,
      relatedIssueId: source?.issueId,
    );
    _persist();
  }

  List<DiagnosticIssue> get recent {
    _prune();
    final events = [..._visibleHistory, ...records.map((r) => r.toJson())];
    final roots = <String, String>{};
    final groups = <String, DiagnosticIssue>{};
    for (final event in events) {
      final id = event['issue_id'];
      if (id is! String || event['code'] == null) continue;
      final root = roots[event['related_issue_id']] ?? id;
      roots[id] = root;
      final previous = groups.remove(root);
      groups[root] =
          previous != null && previous.code == UbaaErrorCode.outcomeUnknown
          ? previous
          : DiagnosticIssue._(Map.unmodifiable(event));
    }
    return groups.values.toList().reversed.toList(growable: false);
  }

  Iterable<Map<String, Object?>> get _storedEvents sync* {
    yield* _history;
    for (final row in _records) {
      yield {
        ...row.toJson(),
        '_scope': row._scope.tag,
        if (_appVersion != null) 'app_version': _appVersion,
        if (_platform != null) 'platform': _platform,
      };
    }
  }

  void _prune() {
    final cutoff = DateTime.now().toUtc().subtract(const Duration(days: 7));
    _history.removeWhere(
      (row) => DateTime.parse(row['time'] as String).isBefore(cutoff),
    );
    _records.removeWhere((row) => row.timestamp.isBefore(cutoff));
    var bytes = 2;
    var retained = 0;
    for (final row in _storedEvents.toList().reversed) {
      bytes += utf8.encode(jsonEncode(row)).length + (retained == 0 ? 0 : 1);
      if (bytes > 256 * 1024 || retained == _capacity) break;
      retained++;
    }
    while (_history.length + _records.length > retained) {
      if (_history.isNotEmpty) {
        _history.removeAt(0);
      } else {
        _records.removeAt(0);
      }
    }
  }

  Future<void> _restore() async {
    if (_storage == null) return;
    try {
      final pattern = RegExp(r'^ubaa\.preferences\.(.+)\.issueScope$');
      for (final key in await _storage.keys()) {
        final alias = pattern.firstMatch(key)?[1];
        if (alias == null) continue;
        final tag = await _storage.read(key);
        if (tag != null && RegExp(r'^local-[a-z0-9-]{1,64}$').hasMatch(tag)) {
          _legacyTags[alias] = tag;
        }
        await _storage.remove(key);
      }
    } on Object {
      // 旧偏好清理失败不影响读取诊断记录。
    }
    try {
      final text = await _storage.read(LocalDiagnostics._storageKey);
      if (text == null || text.length > 256 * 1024) return;
      final payload = jsonDecode(text);
      if (payload is! List) return;
      for (final item in payload) {
        if (item is! Map) continue;
        final time = DateTime.tryParse(
          item['time'] is String ? item['time'] : '',
        );
        final diagnostic = ErrorDiagnostic.parse(
          jsonEncode(item['diagnostic']),
        );
        final code = UbaaErrorCode.values
            .where((v) => v.wireName == item['code'])
            .firstOrNull;
        final operation = DiagnosticOperation.values
            .where((v) => v.name == item['operation'])
            .firstOrNull;
        final reconciled =
            !item.containsKey('code') &&
            operation == DiagnosticOperation.initialization &&
            item['local_reason'] == 'material_transaction_reconciled';
        if (time == null ||
            time.isBefore(
              DateTime.now().toUtc().subtract(const Duration(days: 7)),
            ) ||
            (code == null && !reconciled) ||
            operation == null) {
          continue;
        }
        final scope = item['_scope'];
        if (scope is! String ||
            !RegExp(
              r'^(?:startup|guest|local-[a-z0-9-]{1,64})$',
            ).hasMatch(scope)) {
          continue;
        }
        _history.add({
          '_scope': scope,
          if (item['count'] is int && (item['count'] as int) > 1)
            'count': item['count'],
          if (item['background'] == true) 'background': true,
          'time': time.toUtc().toIso8601String(),
          if (code != null) 'code': code.wireName,
          'operation': operation.name,
          ..._restoreContext(item),
          if (item['latency_ms'] is int && (item['latency_ms'] as int) >= 0)
            'latency_ms': item['latency_ms'],
          if (ConnectionMode.values.any((v) => v.name == item['route']))
            'route': item['route'],
          if (item['exception_type'] is String &&
              _exceptionType.hasMatch(item['exception_type']))
            'exception_type': item['exception_type'],
          if (DiagnosticStage.values.any((s) => s.name == item['stage']))
            'stage': item['stage'],
          if (_assistantReasons.contains(item['reason']))
            'reason': item['reason'],
          if (item['status'] is int &&
              item['status'] >= 100 &&
              item['status'] <= 599)
            'status': item['status'],
          if (FeatureId.values.any((v) => v.wireName == item['feature']) ||
              DiagnosticOperation.serviceFeatures.contains(item['feature']))
            'feature': item['feature'],
          if (WriteOperation.values.any(
            (v) => v.name == item['write_operation'],
          ))
            'write_operation': item['write_operation'],
          if (item['file_index'] is int && (item['file_index'] as int) > 0)
            'file_index': item['file_index'],
          if (UbaaErrorKind.values.any((v) => v.name == item['kind']))
            'kind': item['kind'],
          if (DiagnosticCause.values.any((v) => v.name == item['cause']))
            'cause': item['cause'],
          if (_localReasons.contains(item['local_reason']))
            'local_reason': item['local_reason'],
          if (item['retryable'] is bool) 'retryable': item['retryable'],
          if (item['app_version'] is String &&
              RegExp(
                r'^[0-9]+\.[0-9]+\.[0-9]+(?:[-+][A-Za-z0-9.+-]+)?$',
              ).hasMatch(item['app_version']))
            'app_version': item['app_version'],
          if (_platformNames.contains(item['platform']))
            'platform': item['platform'],
          if (diagnostic != null) 'diagnostic': diagnostic.toJson(),
          'source': _safeSource(
            StackTrace.fromString(
              item['source'] is List
                  ? (item['source'] as List).whereType<String>().join('\n')
                  : '',
            ),
          ),
        });
      }
      _prune();
      await _storage.write(LocalDiagnostics._storageKey, jsonEncode(_history));
    } on Object {
      /* 本地存储不可用时继续保留本次运行的诊断。 */
    }
  }
}

String? _operationFallbackFeature(DiagnosticOperation op) => switch (op) {
  DiagnosticOperation.assistant => 'assistant',
  DiagnosticOperation.appUpdate => 'app_update',
  DiagnosticOperation.login ||
  DiagnosticOperation.reauthentication ||
  DiagnosticOperation.logout => 'auth',
  _ => op.serviceFeature,
};

Map<String, Object?> _restoreContext(Map item) => {
  for (final key in ['issue_id', 'related_issue_id'])
    if (item[key] is String &&
        RegExp(r'^UBAA-[A-Za-z0-9-]{1,59}$').hasMatch(item[key]))
      key: item[key],
  if (AuthFailureStage.parse(item['stage'] is String ? item['stage'] : null)
      case final stage?)
    'stage': stage.wireName,
  if (AuthFailureReason.parse(item['reason'] is String ? item['reason'] : null)
      case final reason?)
    'reason': reason.wireName,
  if (InitializationFailure.values.any(
    (v) => v.name == item['initialization_failure'],
  ))
    'initialization_failure': item['initialization_failure'],
  if (DiagnosticInitializationStage.values.any(
    (v) => v.name == item['initialization_stage'],
  ))
    'initialization_stage': item['initialization_stage'],
};
