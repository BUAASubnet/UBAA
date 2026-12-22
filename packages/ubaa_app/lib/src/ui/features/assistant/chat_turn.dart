part of 'chat_message.dart';

/// 模型说明和本机回执分开存放。业务表单仅收集参数，不切换任务回复的类型。
final class AiChatTurn {
  AiChatTurn(this.prompt, this.profile, this.tools, {required this.dedicated});
  final String prompt;
  final AiModelProfile profile;
  final AiToolProgress tools;
  final bool dedicated;
  final control = AiTaskControl();
  final elapsed = Stopwatch()..start();
  final explanation = StringBuffer();
  final cards = <AiToolCard>[];
  bool effectStarted = false;
  bool stopped = false;
  String? error;
  VoidCallback? destination;
  ChatTaskView? task;

  String get model => profile.model;
  bool get hasToolActivity =>
      tools.receivedCard ||
      task?.steps.isNotEmpty == true ||
      task?.ledger.isNotEmpty == true;
  bool get blocksReplay => effectStarted || task?.blocksReplay == true;
  bool get replayable => !dedicated && !blocksReplay;
  bool get delivered =>
      explanation.isNotEmpty || cards.isNotEmpty || task?.delivered == true;

  void close() {
    elapsed.stop();
    task?.pending = null;
    task?.login = null;
  }

  Iterable<Widget> resultCards() sync* {
    for (final card in cards) {
      yield AiResultCard(card);
    }
  }
}

sealed class AiTraceEntry {}

final class AiTraceReasoning extends AiTraceEntry {
  final text = StringBuffer();
}

final class AiTraceTool extends AiTraceEntry {
  AiTraceTool(this.step);
  AiToolStep step;
  final reads = <AiHistoryCard>[];
}

enum AiActionGroupStage { pending, submitting, cancelled, settled }

final class AiActionGroup {
  AiActionGroup.fromApproval(this.approval)
    : stage = AiActionGroupStage.pending;

  AiActionGroup.fromReceipt(AiLedgerReceipt receipt)
    : approval = null,
      stage = AiActionGroupStage.settled {
    receipts[receipt.operation] = receipt;
  }

  final AiTaskApproval? approval;
  AiActionGroupStage stage;
  final receipts = <int, AiLedgerReceipt>{};
  final edits = <int, AiApprovalEdit>{};
  final undoneAgendaIds = <String>{};
}

/// 每条消息独占一份展示状态。只保留当前需要回答的事件，不复制业务执行状态。
final class ChatTaskView {
  final reasoning = StringBuffer();
  final trace = <AiTraceEntry>[];
  final reads = <AiHistoryCard>[];
  final ledger = <int, AiLedgerReceipt>{};
  final actionGroups = <AiActionGroup>[];
  AiTaskPhase phase = AiTaskPhase.running;
  AiTaskEvent? pending;
  AiTaskAuthentication? login;
  AiTaskFinished? finish;
  final steps = <int, AiToolStep>{};
  AiTaskUsage? usage;
  bool inFlight = false;
  String? loginError;

  bool get hasTrace =>
      trace.isNotEmpty ||
      reasoning.isNotEmpty ||
      steps.isNotEmpty ||
      usage != null;

  void clearReasoning() {
    reasoning.clear();
    trace.removeWhere((entry) => entry is AiTraceReasoning);
  }

  /// 纯查询轮次主屏最多展示 1 张聚合结果卡；写操作或交互轮次主屏不弹读卡片（均收纳在顶部过程行内）。
  AiHistoryCard? get promotedReadCard {
    if (reads.isEmpty) return null;
    if (actionGroups.isNotEmpty || ledger.isNotEmpty || pending != null) {
      return null;
    }
    for (final card in reads.reversed) {
      if (card.rows.any((row) => row.recording != null)) return card;
    }
    for (final card in reads.reversed) {
      if (card.rows.isNotEmpty) return card;
    }
    return reads.last;
  }

  bool get delivered =>
      reads.isNotEmpty ||
      ledger.isNotEmpty ||
      actionGroups.any((g) => g.stage == AiActionGroupStage.settled) ||
      finish != null ||
      loginError != null;
  bool get blocksReplay =>
      ledger.isNotEmpty ||
      inFlight ||
      const {
        AiTaskLocalStatus.applied,
        AiTaskLocalStatus.handoff,
        AiTaskLocalStatus.unknown,
        AiTaskLocalStatus.partial,
      }.contains(finish?.localStatus) ||
      finish?.stop == AiTaskStop.unknown ||
      finish?.stop == AiTaskStop.pending;

