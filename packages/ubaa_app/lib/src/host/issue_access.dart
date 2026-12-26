import 'dart:convert';

import 'package:ubaa_app/ubaa_app.dart';

UiIssueAccess issueAccess(
  LocalDiagnostics diagnostics,
  DiagnosticReportExporter exporter, {
  AppSession? session,
}) => UiIssueAccess(
  share: exporter.supportsSharing,
  markReadback: diagnostics.markReadback,
  formatSummaryText: diagnostics.formatSummaryText,
  recent: () async {
    await diagnostics.flushed;
    return diagnostics.recent
        .map((issue) => _project(issue, diagnostics))
        .toList();
  },
  lookup: (id) {
    final issue = diagnostics.issue(id);
    return issue == null ? null : _project(issue, diagnostics);
  },
  clear: () async {
    diagnostics.clear();
    await diagnostics.flushed;
  },
  export: (id) async {
    await diagnostics.flushed;
    if (diagnostics.issue(id) == null) return '本次问题已过期或已清空';
    return exporter.export(diagnostics.exportText(issueId: id));
  },
  prepareFull: session == null
      ? null
      : () => _preview(diagnostics, session, exporter),
  rawCaptureEnabled: session?.rawDiagnosticsEnabled,
  setRawCaptureEnabled: session?.setRawDiagnosticsEnabled,
);

UiRecentIssue _project(DiagnosticIssue issue, LocalDiagnostics diagnostics) {
  final row = issue.event;
  final route = issue.route;
  final error = const UiErrorMapper().fromCore(
    CoreErrorPayload(
      code: issue.code,
      kind: switch (row['kind']) {
        final String kind => UbaaErrorKind.tryParse(kind),
        _ => null,
      },
      retryable: switch (row['retryable']) {
        final bool retryable => retryable,
        _ => null,
      },
      resolvedRoute: route,
      issueId: issue.issueId,
      authStage: AuthFailureStage.parse(row['stage'] as String?),
      authReason: AuthFailureReason.parse(row['reason'] as String?),
      diagnostic: ErrorDiagnostic.parse(jsonEncode(row['diagnostic'])),
    ),
  );
  return (
    error: error,
    time: issue.time,
    count: issue.count,
    operation: issue.title,
    details: [
      '操作：${issue.operation.name}',
      if (route != null) '连接：${route.label}',
      if (row['latency_ms'] case final ms?) '用时：$ms 毫秒',
      if (row['file_index'] case final index?) '第 $index 项',
      if (row['exception_type'] case final type?) '异常：$type',
      if (row['status'] case final status?) 'HTTP 状态码：$status',
      if (row['app_version'] ?? diagnostics.appVersion case final version?)
        '应用版本：$version',
      if (row['platform'] ?? diagnostics.platform case final platform?)
        '系统：$platform',
      if (row['initialization_stage'] ?? row['stage'] ?? error.diagnostic?.stage
          case final stage?)
        '阶段：$stage',
      if (row['local_reason'] ?? row['reason'] ?? error.diagnostic?.reason
          case final reason?)
        '原因：$reason',
    ],
  );
}

String _time(int milliseconds) => DateTime.fromMillisecondsSinceEpoch(
  milliseconds,
).toString().substring(5, 19);

/// 只在用户主动选择完整诊断时读取请求，确认与导出使用同一份快照。
Future<UiReportPreview> _preview(
  LocalDiagnostics diagnostics,
  AppSession session,
  DiagnosticReportExporter exporter,
) async {
  final client = session.diagnosticsClient;
  final scope = session.authenticated;
  bool current() =>
      !session.isDisposed &&
      identical(client, session.diagnosticsClient) &&
      identical(scope, session.authenticated);
  await diagnostics.flushed;
  if (!current()) throw StateError('账号已变化');
  final local = jsonDecode(diagnostics.exportText()) as Map<String, dynamic>;
  final count =
      (local['events'] as List).length +
      ((local['previous_events'] as List?)?.length ?? 0);
  var coverage = '请求记录不可用，本次仅含错误摘要（$count 条）。';
  if (client != null) {
    try {
      final http = jsonDecode(await session.exportRawDiagnostics());
      if (http is Map && http['redacted'] == true && http['records'] is List) {
        final rows = http['records'] as List;
        final times =
            rows
                .whereType<Map>()
                .map((e) => e['started_at_unix_ms'])
                .whereType<int>()
                .toList()
              ..sort();
        final range = times.isEmpty
            ? ''
            : '（${_time(times.first)} 至 ${_time(times.last)}）';
        final dropped = http['dropped_records'];
        final loss = dropped is int && dropped > 0 ? '已淘汰 $dropped 条较早记录。' : '';
        coverage = rows.isEmpty
            ? (http['enabled'] == false
                  ? '当前已关闭请求记录，本次仅含错误摘要（$count 条）。如需附带脱敏请求，请先在诊断信息中开启开关并复现问题。'
                  : '当前没有请求记录，本次仅含错误摘要（$count 条）。')
            : '包含 $count 条错误摘要和 ${rows.length} 条请求记录$range。$loss请求仅来自当前会话，可能未覆盖问题发生的时段。';
        local.addAll({
          'schema_version': 5,
          'report_type': 'full_diagnostics',
          'contains_sensitive_data': true,
          'raw_http': http,
        });
      }
    } on Object {
      // 缺少请求记录时明确说明范围，用户仍可选择导出摘要。
    }
  }
  if (!current()) throw StateError('账号已变化');
  return (
    coverage: coverage,
    send: () async {
      if (!current()) return '账号已变化，请重新选择诊断范围';
      return exporter.export(const JsonEncoder.withIndent('  ').convert(local));
    },
  );
}
