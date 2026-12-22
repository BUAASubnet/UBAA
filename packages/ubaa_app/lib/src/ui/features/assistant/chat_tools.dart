import 'package:flutter/material.dart';
import 'package:ubaa_app/domain.dart';

/// 只记录这一轮原生工具实际交付的事件。授权和回答文本都不是执行凭据。
class AiToolProgress {
  bool receivedCard = false;
  final _latest = <AiActivity, AiPhase>{};
  bool get needsCheck => _latest.values.any(
    (phase) => phase == AiPhase.submitting || phase == AiPhase.unknown,
  );

  void record(AiActivity activity, AiPhase phase) {
    if (activity == AiActivity.appAction &&
        phase == AiPhase.completed &&
        _latest[activity] == AiPhase.declined) {
      return;
    }
    _latest[activity] = phase;
  }

  String _label(AiActivity activity, AiPhase phase) {
    final title = switch (activity) {
      AiActivity.appAction => '本机操作',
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
      AiPhase.declined => '已取消',
      AiPhase.submitting => '正在提交',
      AiPhase.applied => '已执行',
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
