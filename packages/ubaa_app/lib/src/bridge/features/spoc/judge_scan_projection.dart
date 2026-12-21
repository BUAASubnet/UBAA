import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_app/domain.dart';

import '../../assignments/projection.dart';
import '../../support/mapping.dart';

FeatureResult projectJudgeScan(
  List<JudgeAssignmentSummary> data,
  BridgeReadMeta meta, {
  required bool includeExpired,
}) => _projectJudgeSummaries(
  data,
  includeExpired: includeExpired,
  route: meta.route,
  complete: meta.complete,
  failedCount: meta.failedSubscopes.length,
);

FeatureResult projectCachedJudge(
  List<JudgeAssignmentSummary> data,
  BridgeReadMeta meta, {
  required String accountId,
}) => _projectJudgeSummaries(
  data,
  includeExpired: false,
  route: meta.route,
  complete: meta.complete,
  failedCount: meta.failedSubscopes.length,
  evidence: DataEvidence(
    origin: DataOrigin.persisted,
    fetchedAt: bridgeCacheTime(meta.fetchedAt ?? 0),
    complete: meta.complete,
    savedForOffline: true,
    accountId: accountId,
  ),
);

FeatureResult _projectJudgeSummaries(
  List<JudgeAssignmentSummary> data, {
  required bool includeExpired,
  required ConnectionMode route,
  required bool complete,
  required int failedCount,
  DataEvidence? evidence,
}) {
  final details = bridgeJudgeSummaryDetails(
    data,
    includeExpired: includeExpired,
  );
  if (!complete) {
    return FeatureResult.partial(
      error: UiError(
        code: UbaaErrorCode.upstreamUnavailable,
        title: '希冀作业扫描未完成',
        message: failedCount == 0 ? '请刷新后重试' : '有 $failedCount 个希冀课程未能加载',
      ),
      summary: '已读取 ${details.length} 项希冀作业',
      details: details,
      resolvedRoute: route,
      evidence: evidence,
    );
  }
  return bridgeCountResult(
    details.length,
    '项希冀作业',
    details: details,
    resolvedRoute: route,
    evidence: evidence,
  );
}
