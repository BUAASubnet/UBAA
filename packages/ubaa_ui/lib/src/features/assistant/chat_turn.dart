part of 'chat_message.dart';

/// 模型说明和本机回执分开存放。业务表单仅收集参数，不切换任务回复的类型。
final class AiChatTurn {
  AiChatTurn(
    this.prompt,
    this.profile,
    this.tools, {
    required this.dedicated,
    this.business = false,
  });
  final String prompt;
  final AiModelProfile profile;
  final AiToolProgress tools;
  final bool dedicated;
  final elapsed = Stopwatch()..start();
  final explanation = StringBuffer();
  final _local = StringBuffer();
  final cards = <AiToolCard>[];
  bool business;
  bool legacyWrite = false;
  bool businessRecorded = false;
  bool stopped = false;
  bool historyUnsaved = false;
  AiAgendaStatus? receipt;
  String? error;
  VoidCallback? destination;
  ChatTaskView? task;
  Widget? fileStep;

  String get model => profile.model;
  StringBuffer get answer => business || receipt != null ? _local : explanation;
  bool get blocksReplay =>
      legacyWrite ||
      receipt == AiAgendaStatus.applied ||
      receipt == AiAgendaStatus.unknown ||
      task?.blocksReplay == true;
  bool get replayable =>
      !dedicated && !business && receipt == null && !blocksReplay;
  bool get delivered =>
      answer.toString().trim().isNotEmpty ||
      cards.isNotEmpty ||
      receipt != null ||
      task?.delivered == true;

  void close() {
    elapsed.stop();
    task?.pending = null;
    task?.login = null;
    fileStep = null;
  }

  Iterable<Widget> resultCards({
    AiToolCard? availablePlan,
    ValueChanged<AiStudySelection>? onSelect,
  }) sync* {
    for (final card in cards) {
      if (card.title == publicCampusTitle) {
        yield SelectionArea(child: AiResultCard(card));
      } else {
        yield AiResultCard(
          card,
          onSelect: card == availablePlan ? onSelect : null,
        );
      }
    }
  }

  List<Widget> messages(
    BuildContext context, {
    required bool active,
    required Widget Function(String) question,
    required AiToolCard? availablePlan,
    required ValueChanged<AiStudySelection>? onSelect,
  }) {
    final local = business || receipt != null;
    return [
      question(prompt),
      ?tools.status(context, active),
      ...resultCards(availablePlan: availablePlan, onSelect: onSelect),
      if (!local || explanation.isNotEmpty)
        AiChatMessage(
          model: model,
          answer: explanation.toString(),
          generating:
              !local && active && (explanation.isNotEmpty || cards.isEmpty),
          stopped: !local && stopped,
          error: local ? null : error,
        ),
      if (local && historyUnsaved) const Text('本轮摘要未保存，请核对业务结果，不要重复提交。'),
      if (business && _local.isNotEmpty)
        SelectableText('本机办理结果：\n$_local')
      else if (local)
        AiChatMessage(
          model: business ? '本机办理' : agendaReceiptLabel(receipt!),
          plain: true,
          answer: _local.toString(),
          generating: active,
          stopped: stopped,
          error: error,
        ),
    ];
  }
}

/// 每条消息独占一份展示状态。只保留当前需要回答的事件，不复制业务执行状态。
final class ChatTaskView {
  AiTaskPhase phase = AiTaskPhase.running;
  AiTaskDelivery? delivery;
  AiTaskEvent? pending;
  ({AiTaskAuthentication request, AiTaskDelivery? previous})? login;
  AiTaskFinished? finish;
  final saved = <AiDataCategory>{};
  AiTaskUsage? usage;
  final receipts = <int, AiTaskReceipt>{};
  final titles = <int, String>{};
  bool inFlight = false;
  String? loginError;

  bool get delivered =>
      delivery != null ||
      receipts.isNotEmpty ||
      finish != null ||
      loginError != null;
  bool get blocksReplay =>
      inFlight ||
      const {
        AiTaskLocalStatus.applied,
        AiTaskLocalStatus.handoff,
        AiTaskLocalStatus.unknown,
        AiTaskLocalStatus.partial,
      }.contains(finish?.localStatus) ||
      receipts.values.any((r) => r.blocksReplay) ||
      finish?.stop == AiTaskStop.unknown ||
      finish?.stop == AiTaskStop.pending;

  AiTaskRow? row(String? reference) {
    if (reference == null) return null;
    return delivery?.cards
        .expand((card) => card.rows)
        .where((item) => item.reference == reference)
        .singleOrNull;
  }

  void receive(AiTaskEvent event) {
    switch (event) {
      case AiTaskProgress():
        phase = event.phase;
        if (phase == AiTaskPhase.executing || phase == AiTaskPhase.checking) {
          inFlight = true;
        }
      case AiTaskDelivery():
        delivery = event;
      case AiTaskAgendaReview() ||
          AiTaskOptions() ||
          AiTaskApproval() ||
          AiTaskPermission() ||
          AiTaskSelection() ||
          AiTaskConfirmation() ||
          AiTaskAuthentication():
        pending = event;
      case AiTaskPermissionSaved():
        saved.add(event.category);
      case AiTaskReceipt():
        receipts[event.index] = event;
        if (row(event.reference) case final item?) {
          titles[event.index] = item.title;
        }
        if (event.status != AiTaskWriteStatus.notExecuted) inFlight = false;
      case AiTaskUsage():
        usage = event;
      case AiTaskFinished():
        finish = event;
        pending = null;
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
    if (end.hasMessage && receipts.isEmpty && end.localStatus == null) {
      return '模型回答 · 本轮未办理业务';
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
      AiTaskStop.denied => '未获允许，已停止后续步骤。',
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

  bool get deliveredWithoutEnd => receipts.isNotEmpty || delivery != null;
}
