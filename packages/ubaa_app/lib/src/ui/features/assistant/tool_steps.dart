import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:ubaa_app/domain.dart';

import 'chat_message.dart';
import 'chat_task.dart' show showReadCardsSheet;

class _MeasureHeight extends SingleChildRenderObjectWidget {
  const _MeasureHeight({required this.onHeight, required super.child});

  final ValueChanged<double> onHeight;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderMeasureHeight(onHeight);

  @override
  void updateRenderObject(
    BuildContext context,
    covariant _RenderMeasureHeight renderObject,
  ) {
    renderObject.onHeight = onHeight;
  }
}

class _RenderMeasureHeight extends RenderProxyBox {
  _RenderMeasureHeight(this.onHeight);

  ValueChanged<double> onHeight;

  @override
  void performLayout() {
    super.performLayout();
    final height = child?.size.height ?? 0;
    onHeight(height);
  }
}

/// 在 `reverse: true` 列表中展开/收起时锚定头部位置，避免标题栏向上跳动或飞出视口。
class _AnchoredCollapse extends StatefulWidget {
  const _AnchoredCollapse({
    required this.open,
    required this.headerKey,
    required this.child,
    this.duration = const Duration(milliseconds: 220),
  });

  final bool open;
  final GlobalKey headerKey;
  final Widget child;
  final Duration duration;

  @override
  State<_AnchoredCollapse> createState() => _AnchoredCollapseState();
}

