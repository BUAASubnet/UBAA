import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_domain/ubaa_domain.dart';

import '../../assignments/projection.dart';
import '../../support/mapping.dart';

FeatureResult projectJudgeScan(
  BridgeRoutedJudgeSummaries scan, {
  required bool includeExpired,
}) => _projectJudgeSummaries(
  scan.data,
  includeExpired: includeExpired,
  route: bridgeToConnectionMode(scan.route.resolvedRoute),
  complete: scan.complete,
  failedCount: scan.failedSubscopes.length,
);

FeatureResult projectCachedJudge(
  BridgeCachedJudge cached, {
  required String accountId,
}) => _projectJudgeSummaries(
  cached.data,
  includeExpired: cached.includeExpired,
  route: bridgeToConnectionMode(cached.sourceRoute),
  complete: cached.complete,
  failedCount: cached.failedSubscopes.length,
  evidence: DataEvidence(
    origin: DataOrigin.persisted,
    fetchedAt: bridgeCacheTime(cached.fetchedAt.toInt()),
    complete: cached.complete,
    savedForOffline: true,
    accountId: accountId,
  ),
);

FeatureResult _projectJudgeSummaries(
  List<BridgeJudgeAssignmentSummary> data, {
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
