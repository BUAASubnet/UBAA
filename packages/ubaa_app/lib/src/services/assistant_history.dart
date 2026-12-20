import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_domain/ubaa_domain.dart';

import '../bridge/agenda/models.dart';

AiTaskRow _row(BridgeHistoryRow row) => (
  title: row.title,
  subtitle: row.subtitle,
  badge: row.badge,
  recording: switch (row.recording) {
    null => null,
    final point => (
      kcid: point.kcid,
      courseId: point.courseId,
      subId: point.subId,
      seconds: point.seconds,
    ),
  },
  reference: null,
  date: row.date,
  start: row.start == null ? null : fromAgendaTime(row.start!),
  end: row.end == null ? null : fromAgendaTime(row.end!),
  notArranged: row.notArranged,
  remaining: row.remaining,
  available: row.available,
  restriction: null,
);

AiHistoryCard projectHistoryCard(BridgeAiHistoryCard card) => (
  kind: AiHistoryCardKind.values.byName(card.kind.name),
  fetchedAtMs: card.fetchedAtMs.toInt(),
  rows: List<AiTaskRow>.unmodifiable(card.rows.map(_row)),
  coverage: card.coverage == null
      ? null
      : AiTaskCoverage.values.byName(card.coverage!.name),
  linked: card.linked,
);
