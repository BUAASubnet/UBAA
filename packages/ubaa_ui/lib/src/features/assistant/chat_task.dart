import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:ubaa_domain/ubaa_domain.dart';

import '../spoc_classroom/classroom_format.dart' show mediaClock;
import 'chat_markdown.dart';
import 'chat_message.dart';
import 'tool_steps.dart';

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
  });

  final AiChatTurn turn;
  final bool active;
  final void Function(AiTaskEvent, VoidCallback) onAnswer;
  final ValueChanged<AiTaskAuthentication> onLogin;
  final VoidCallback? Function(String) openOriginal;

  @override
  Widget build(BuildContext context) {
    final task = turn.task!;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (task.steps.isNotEmpty)
          ToolSteps(steps: task.steps.values, active: active),
        for (final item in task.ledger.values)
          if (!item.attention) LedgerCard(item, key: ValueKey(item.operation)),
        if (task.loginError case final message?) Text(message),
        if (task.endLabel case final message?) Text(message),
        if (turn.error case final error?) Text(error),
        if (turn.stopped) Text(_stopped(task)),
        if (task.finish?.historySaved == false)
          const Text('本轮未保存到历史，请保留需要的结果。'),
        if (task.usage case final usage? when !active)
          _meter(usage, turn.elapsed.elapsed),
        if (active && task.pending != null)
          _question(turn, task.pending!)
        else if (active &&
            task.finish == null &&
            !task.steps.values.any(
              (step) => step.state == AiToolStepState.running,
            ))
          if (task.phase == AiTaskPhase.running &&
              task.reasoning.isEmpty &&
              !task.delivered &&
              turn.explanation.isEmpty)
            const ChatThinking()
          else
            Semantics(liveRegion: true, child: Text(_progress(task))),
      ],
    );
  }
}