class _AnchoredCollapseState extends State<_AnchoredCollapse>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  late final CurvedAnimation _curve;

  double _bodyHeight = 0;
  double _lastVisibleHeight = 0;
  double _spaceBelow = double.infinity;
  double _headroomAbove = 0;
  bool _anchorCollapseToHeader = true;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: widget.duration,
      value: widget.open ? 1 : 0,
    );
    _curve = CurvedAnimation(
      parent: _controller,
      curve: Curves.easeOutCubic,
      reverseCurve: Curves.easeInCubic,
    );
    _controller
      ..addListener(_onTick)
      ..addStatusListener(_onStatus);
  }

  @override
  void didUpdateWidget(_AnchoredCollapse oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.open != oldWidget.open) {
      _captureAnchorMetrics(opening: widget.open);
      if (widget.open) {
        _controller.forward();
      } else {
        _controller.reverse();
      }
    }
  }

  @override
  void dispose() {
    _controller
      ..removeListener(_onTick)
      ..removeStatusListener(_onStatus)
      ..dispose();
    _curve.dispose();
    super.dispose();
  }

  void _captureAnchorMetrics({required bool opening}) {
    _spaceBelow = double.infinity;
    _headroomAbove = 0;
    _anchorCollapseToHeader = true;

    final scrollable = Scrollable.maybeOf(context);
    if (scrollable == null || scrollable.axisDirection != AxisDirection.up) {
      return;
    }
    final viewportObj = scrollable.context.findRenderObject();
    final headerObj = widget.headerKey.currentContext?.findRenderObject();
    if (viewportObj is! RenderBox ||
        headerObj is! RenderBox ||
        !viewportObj.hasSize ||
        !headerObj.hasSize) {
      return;
    }
    final headerTop = headerObj
        .localToGlobal(Offset.zero, ancestor: viewportObj)
        .dy;
    final headerBottom = headerTop + headerObj.size.height;
    final viewportHeight = viewportObj.size.height;

    if (opening) {
      _spaceBelow = (viewportHeight - headerBottom - 20).clamp(
        0.0,
        viewportHeight,
      );
      _headroomAbove = (headerTop - 12).clamp(0.0, viewportHeight);
    } else {
      // 用户已向下滚过长内容（标题栏滑出视口上方）并从底部点击收起时，
      // 不再强行锁死在视口外，让收起过程把标题栏自然拉回视口内。
      _anchorCollapseToHeader = headerTop >= -8;
    }
  }

  double _desiredExpandShift(double expandedHeight) => math.max(
    math.min(expandedHeight, _spaceBelow),
    math.max(0.0, expandedHeight - _headroomAbove),
  );

  void _onHeightMeasured(double height) {
    _bodyHeight = height;
    if (_controller.isCompleted) {
      _lastVisibleHeight = height;
    } else if (_controller.isDismissed) {
      _lastVisibleHeight = 0;
    }
  }

  void _onTick() {
    if (!mounted || _bodyHeight <= 0) return;
    final prevHeight = _lastVisibleHeight;
    final nextHeight = _curve.value * _bodyHeight;
    final deltaHeight = nextHeight - prevHeight;
    _lastVisibleHeight = nextHeight;
    if (deltaHeight.abs() < 0.01) return;

    final scrollable = Scrollable.maybeOf(context);
    if (scrollable == null || scrollable.axisDirection != AxisDirection.up) {
      return;
    }
    final position = scrollable.position;
    if (!position.hasPixels || !position.hasContentDimensions) return;
    final oldMax = position.maxScrollExtent;
    if (oldMax <= 0) return;

    final double shift;
    if (deltaHeight > 0) {
      shift = _desiredExpandShift(nextHeight) - _desiredExpandShift(prevHeight);
    } else {
      if (!_anchorCollapseToHeader) return;
      shift = deltaHeight;
    }
    if (shift.abs() < 0.01) return;

    final estimatedMax = math.max(0.0, oldMax + deltaHeight);
    final target = (position.pixels + shift).clamp(
      position.minScrollExtent,
      estimatedMax,
    );
    if ((target - position.pixels).abs() >= 0.01) {
      position.correctPixels(target);
    }
  }

  void _onStatus(AnimationStatus status) {
    if (!mounted) return;
    if (status == AnimationStatus.dismissed) {
      _lastVisibleHeight = 0;
      setState(() {});
    } else if (status == AnimationStatus.completed) {
      _lastVisibleHeight = _bodyHeight;
    }
    if (status == AnimationStatus.completed ||
        status == AnimationStatus.dismissed) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        final scrollable = Scrollable.maybeOf(context);
        if (scrollable == null ||
            scrollable.axisDirection != AxisDirection.up) {
          return;
        }
        final position = scrollable.position;
        if (!position.hasPixels ||
            !position.hasContentDimensions ||
            position.isScrollingNotifier.value) {
          return;
        }
        final clamped = position.pixels.clamp(
          position.minScrollExtent,
          position.maxScrollExtent,
        );
        position.jumpTo(clamped);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.open && _controller.isDismissed) {
      return const SizedBox.shrink();
    }
    return AnimatedBuilder(
      animation: _curve,
      child: _MeasureHeight(onHeight: _onHeightMeasured, child: widget.child),
      builder: (context, child) => ClipRect(
        child: Align(
          alignment: Alignment.topCenter,
          heightFactor: _curve.value.clamp(0.0, 1.0),
          child: child,
        ),
      ),
    );
  }
}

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
  final _headerKey = GlobalKey();
  bool _open = false;
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final muted = theme.colorScheme.onSurfaceVariant;
    const duration = Duration(milliseconds: 220);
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
                  key: _headerKey,
                  onTap: () => setState(() => _open = !_open),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 10,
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
              _AnchoredCollapse(
                open: _open,
                headerKey: _headerKey,
                duration: duration,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
                  child: widget.content,
                ),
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

  final _headerKey = GlobalKey();
  bool _open = false;
  String? _heldLabel;
  DateTime? _heldUntil;
  String? _queuedLabel;
  Timer? _holdTimer;

  @override
  void initState() {
    super.initState();
    _open = widget.task.traceOpen;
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
    if (!identical(oldWidget.task, widget.task)) {
      _open = widget.task.traceOpen;
    } else if (oldWidget.active && !widget.active) {
      // 整轮结束时自动收起执行过程，把屏幕留给最终正文与回执卡；
      // 不在正文刚流式输出时中途抢合，结束后手动展开则保持展开态。
      _open = false;
      widget.task.traceOpen = false;
    }
    _syncLabel();
  }

  void _setOpen(bool value) {
    if (_open == value) return;
    setState(() {
      _open = value;
      widget.task.traceOpen = value;
    });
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
    const duration = Duration(milliseconds: 220);
    final hasReasoning = task.trace.any(
      (e) => e is AiTraceReasoning && e.text.isNotEmpty,
    );
    final showBottomCollapse = hasReasoning || steps.length >= 3;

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
                key: _headerKey,
                onTap: () => _setOpen(!_open),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 10,
                  ),
                  child: Row(
                    children: [
                      leading,
                      const SizedBox(width: 8),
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
                          size: 18,
                          color: muted,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            _AnchoredCollapse(
              open: _open,
              headerKey: _headerKey,
              duration: duration,
              child: Padding(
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
                    if (showBottomCollapse)
                      Align(
                        alignment: Alignment.centerRight,
                        child: Padding(
                          padding: const EdgeInsets.only(top: 6),
                          child: InkWell(
                            borderRadius: BorderRadius.circular(8),
                            onTap: () => _setOpen(false),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 8,
                                vertical: 4,
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(
                                    Icons.keyboard_arrow_up,
                                    size: 16,
                                    color: muted,
                                  ),
                                  const SizedBox(width: 2),
                                  Text(
                                    '收起',
                                    style: theme.textTheme.labelSmall?.copyWith(
                                      color: muted,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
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
