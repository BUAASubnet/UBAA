import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_domain/ubaa_domain.dart';

import '../../bridge/agenda/models.dart';
import '../../bridge/support/mapping.dart'
    show bridgeToConnectionMode, bridgeTypedErrorCode;
import '../assistant_failure.dart';

AiTaskRow _row(BridgeTaskRow row, {bool history = false}) => (
  title: row.title,
  reference: history ? null : row.reference,
  date: row.date,
  start: row.start == null ? null : fromAgendaTime(row.start!),
  end: row.end == null ? null : fromAgendaTime(row.end!),
  notArranged: row.notArranged,
  remaining: row.remaining,
  available: row.available,
  restriction: row.restriction,
);

AiHistoryCard projectHistoryCard(BridgeAiHistoryCard card) => (
  kind: AiHistoryCardKind.values.byName(card.kind.name),
  fetchedAtMs: card.fetchedAtMs.toInt(),
  rows: List<AiTaskRow>.unmodifiable(
    card.rows.map((row) => _row(row, history: true)),
  ),
  coverage: card.coverage == null
      ? null
      : AiTaskCoverage.values.byName(card.coverage!.name),
  refreshable: card.refreshable,
  linked: card.linked,
);

AiTaskEvidence _evidence(BridgeTaskEvidence value) => (
  source: AiTaskSource.values.byName(value.source.name),
  coverage: AiTaskCoverage.values.byName(value.coverage.name),
  origin: AiTaskOrigin.values.byName(value.origin.name),
  route: value.route == null ? null : bridgeToConnectionMode(value.route!),
  verifiedAtMs: value.verifiedAtMs?.toInt(),
  ttlSeconds: value.ttlSeconds?.toInt(),
);

AiTaskCard projectTaskCard(BridgeTaskCard value, {bool history = false}) => (
  queryId: value.queryId,
  resolvedRoute: value.resolvedRoute == null
      ? null
      : bridgeToConnectionMode(value.resolvedRoute!),
  kind: AiTaskRead.values.byName(value.kind.name),
  coverage: AiTaskCoverage.values.byName(value.coverage.name),
  fetchedAtMs: value.fetchedAtMs?.toInt(),
  sources: List<AiTaskEvidence>.unmodifiable(value.sources.map(_evidence)),
  rows: List<AiTaskRow>.unmodifiable(
    value.rows.map((row) => _row(row, history: history)),
  ),
);

Map<String, AiTaskFinding> _findings(List<BridgeTaskMatch> items) =>
    Map.unmodifiable({
      for (final value in items)
        value.reference: AiTaskFinding.values.byName(value.finding.name),
    });

AiTaskDelivery projectTaskDelivery(BridgeTaskDelivery delivery) {
  final summary = delivery.summary;
  return AiTaskDelivery(
    List<AiTaskCard>.unmodifiable(delivery.cards.map(projectTaskCard)),
    (
      nextExam: summary.nextExam,
      nextExamStart: summary.nextExamStart == null
          ? null
          : fromAgendaTime(summary.nextExamStart!),
      boundary: summary.boundary,
      loans: _findings(summary.loans),
      venues: _findings(summary.venues),
    ),
  );
}

AiTaskReceipt projectTaskReceipt(BridgeTaskReceipt receipt) => AiTaskReceipt(
  index: receipt.index,
  kind: AiTaskAction.values.byName(receipt.kind.name),
  status: AiTaskWriteStatus.values.byName(receipt.status.name),
  outcome: receipt.outcome == null
      ? null
      : AiTaskOutcome.values.byName(receipt.outcome!.name),
  reference: receipt.reference,
  resolvedRoute: receipt.resolvedRoute == null
      ? null
      : bridgeToConnectionMode(receipt.resolvedRoute!),
  orderId: receipt.orderId,
  dueDate: receipt.dueDate,
  start: receipt.start == null ? null : fromAgendaTime(receipt.start!),
  end: receipt.end == null ? null : fromAgendaTime(receipt.end!),
  errorCode: receipt.errorCode == null
      ? null
      : bridgeTypedErrorCode(receipt.errorCode!),
);

AiTaskFinished projectTaskFinished(BridgeTaskFinished result) => AiTaskFinished(
  stop: result.stop == null
      ? null
      : AiTaskStop.values.byName(result.stop!.name),
  error: result.error == null
      ? null
      : AiTaskError.values.byName(result.error!.name),
  message: result.failure == null
      ? null
      : assistantFailure(BridgeAiError(failure: result.failure!)).message,
  historySaved: result.historySaved,
  localStatus: result.localStatus == null
      ? null
      : AiTaskLocalStatus.values.byName(result.localStatus!.name),
  hasMessage: result.message != null,
);
