import 'dart:async';

import 'package:flutter/material.dart';
import 'package:ubaa_app/domain.dart';

import '../../shared/dialogs/sheet.dart' show UiSheetBody, showUiSheet;
import '../../shared/feedback.dart' show UbaaFeedback;
import '../../shared/file_list/file_tile.dart' show uiFileIcon;
import '../../shared/loading.dart' show LoadingGlyph;
import '../../shared/when.dart'
    show
        uiClock,
        uiFormatIsoDate,
        uiFormatIsoDateTime,
        uiFormatShortDateTime,
        uiWeekdayLabel;
import '../../theme.dart' show UbaaTheme;
import '../mail/format.dart' show mailSendStatusCopy, mailSubjectDisplay;
import '../spoc_classroom/classroom_format.dart' show mediaClock;
import 'chat_file_delivery.dart';
import 'chat_markdown.dart';
import 'chat_message.dart';

part 'chat_choices.dart';
part 'chat_cards.dart';
part 'chat_receipts.dart';
part 'chat_history.dart';

/// 任务卡与 Markdown 并列。操作回调只消费自己的等待事件。
class ChatTaskPanel extends StatelessWidget {
  const ChatTaskPanel({
    super.key,
    required this.turn,
    required this.active,
    required this.onAnswer,
    required this.onLogin,
    required this.openOriginal,
    this.onUndoAgenda,
    this.pickFile,
    this.pickDownload,
    this.previewFile,
    this.onRetainLocalFile,
    this.onOpenMailCompose,
  });

  final AiChatTurn turn;
  final bool active;
  final void Function(AiTaskEvent, VoidCallback) onAnswer;
  final ValueChanged<AiTaskAuthentication> onLogin;
  final VoidCallback? Function(String) openOriginal;
  final Future<bool> Function(String agendaId)? onUndoAgenda;
  final AiFilePicker? pickFile;
  final AiFileDownloadPicker? pickDownload;
  final AiFileDownloadPicker? previewFile;
  final ValueChanged<BhpanLocalFile>? onRetainLocalFile;
  final ValueChanged<AiMailDraftProposal>? onOpenMailCompose;

  @override
  Widget build(BuildContext context) {
    final task = turn.task!;
    final hasUncertain = task.ledger.values.any(
      (item) => item.state == AiLedgerState.uncertain,
    );
    var lastSucceededGroup = -1;
    for (var i = 0; i < task.actionGroups.length; i++) {
      if (task.actionGroups[i].receipts.values.any(
        (item) => item.state == AiLedgerState.succeeded,
      )) {
        lastSucceededGroup = i;
      }
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final delivery in task.fileDeliveries)
          ChatFileDeliveryCard(
            key: ObjectKey(delivery),
            card: delivery,
            pickDownload: pickDownload,
            previewFile: previewFile,
          ),
        for (final (index, group) in task.actionGroups.indexed)
          _StatefulActionCard(
            key: ObjectKey(group),
            group: group,
            active: active,
            softenFailed: !hasUncertain && index < lastSucceededGroup,
            openOriginal: openOriginal,
            onUndoAgenda: onUndoAgenda,
            pickFile: pickFile,
            onRetainLocalFile: onRetainLocalFile,
            onOpenMailCompose: onOpenMailCompose,
            onDecide: (approval, decision, edits, {VoidCallback? onConsumed}) =>
                onAnswer(approval, () {
                  task.settleApproval(
                    approval,
                    approved: decision.approved,
                    edits: edits,
                  );
                  approval.respondDecision(decision);
                  onConsumed?.call();
                }),
          ),
        if (task.loginError case final message?)
          ChatNotice(message, error: true),
        if (task.endLabel case final message?)
          ChatNotice(
            message,
            error:
                task.finish?.error != null ||
                task.finish?.stop == AiTaskStop.failed,
          ),
        if (turn.error case final error?)
          ChatNotice(error, error: true, issueId: turn.errorIssueId),
        if (turn.stopped) ChatNotice(_stopped(task)),
        if (task.finish?.historySaved == false)
          const ChatNotice('本轮未保存到历史，请保留需要的结果。'),
        if (active && task.pending != null && task.pending is! AiTaskApproval)
          _question(context, turn, task.pending!)
        else if (active &&
            task.pending == null &&
            task.finish == null &&
            !task.hasTrace &&
            !task.steps.values.any(
              (step) => step.state == AiToolStepState.running,
            ))
          if (task.phase == AiTaskPhase.running &&
              task.reasoning.isEmpty &&
              !task.delivered &&
              turn.explanation.isEmpty)
            const ChatThinking()
          else if (task.phase != AiTaskPhase.running ||
              turn.explanation.isEmpty)
            Semantics(liveRegion: true, child: Text(_progress(task))),
      ],
    );
  }
}
