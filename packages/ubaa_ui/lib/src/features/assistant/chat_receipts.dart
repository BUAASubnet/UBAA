part of 'chat_task.dart';

String _status(AiTaskReceipt item) => switch (item.status) {
  AiTaskWriteStatus.notExecuted => '未执行',
  AiTaskWriteStatus.notSent => '未发送',
  AiTaskWriteStatus.possiblySent ||
  AiTaskWriteStatus.unknown => switch (item.outcome) {
    AiTaskOutcome.submitted => '已提交，待核对',
    AiTaskOutcome.created => '创建结果待核对',
    AiTaskOutcome.notSent => '服务报告未发送，待核对',
    AiTaskOutcome.rejected => '服务报告未通过，待核对',
    AiTaskOutcome.unknown || null => '可能已提交，待核对',
  },
  AiTaskWriteStatus.rejected => '未生效',
  AiTaskWriteStatus.verified => switch (item.kind) {
    AiTaskAction.renew => '已核实续借生效',
    AiTaskAction.reserve => '已核实预约成立',
    AiTaskAction.todo => '已核实待办已创建',
    AiTaskAction.event => '已核实日程已创建',
  },
};

AiGuideCommand chatActionPage(AiTaskAction action) => switch (action) {
  AiTaskAction.renew => AiGuideCommand.loans,
  AiTaskAction.reserve => AiGuideCommand.venues,
  AiTaskAction.todo || AiTaskAction.event => AiGuideCommand.agenda,
};

String _reason(UbaaErrorCode error) => switch (error) {
  UbaaErrorCode.permissionDenied => '没有办理权限',
  UbaaErrorCode.authenticationRequired => '需要重新登录',
  UbaaErrorCode.networkError || UbaaErrorCode.timeout => '网络连接中断或超时',
  UbaaErrorCode.intentExpired => '本次办理请求已失效',
  UbaaErrorCode.operationConflict => '操作冲突',
  UbaaErrorCode.businessRejected => '业务系统拒绝了本次操作',
  UbaaErrorCode.unsupported => '当前条件下无法办理',
  UbaaErrorCode.invalidInput => '请检查办理内容',
  UbaaErrorCode.invalidCredentials ||
  UbaaErrorCode.passwordRiskConfirmationFailed => '登录验证未通过',
  UbaaErrorCode.upstreamUnavailable ||
  UbaaErrorCode.businessUnavailable => '业务服务暂不可用',
  UbaaErrorCode.upstreamChanged ||
  UbaaErrorCode.parseError => '业务返回内容已变化，请到原页核对',
  UbaaErrorCode.internalError => '处理结果时发生错误',
  UbaaErrorCode.confirmationRequired => '需要确认办理内容',
  UbaaErrorCode.outcomeUnknown => '未能确认是否生效',
  UbaaErrorCode.updateRequired => appUpdateRequiredMessage,
};

extension _ReceiptCards on ChatTaskPanel {
  Widget _receipt(ChatTaskView task, AiTaskReceipt item) {
    final open = openOriginal(chatActionPage(item.kind));
    final check =
        item.status == AiTaskWriteStatus.unknown ||
        item.status == AiTaskWriteStatus.possiblySent;
    final details = [
      ?task.titles[item.index],
      if (item.dueDate case final date?) '应还日：$date',
      if (item.start != null || item.end != null)
        _timeRange(item.start, item.end),
      if (item.resolvedRoute case final route?) '办理路线：${route.label}',
    ];
    return _inlineCard(
      '${_actionName(item.kind)}回执 · ${_status(item)}',
      [
        for (final line in details) Text(line),
        if (item.orderId case final id? when id > 0) Text('订单号：$id'),
        if (item.errorCode case final error?) Text(_reason(error)),
        if (check && item.kind == AiTaskAction.reserve)
          const Text('请在原路线的预约记录中核对，勿重复提交。'),
        if (open != null)
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              onPressed: open,
              icon: const Icon(Icons.open_in_new, size: 18),
              label: Text(check ? '核对状态' : '查看原页'),
            ),
          ),
      ],
      key: ValueKey(('receipt', item.index)),
      summary: () => details.join('\n'),
    );
  }
}

Widget _meter(AiTaskUsage usage, Duration elapsed) => ExpansionTile(
  tilePadding: EdgeInsets.zero,
  title: const Text('本轮用量'),
  children: [
    Align(
      alignment: Alignment.centerLeft,
      child: Text(
        [
          '模型请求 ${usage.requests} 次 · 工具调用 ${usage.tools} 次',
          if (usage.inputTokens case final count?) '输入 $count Token',
          if (usage.outputTokens case final count?) '输出 $count Token',
          '本轮用时 ${(elapsed.inMilliseconds / 1000).toStringAsFixed(1)} 秒（含等待操作）',
        ].join('\n'),
      ),
    ),
  ],
);

String _progress(ChatTaskView task) => switch (task.phase) {
  AiTaskPhase.running => '正在处理…',
  AiTaskPhase.user => '正在准备选项…',
  AiTaskPhase.authentication => '等待登录…',
  AiTaskPhase.host => '正在查询和核实资料…',
  AiTaskPhase.executing => '正在提交，请勿重复操作…',
  AiTaskPhase.checking => '正在核对办理结果…',
  AiTaskPhase.finished => '正在整理结果…',
};

String _stopped(ChatTaskView task) {
  if (task.receipts.values.any(
        (item) =>
            item.status == AiTaskWriteStatus.unknown ||
            item.status == AiTaskWriteStatus.possiblySent,
      ) ||
      task.inFlight) {
    return '已停止等待，办理结果待核对。';
  }
  return task.blocksReplay ? '已停止后续步骤，已返回的结果见上方。' : '已停止，未提交。';
}
