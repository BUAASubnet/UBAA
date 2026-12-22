import 'dart:async';

import 'package:flutter/material.dart';
import 'package:ubaa_app/domain.dart';

import 'chat_message.dart';
import 'chat_task.dart' show showReadCardsSheet;

class ChatDisclosure extends StatefulWidget {
  const ChatDisclosure({
    required this.label,
    required this.leading,
    required this.content,
    super.key,
  });
  final String label;
  final Widget leading, content;
  @override
  State<ChatDisclosure> createState() => _ChatDisclosureState();
}

class _ChatDisclosureState extends State<ChatDisclosure> {
  bool _open = false;
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final muted = theme.colorScheme.onSurfaceVariant;
    const duration = Duration(milliseconds: 180);
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Material(
        color: theme.colorScheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(14),
        clipBehavior: Clip.antiAlias,
        child: DefaultTextStyle(
          style: theme.textTheme.bodySmall!.copyWith(color: muted),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Semantics(
                expanded: _open,
                button: true,
                child: InkWell(
                  onTap: () => setState(() => _open = !_open),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 9,
                    ),
                    child: Row(
                      children: [
                        IconTheme(
                          data: IconThemeData(size: 16, color: muted),
                          child: widget.leading,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            widget.label,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        AnimatedRotation(
                          turns: _open ? 0.5 : 0,
                          duration: duration,
                          child: Icon(
                            Icons.keyboard_arrow_down,
                            size: 18,
                            color: muted,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              AnimatedSize(
                duration: duration,
                alignment: Alignment.topCenter,
                child: _open
                    ? Padding(
                        padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
                        child: widget.content,
                      )
                    : const SizedBox.shrink(),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 顶部统一执行过程条：按真实发生时序合并思考片段、工具步骤、过程查询证据与本轮用量。
class ActivityTraceBar extends StatefulWidget {
  const ActivityTraceBar({
    required this.task,
    required this.active,
    required this.hasAnswer,
    required this.elapsed,
    required this.model,
    required this.openOriginal,
    this.onRecording,
    super.key,
  });

  final ChatTaskView task;
  final bool active;
  final bool hasAnswer;
  final Duration elapsed;
  final String model;
  final VoidCallback? Function(String) openOriginal;
  final ValueChanged<AiRecordingPoint>? onRecording;

  @override
  State<ActivityTraceBar> createState() => _ActivityTraceBarState();
}

class _ActivityTraceBarState extends State<ActivityTraceBar> {
  static const _minToolDisplay = Duration(milliseconds: 750);

  bool _open = false;
  String? _heldLabel;
  DateTime? _heldUntil;
  String? _queuedLabel;
  Timer? _holdTimer;

  @override
  void initState() {
    super.initState();
    _syncLabel();
  }

  @override
  void dispose() {
    _holdTimer?.cancel();
    super.dispose();
  }

  @override
  void didUpdateWidget(ActivityTraceBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    // 正文开始流式输出或整轮结束时自动收起过程条，把屏幕留给正文与交付卡
    if ((!oldWidget.hasAnswer && widget.hasAnswer) ||
        (oldWidget.active && !widget.active)) {
      _open = false;
    }
    _syncLabel();
  }

  bool get _isBusy {
    final task = widget.task;
    final running = task.steps.values.any(
      (s) => s.state == AiToolStepState.running,
    );
    return widget.active &&
        task.pending == null &&
        (running || !widget.hasAnswer);
  }

  bool _isToolLabel(String label) =>
      label.startsWith('正在') && label != '正在整理结果…' && label != '正在处理…';

  void _syncLabel() {
    final next = _summaryLabel();
    if (!_isBusy) {
      _holdTimer?.cancel();
      _holdTimer = null;
      _heldLabel = next;
      _heldUntil = null;
      _queuedLabel = null;
      return;
    }
    final now = DateTime.now();
    final current = _heldLabel;
    if (current == null || current == next) {
      _heldLabel = next;
      if (_isToolLabel(next) && _heldUntil == null) {
        _heldUntil = now.add(_minToolDisplay);
      }
      _queuedLabel = null;
      return;
    }
    // 从通用思考文案切到具体工具调用时立即展示，避免错过工具名。
    if (!_isToolLabel(current) && _isToolLabel(next)) {
      _holdTimer?.cancel();
      _holdTimer = null;
      _heldLabel = next;
      _heldUntil = now.add(_minToolDisplay);
      _queuedLabel = null;
      return;
    }
    final until = _heldUntil;
    if (until != null && now.isBefore(until)) {
      _queuedLabel = next;
      _holdTimer ??= Timer(until.difference(now), () {
        _holdTimer = null;
        if (!mounted) return;
        final queued = _queuedLabel;
        _queuedLabel = null;
        final resolved = queued ?? _summaryLabel();
        setState(() {
          _heldLabel = resolved;
          _heldUntil = _isBusy && _isToolLabel(resolved)
              ? DateTime.now().add(_minToolDisplay)
              : null;
        });
      });
      return;
    }
    _holdTimer?.cancel();
    _holdTimer = null;
    _heldLabel = next;
    _heldUntil = _isToolLabel(next) ? now.add(_minToolDisplay) : null;
    _queuedLabel = null;
  }

  String _summaryLabel() {
    final task = widget.task;
    final steps = task.steps.values.toList(growable: false);
    final running = steps.where((s) => s.state == AiToolStepState.running);
    final failed = steps.where((s) => s.state == AiToolStepState.failed).length;
    final hasReasoning = task.trace.any(
      (e) => e is AiTraceReasoning && e.text.isNotEmpty,
    );
    final busy =
        widget.active &&
        task.pending == null &&
        (running.isNotEmpty || !widget.hasAnswer);
    if (busy) {
      if (running.isNotEmpty) return '正在${running.first.title}…';
      if (hasReasoning) return '思考中…';
      if (steps.isNotEmpty) return '正在整理结果…';
      return '正在处理…';
    }
    final parts = <String>[];
    if (hasReasoning) parts.add('已思考');
    if (steps.length == 1) {
      final only = steps.single;
      parts.add(
        only.state == AiToolStepState.failed ? '未完成：${only.title}' : only.title,
      );
    } else if (steps.length > 1) {
      parts.add(
        failed > 0
            ? '已调用 ${steps.length} 个工具（$failed 项失败）'
            : '已调用 ${steps.length} 个工具',
      );
    }
    final secs = (widget.elapsed.inMilliseconds / 1000).toStringAsFixed(1);
    if (!widget.active && (parts.isNotEmpty || task.usage != null)) {
      if (parts.isEmpty) {
        parts.add('本轮详情');
      }
      parts.add('${secs}s');
    }
    return parts.isEmpty ? '执行过程' : parts.join(' · ');
  }

  @override
  Widget build(BuildContext context) {
    final task = widget.task;
    final steps = task.steps.values;
    final running = steps.where((s) => s.state == AiToolStepState.running);
    final failed = steps.where((s) => s.state == AiToolStepState.failed).length;
    final busy =
        widget.active &&
        task.pending == null &&
        (running.isNotEmpty || !widget.hasAnswer);
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final muted = colors.onSurfaceVariant;
    const duration = Duration(milliseconds: 180);

    final Widget leading = busy
        ? SizedBox.square(
            dimension: 13,
            child: CircularProgressIndicator(
              strokeWidth: 1.8,
              color: colors.primary,
            ),
          )
        : Icon(
            failed > 0
                ? Icons.error_outline
                : task.trace.any((e) => e is AiTraceReasoning)
                ? Icons.auto_awesome_outlined
                : Icons.check_rounded,
            size: 15,
            color: failed > 0 ? colors.error : muted,
          );

    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Material(
        color: colors.surfaceContainerLow.withValues(alpha: .72),
        borderRadius: BorderRadius.circular(12),
        clipBehavior: Clip.antiAlias,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Semantics(
              expanded: _open,
              button: true,
              child: InkWell(
                onTap: () => setState(() => _open = !_open),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 7,
                  ),
                  child: Row(
                    children: [
                      leading,
                      const SizedBox(width: 7),
                      Expanded(
                        child: AnimatedSwitcher(
                          duration: const Duration(milliseconds: 160),
                          layoutBuilder: (currentChild, previousChildren) =>
                              Stack(
                                alignment: Alignment.centerLeft,
                                children: [...previousChildren, ?currentChild],
                              ),
                          child: Text(
                            _heldLabel ?? _summaryLabel(),
                            key: ValueKey(_heldLabel ?? _summaryLabel()),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: muted,
                            ),
                          ),
                        ),
                      ),
                      AnimatedRotation(
                        turns: _open ? 0.5 : 0,
                        duration: duration,
                        child: Icon(
                          Icons.keyboard_arrow_down,
                          size: 16,
                          color: muted,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            AnimatedSize(
              duration: duration,
              alignment: Alignment.topCenter,
              child: _open
                  ? Padding(
                      padding: const EdgeInsets.fromLTRB(12, 2, 12, 10),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          for (final entry in task.trace)
                            switch (entry) {
                              AiTraceReasoning() when entry.text.isNotEmpty =>
                                _reasoningBlock(context, entry.text.toString()),
                              AiTraceTool() => _toolRow(context, entry),
                              _ => const SizedBox.shrink(),
                            },
                          if (!widget.active && task.usage != null)
                            _usageFooter(context, task.usage!),
                        ],
                      ),
                    )
                  : const SizedBox.shrink(),
            ),
          ],
        ),
      ),
    );
  }

  Widget _reasoningBlock(BuildContext context, String text) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Container(
      margin: const EdgeInsets.symmetric(vertical: 4),
      padding: const EdgeInsets.only(left: 10, top: 2, bottom: 2),
      decoration: BoxDecoration(
        border: Border(
          left: BorderSide(
            color: colors.outlineVariant.withValues(alpha: .75),
            width: 2,
          ),
        ),
      ),
      child: SelectableText(
        text.trim(),
        style: theme.textTheme.bodySmall?.copyWith(
          color: colors.onSurfaceVariant,
          height: 1.45,
        ),
      ),
    );
  }

  Widget _toolRow(BuildContext context, AiTraceTool entry) {
    final step = entry.step;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final (icon, status, color) = switch (step.state) {
      AiToolStepState.running when widget.active => (
        Icons.pending_outlined,
        '执行中',
        colors.primary,
      ),
      AiToolStepState.running => (
        Icons.stop_circle_outlined,
        '已中断',
        colors.onSurfaceVariant,
      ),
      AiToolStepState.done => (
        Icons.check_circle_outline,
        '已完成',
        colors.primary,
      ),
      AiToolStepState.failed => (Icons.error_outline, '失败', colors.error),
    };
    final details = [
      step.summary,
      step.detail,
    ].nonNulls.where((text) => text.isNotEmpty).join(' · ');
    final evidenceRows = entry.reads.fold<int>(
      0,
      (sum, card) => sum + card.rows.length,
    );
    return Padding(
      key: ValueKey(step.stepId),
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 1),
            child: Icon(icon, color: color, size: 15, semanticLabel: status),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  step.title,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: colors.onSurface,
                    fontWeight: FontWeight.w500,
                  ),
                ),
                if (details.isNotEmpty) ...[
                  const SizedBox(height: 1),
                  Text(
                    details,
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: colors.onSurfaceVariant,
                    ),
                  ),
                ],
                if (entry.reads.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: InkWell(
                      borderRadius: BorderRadius.circular(8),
                      onTap: () => showReadCardsSheet(
                        context,
                        entry.reads,
                        openOriginal: widget.openOriginal,
                        onRecording: widget.onRecording,
                      ),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 2,
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              Icons.article_outlined,
                              size: 13,
                              color: colors.primary,
                            ),
                            const SizedBox(width: 4),
                            Text(
                              evidenceRows > 0
                                  ? '查看查到的 $evidenceRows 条资料'
                                  : '查看查询明细',
                              style: theme.textTheme.labelSmall?.copyWith(
                                color: colors.primary,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _usageFooter(BuildContext context, AiTaskUsage usage) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final parts = [
      widget.model,
      '模型请求 ${usage.requests} 次',
      '工具调用 ${usage.tools} 次',
      if (usage.inputTokens case final count?) '输入 $count Token',
      if (usage.outputTokens case final count?) '输出 $count Token',
      '${(widget.elapsed.inMilliseconds / 1000).toStringAsFixed(1)} 秒',
    ];
    return Padding(
      padding: const EdgeInsets.only(top: 6),
      child: Text(
        parts.join(' · '),
        style: theme.textTheme.labelSmall?.copyWith(
          color: colors.onSurfaceVariant.withValues(alpha: .8),
        ),
      ),
    );
  }
}