  void receive(AiTaskEvent event) {
    switch (event) {
      case AiReasoningDelta():
        reasoning.write(event.text);
        if (trace.isNotEmpty && trace.last is AiTraceReasoning) {
          (trace.last as AiTraceReasoning).text.write(event.text);
        } else {
          final segment = AiTraceReasoning()..text.write(event.text);
          trace.add(segment);
        }
      case AiReadCard():
        reads.add(event.card);
        for (var i = trace.length - 1; i >= 0; i--) {
          if (trace[i] case final AiTraceTool tool) {
            tool.reads.add(event.card);
            break;
          }
        }
      case AiTextReset():
        break;
      case AiLedgerReceipt():
        ledger[event.operation] = event;
        inFlight = false;
        _attachReceipt(event);
      case AiTaskProgress():
        phase = event.phase;
        if (phase == AiTaskPhase.executing || phase == AiTaskPhase.checking) {
          inFlight = true;
        }
      case AiTaskApproval():
        pending = event;
        // 同轮若存在尚未提交的旧确认组，先移除避免残留死卡
        actionGroups.removeWhere((g) => g.stage == AiActionGroupStage.pending);
        actionGroups.add(AiActionGroup.fromApproval(event));
      case AiTaskQuestion() || AiTaskAuthentication():
        if (event is AiTaskAuthentication) clearReasoning();
        pending = event;
      case AiToolStep():
        steps[event.stepId] = event;
        final existing = trace
            .whereType<AiTraceTool>()
            .where((item) => item.step.stepId == event.stepId)
            .firstOrNull;
        if (existing != null) {
          existing.step = event;
        } else {
          trace.add(AiTraceTool(event));
        }
      case AiTaskUsage():
        usage = event;
      case AiTaskFinished():
        if (event.stop == AiTaskStop.cancelled) clearReasoning();
        finish = event;
        pending = null;
        actionGroups.removeWhere((g) => g.stage == AiActionGroupStage.pending);
    }
  }

  void _attachReceipt(AiLedgerReceipt receipt) {
    // 优先更新已有同 operation 的动作组
    for (final group in actionGroups.reversed) {
      if (group.receipts.containsKey(receipt.operation)) {
        group.receipts[receipt.operation] = receipt;
        group.stage = AiActionGroupStage.settled;
        return;
      }
    }
    // 其次绑定到最近一次提交中的动作组（原位变态）
    for (final group in actionGroups.reversed) {
      if (group.stage == AiActionGroupStage.submitting ||
          group.stage == AiActionGroupStage.cancelled) {
        group.receipts[receipt.operation] = receipt;
        group.stage = AiActionGroupStage.settled;
        return;
      }
    }
    // 若最近一个 settled 组来自同一次多项审批且尚未收满回执，则并入同一张动作卡
    if (actionGroups.isNotEmpty) {
      final last = actionGroups.last;
      final expected = last.approval?.items.length ?? 0;
      if (last.stage == AiActionGroupStage.settled &&
          expected > 1 &&
          last.receipts.length < expected) {
        last.receipts[receipt.operation] = receipt;
        return;
      }
    }
    // 独立回执（如表单直提或无前置审批）
    actionGroups.add(AiActionGroup.fromReceipt(receipt));
  }

  void settleApproval(
    AiTaskApproval approval, {
    required bool approved,
    Map<int, AiApprovalEdit> edits = const {},
  }) {
    for (final group in actionGroups.reversed) {
      if (identical(group.approval, approval)) {
        group.edits
          ..clear()
          ..addAll(edits);
        group.stage = approved
            ? AiActionGroupStage.submitting
            : AiActionGroupStage.cancelled;
        return;
      }
    }
  }

  String? get endLabel {
    final end = finish;
    if (end == null) return null;
    if (end.message != null) return end.message;
    if (end.error != null) {
      return switch (end.error!) {
        AiTaskError.model => '模型服务未能完成回答。',
        AiTaskError.budget => '本轮已达到调用上限，请缩小查询范围。',
        AiTaskError.invalidCall ||
        AiTaskError.invalidReply => '操作内容不完整，已停止后续步骤。',
        AiTaskError.repeatedCall => '已阻止重复调用，请核对已有结果。',
        AiTaskError.waiting => '仍有步骤需要处理。',
        AiTaskError.finished => '这项任务已结束。',
      };
    }
    if (ledger.isNotEmpty) return null;
    if (end.hasMessage &&
        end.localStatus == null &&
        (end.stop == null || end.stop == AiTaskStop.finished)) {
      return null;
    }
    if (end.localStatus != null && end.stop == AiTaskStop.finished) {
      return switch (end.localStatus!) {
        AiTaskLocalStatus.shown ||
        AiTaskLocalStatus.applied ||
        AiTaskLocalStatus.declined ||
        AiTaskLocalStatus.skipped ||
        AiTaskLocalStatus.handoff => null,
        AiTaskLocalStatus.cancelled => '已取消后续步骤。',
        AiTaskLocalStatus.failed => '未能完成，请核对查询范围或业务条件。',
        AiTaskLocalStatus.partial => '只完成了部分项目，请核对清单。',
        AiTaskLocalStatus.unknown => '结果待核对，请勿重复提交。',
      };
    }
    return switch (end.stop) {
      AiTaskStop.unrelated => '这项操作超出了本次委托。',
      AiTaskStop.incomplete => '资料不完整，已停止后续步骤。',
      AiTaskStop.unsupported => '暂不支持这项操作，请到原业务页查看。',
      AiTaskStop.ineligible => '当前不满足办理条件。',
      AiTaskStop.changed => '办理条件已变化，请重新选择。',
      AiTaskStop.conflict => '发现冲突，已停止后续步骤。',
      AiTaskStop.noMatch => '没有找到符合条件的项目。',
      AiTaskStop.duplicate => '已存在相同项目，没有重复办理。',
      AiTaskStop.rejected => '本次办理未通过。',
      AiTaskStop.pending => '等待业务审核，请到原页核对。',
      AiTaskStop.cancelled => '已取消后续步骤。',
      AiTaskStop.unknown => '结果待核对，请勿重复提交。',
      AiTaskStop.failed => '本轮未能完成，请查看已有结果。',
      AiTaskStop.finished || null => deliveredWithoutEnd ? null : '本轮已结束。',
    };
  }

  bool get deliveredWithoutEnd => ledger.isNotEmpty;
}
