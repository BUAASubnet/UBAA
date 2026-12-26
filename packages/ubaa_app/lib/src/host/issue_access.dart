import 'dart:convert';

import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/platform.dart';
import 'package:ubaa_app/ui.dart';

UiIssueAccess issueAccess(
  LocalDiagnostics diagnostics,
  DiagnosticReportExporter exporter, {
  AppSession? session,
}) => UiIssueAccess(
  share: exporter.supportsSharing,
  markReadback: diagnostics.markReadback,
  recent: () async {
    await diagnostics.flushed;
    return diagnostics.recent.map(_project).toList();
  },
  lookup: (id) {
    final issue = diagnostics.issue(id);
    return issue == null ? null : _project(issue);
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
  rawCaptureEnabled: session == null ? null : session.rawDiagnosticsEnabled,
  setRawCaptureEnabled: session == null
      ? null
      : session.setRawDiagnosticsEnabled,
);

UiRecentIssue _project(DiagnosticIssue issue) {
  final row = issue.event;
  final route = ConnectionMode.values
      .where((r) => r.name == row['route'])
      .firstOrNull;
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
      authReason: AuthFailureReason.parse(row['reason'] as String?),
      diagnostic: ErrorDiagnostic.parse(jsonEncode(row['diagnostic'])),
    ),
  );
  return (
    error: error,
    time: issue.time,
    count: issue.count,
    operation:
        issue.writeOperation?.title ??
        (issue.operation == DiagnosticOperation.read
            ? issue.feature?.title
            : null) ??
        _operation(issue.operation),
    details: [
      '操作：${issue.operation.name}',
      if (route != null) '连接：${route.label}',
      if (row['latency_ms'] case final ms?) '用时：$ms 毫秒',
      if (row['file_index'] case final index?) '第 $index 项',
      if (row['recovery_attempts'] case final attempts?) '恢复尝试：$attempts 次',
      if (row['app_version'] case final version?) '应用版本：$version',
      if (row['platform'] case final platform?) '系统：$platform',
      if (row['initialization_stage'] ?? row['stage'] ?? error.diagnostic?.stage
          case final stage?)
        '阶段：$stage',
      if (row['local_reason'] ?? row['reason'] ?? error.diagnostic?.reason
          case final reason?)
        '原因：$reason',
    ],
  );
}

String _operation(DiagnosticOperation op) => switch (op) {
  DiagnosticOperation.initialization => '应用启动',
  DiagnosticOperation.crash => '应用运行',
  DiagnosticOperation.appService => '应用服务',
  DiagnosticOperation.cache => '本机缓存',
  DiagnosticOperation.gradeWatch => '成绩更新',
  DiagnosticOperation.login => '登录',
  DiagnosticOperation.reauthentication => '重新验证',
  DiagnosticOperation.logout => '退出登录',
  DiagnosticOperation.routeChange => '网络连接',
  DiagnosticOperation.accountScope => '账号信息',
  DiagnosticOperation.courseHub => '课程汇总',
  DiagnosticOperation.homeTodos => '首页待办',
  DiagnosticOperation.portalIdentity => '个人资料',
  DiagnosticOperation.portalMetrics => '校园账户',
  DiagnosticOperation.networkUsage => '校园网流量',
  DiagnosticOperation.financeRefresh => '财务',
  DiagnosticOperation.financeCache => '财务缓存',
  DiagnosticOperation.dormitoryRead => '宿舍查询',
  DiagnosticOperation.healthCloudRead => '健康云',
  DiagnosticOperation.agenda => '日程',
  DiagnosticOperation.libraryLoans => '图书借阅',
  DiagnosticOperation.readback => '核对状态',
  DiagnosticOperation.bhpanCapabilities ||
  DiagnosticOperation.bhpanDelivery ||
  DiagnosticOperation.bhpanDownload ||
  DiagnosticOperation.bhpanDownloadPreparation ||
  DiagnosticOperation.bhpanList ||
  DiagnosticOperation.bhpanLogin ||
  DiagnosticOperation.bhpanShareLink ||
  DiagnosticOperation.bhpanShares ||
  DiagnosticOperation.bhpanSize ||
  DiagnosticOperation.bhpanSuggestName ||
  DiagnosticOperation.bhpanWrite => '北航云盘',
  DiagnosticOperation.ihomeConfig ||
  DiagnosticOperation.ihomeDetail ||
  DiagnosticOperation.ihomeList ||
  DiagnosticOperation.ihomeNotice ||
  DiagnosticOperation.ihomeNotices ||
  DiagnosticOperation.ihomeReaction => 'iHome',
  DiagnosticOperation.repairBuildings ||
  DiagnosticOperation.repairCampuses ||
  DiagnosticOperation.repairCommunities ||
  DiagnosticOperation.repairCreate ||
  DiagnosticOperation.repairDetail ||
  DiagnosticOperation.repairList ||
  DiagnosticOperation.repairPhoto ||
  DiagnosticOperation.repairRepairForm ||
  DiagnosticOperation.repairRequestForm ||
  DiagnosticOperation.repairReview ||
  DiagnosticOperation.repairReviewSubmit => '随手拍',
  DiagnosticOperation.cloudPrintDocuments ||
  DiagnosticOperation.cloudPrintDelete ||
  DiagnosticOperation.cloudPrintPreview ||
  DiagnosticOperation.cloudPrintRecords ||
  DiagnosticOperation.cloudPrintScan ||
  DiagnosticOperation.cloudPrintScanPdf ||
  DiagnosticOperation.cloudPrintStations ||
  DiagnosticOperation.cloudPrintUpload => '云打印',
  DiagnosticOperation.signinQr ||
  DiagnosticOperation.signinScan ||
  DiagnosticOperation.signinSave => '扫码签到',
  DiagnosticOperation.cgyyCaptcha ||
  DiagnosticOperation.cgyyLock ||
  DiagnosticOperation.cgyyPurposes => '空间预约',
  DiagnosticOperation.classroomCatalog ||
  DiagnosticOperation.classroomPlayback ||
  DiagnosticOperation.classroomSlides ||
  DiagnosticOperation.classroomSummary ||
  DiagnosticOperation.classroomTranscript => 'SPOC 课堂',
  DiagnosticOperation.spocFiles ||
  DiagnosticOperation.spocCourses ||
  DiagnosticOperation.spocDownload => 'SPOC 文件',
  DiagnosticOperation.writeCommit ||
  DiagnosticOperation.writeDiscard ||
  DiagnosticOperation.writePrepare => '提交操作',
  DiagnosticOperation.read => '读取数据',
  DiagnosticOperation.telemetry || DiagnosticOperation.disposal => '应用服务',
};

String _time(int milliseconds) => DateTime.fromMillisecondsSinceEpoch(
  milliseconds,
).toString().substring(5, 19);

/// 只在用户主动选择完整诊断时读取请求，确认与导出使用同一份快照。
Future<UiReportPreview> _preview(
  LocalDiagnostics diagnostics,
  AppSession session,
  DiagnosticReportExporter exporter,
) async {
  final client = session.activeClient;
  final scope = session.authenticated;
  bool current() =>
      !session.isDisposed &&
      identical(client, session.activeClient) &&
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
