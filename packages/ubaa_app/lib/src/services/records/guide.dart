import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_domain/ubaa_domain.dart';

import '../business/job.dart' show businessDate;

/// 设备能力与资料共用本轮撤销检查，不把本机文本、选取结果或诊断信息带回模型。
Future<void> bindLocalGuide(
  BridgeAiTurn bridge,
  AiTurnTools tools,
  Future<bool> Function() valid,
) async {
  final guide = tools.guide;
  if (guide == null ||
      tools.business != null ||
      tools.notice != null ||
      tools.agenda?.selection != null ||
      tools.record != null ||
      tools.recall != null ||
      tools.campusQuery ||
      tools.campus != null) {
    return;
  }
  var consumed = false;
  await bridge.bindGuide(
    run: (plan) async {
      if (consumed) return BridgeRecordState.cancelled;
      consumed = true;
      try {
        if (!await valid()) return BridgeRecordState.cancelled;
        final command = AiGuideCommand.values.byName(plan.command.name);
        if (tools.readOnly &&
            command.kind != AiGuideKind.query &&
            command.kind != AiGuideKind.inspect) {
          return BridgeRecordState.needsSelection;
        }
        final from = businessDate(plan.from),
            through = businessDate(plan.through);
        if ((plan.from != null || plan.through != null) &&
            (from == null || through == null || from.compareTo(through) > 0)) {
          return BridgeRecordState.needsSelection;
        }
        final card = await guide(
          AiGuidePlan(
            from: from,
            through: through,
            includeCompleted: plan.includeCompleted,
            command: command,
            section: plan.section,
            course: plan.course,
            session: plan.session,
          ),
          valid,
        );
        if (!await valid()) return BridgeRecordState.cancelled;
        if (card == null) return BridgeRecordState.needsSelection;
        tools.onCard(card);
        return card.unknown
            ? BridgeRecordState.unavailable
            : BridgeRecordState.shown;
      } on Object {
        return BridgeRecordState.cancelled;
      }
    },
  );
}
