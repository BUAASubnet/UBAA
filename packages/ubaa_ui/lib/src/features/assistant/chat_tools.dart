import 'package:flutter/material.dart';
import 'package:ubaa_domain/ubaa_domain.dart';

import '../../shared/dialogs/scope_boundary.dart';

/// 只记录这一轮原生工具实际交付的事件。授权和回答文本都不是执行凭据。
class AiToolProgress {
  bool receivedCard = false;
  bool memoryRequested = false;
  final _latest = <AiActivity, AiPhase>{};
  final _receipts = <String>[];

  bool get agendaUnknown => _latest[AiActivity.agenda] == AiPhase.unknown;
  bool get needsCheck => _latest.values.any(
    (phase) => phase == AiPhase.submitting || phase == AiPhase.unknown,
  );

  void record(AiActivity activity, AiPhase phase) {
    if (activity == AiActivity.guide &&
        phase == AiPhase.completed &&
        _latest[activity] == AiPhase.declined) {
      return;
    }
    if (activity == AiActivity.memory) {
      memoryRequested = true;
      // 一次请求可能并行保存多条记忆。调用结束不能覆盖各条已收到的回执。
      if (phase == AiPhase.saved ||
          phase == AiPhase.forgotten ||
          phase == AiPhase.recalled) {
        _receipts.add(_label(activity, phase));
        _latest.remove(activity);
        return;
      }
      final last = _latest[activity];
      if (phase == AiPhase.completed &&
          last != AiPhase.started &&
          last != AiPhase.interaction &&
          last != AiPhase.suggestion) {
        return;
      }
      if (phase == AiPhase.skipped && last == AiPhase.declined) return;
    }
    _latest[activity] = phase;
  }

  String _label(AiActivity activity, AiPhase phase) {
    final title = switch (activity) {
      AiActivity.campus => '校园查询',
      AiActivity.classrooms => '空教室',
      AiActivity.study => '复习规划',
      AiActivity.records => '本机资料',
      AiActivity.guide => '校园资料与本机操作',
      AiActivity.memory => '个人记忆',
      AiActivity.business => '业务办理',
      AiActivity.agenda => '个人日程',
      AiActivity.assistant => '助手',
    };
    final state = switch (phase) {
      AiPhase.started => '执行中',
      AiPhase.completed => '调用结束',
      AiPhase.failed => '执行失败',
      AiPhase.skipped => '未执行',
      AiPhase.cancelled => '已停止',
      AiPhase.confirmation => '等待你确认',
      AiPhase.interaction => '等待你操作',
      AiPhase.suggestion => '等待你确认是否保存',
      AiPhase.declined => '已拒绝',
      AiPhase.authorized => '本轮已允许查询',
      AiPhase.submitting => '正在提交',
      AiPhase.applied => activity == AiActivity.business ? '办理成功' : '已执行',
      AiPhase.unknown => '结果待核对，请勿重复提交',
      AiPhase.saved => '保存成功',
      AiPhase.forgotten => '已删除',
      AiPhase.recalled => '已提供本轮所选记忆',
      AiPhase.partial => '仅部分完成，请核对清单',
      AiPhase.handoff => '已转交，请在原页面核对',
    };
    return '$title：$state';
  }

  AiPhase _visible(AiPhase phase, bool active) {
    if (active) return phase;
    if (phase == AiPhase.submitting) return AiPhase.unknown;
    if (const {
      AiPhase.started,
      AiPhase.confirmation,
      AiPhase.interaction,
      AiPhase.suggestion,
    }.contains(phase)) {
      return AiPhase.cancelled;
    }
    return phase;
  }

  Widget? status(BuildContext context, bool active) {
    final lines = [
      ..._receipts,
      for (final item in _latest.entries)
        _label(item.key, _visible(item.value, active)),
      if (receivedCard) '数据范围见本轮卡片',
    ];
    if (lines.isEmpty) return null;
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Text(
        lines.join('\n'),
        style: Theme.of(context).textTheme.bodySmall,
      ),
    );
  }
}

Future<void> showToolEvidence(
  BuildContext context,
  ValueNotifier<int> scope, {
  required bool automatic,
  required bool files,
  required bool temporary,
  required bool campus,
  required bool memory,
}) => showDialog<void>(
  context: context,
  builder: (context) => UiScopeBoundary(
    generation: scope,
    child: AlertDialog(
      title: const Text('工具能力'),
      scrollable: true,
      content: Text(
        '直接说你想做什么。可以查课表、作业、借阅和场地，也可以让助手结合空档安排复习。分析个人资料前会检查你给当前模型的权限。\n\n'
        '改日程、选课和预约需要核对并确认。${automatic ? '你已允许自动续借符合条件的单本图书。' : '续借前也会请你确认。'}'
        '${files ? '文件在本机选择和交付。' : ''}${temporary ? '临时对话不使用个人记忆。' : ''}\n\n'
        '校园查询：${campus ? '已收到原生工具卡片' : '尚未验证'}\n'
        '个人记忆：${memory ? '已收到原生工具请求' : '尚未验证'}\n\n'
        '上方记录来自当前对话，打开此页不会联网。未收到事件不代表模型不支持。可在模型服务中点击「测试连接」，单独检测流式输出和工具调用。',
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('知道了'),
        ),
      ],
    ),
  ),
);
