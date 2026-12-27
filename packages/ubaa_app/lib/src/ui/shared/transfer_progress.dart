import 'dart:async';

import 'package:flutter/material.dart';
import 'package:ubaa_app/domain.dart';

const _finished = {
  BhpanTransferPhase.completed,
  BhpanTransferPhase.cancelled,
  BhpanTransferPhase.failed,
  BhpanTransferPhase.outcomeUnknown,
  BhpanTransferPhase.blocked,
};

bool bhpanTransferActive(BhpanTransferPhase phase) =>
    !_finished.contains(phase);

String bhpanPhaseText(BhpanTransferPhase phase) => switch (phase) {
  BhpanTransferPhase.queued => '准备中',
  BhpanTransferPhase.hashingMini || BhpanTransferPhase.checking => '正在检查能否秒传',
  BhpanTransferPhase.hashingFull => '正在校验文件',
  BhpanTransferPhase.awaitingConfirmation => '等待确认',
  BhpanTransferPhase.submitting => '正在提交',
  BhpanTransferPhase.uploading => '正在上传',
  BhpanTransferPhase.downloading => '正在下载',
  BhpanTransferPhase.finalizing => '正在完成',
  BhpanTransferPhase.completed => '已完成',
  BhpanTransferPhase.cancelled => '已取消',
  BhpanTransferPhase.failed => '没有完成',
  BhpanTransferPhase.outcomeUnknown => '结果未确认，请刷新查看后再决定是否重试',
  BhpanTransferPhase.blocked => '云端没有相同文件，改为普通上传',
};

/// 跨云盘、课程文件与助手交付共用的传输进度轮询与取消生命周期管理。
final class TransferProgressTracker extends ChangeNotifier {
  static const pollInterval = Duration(milliseconds: 150);

  BhpanTransferTask? _task;
  BhpanTransferProgress? _progress;
  String? _label;
  bool _upload = false;
  bool _pollFailed = false;
  bool _cancelled = false;
  bool _disposed = false;
  int _epoch = 0;
  Timer? _pollTimer;
  Timer? _hideTimer;
  void Function(Object error)? _onPollError;
  bool _cancelOnPollError = false;

  BhpanTransferTask? get task => _task;
  BhpanTransferProgress? get progress => _progress;
  String? get label => _label;
  bool get upload => _upload;
  bool get pollFailed => _pollFailed;
  bool get cancelled => _cancelled;

  bool isTracking(BhpanTransferTask? task) =>
      task != null && identical(_task, task);

  /// 开始以 150ms 间隔轮询 [task] 的传输进度。
  void start(
    BhpanTransferTask task, {
    required String label,
    bool upload = false,
    BhpanTransferProgress initial = const BhpanTransferProgress(
      phase: BhpanTransferPhase.queued,
      bytes: 0,
      total: 0,
    ),
    void Function(Object error)? onPollError,
    bool cancelOnPollError = false,
  }) {
    if (_disposed) return;
    ++_epoch;
    _pollTimer?.cancel();
    _hideTimer?.cancel();
    _hideTimer = null;
    _task = task;
    _label = label;
    _upload = upload;
    _progress = initial;
    _pollFailed = false;
    _cancelled = false;
    _onPollError = onPollError;
    _cancelOnPollError = cancelOnPollError;
    notifyListeners();
    _pollTimer = Timer.periodic(pollInterval, (_) => unawaited(poll(task)));
  }

  /// 主动拉取一次当前任务进度（或校验仍是 [expected] 后再更新）。
  Future<void> poll([BhpanTransferTask? expected]) async {
    final target = expected ?? _task;
    if (_disposed || target == null || !identical(_task, target)) return;
    final epoch = _epoch;
    try {
      final next = await target.progress();
      if (_disposed || _epoch != epoch || !identical(_task, target)) return;
      if (_progress != next || _pollFailed) {
        _progress = next;
        _pollFailed = false;
        notifyListeners();
      }
    } on Object catch (error) {
      if (_disposed || _epoch != epoch || !identical(_task, target)) return;
      if (_cancelOnPollError) target.cancel();
      if (!_pollFailed) {
        _pollFailed = true;
        notifyListeners();
      }
      _onPollError?.call(error);
    }
  }

  /// 在任务完成时直接写入终态进度（如文件落盘交付后）。
  void complete(
    BhpanTransferProgress finalProgress, {
    BhpanTransferTask? expected,
  }) {
    if (_disposed) return;
    if (expected != null && !identical(_task, expected)) return;
    ++_epoch;
    _pollTimer?.cancel();
    _pollTimer = null;
    _hideTimer?.cancel();
    _hideTimer = null;
    _progress = finalProgress;
    _pollFailed = false;
    notifyListeners();
  }

  /// 停止指定任务的轮询；若已切换为新任务则不干扰新任务。
  void finish(
    BhpanTransferTask? task, {
    Duration? autoHideAfter,
    bool clear = false,
  }) {
    if (_disposed || !identical(_task, task)) return;
    final epoch = ++_epoch;
    _pollTimer?.cancel();
    _pollTimer = null;
    _task = null;
    _onPollError = null;
    if (clear) {
      _hideTimer?.cancel();
      _hideTimer = null;
      _progress = null;
      _label = null;
      _pollFailed = false;
      _cancelled = false;
      notifyListeners();
      return;
    }
    final phase = _progress?.phase;
    if (autoHideAfter != null &&
        (phase == BhpanTransferPhase.completed ||
            phase == BhpanTransferPhase.cancelled)) {
      _hideTimer?.cancel();
      _hideTimer = Timer(autoHideAfter, () {
        if (!_disposed && _epoch == epoch) {
          _progress = null;
          notifyListeners();
        }
      });
    }
    notifyListeners();
  }

  void cancel() {
    if (_disposed) return;
    _cancelled = true;
    _task?.cancel();
    notifyListeners();
  }

  void dismiss() {
    if (_disposed) return;
    ++_epoch;
    _hideTimer?.cancel();
    _hideTimer = null;
    _progress = null;
    notifyListeners();
  }

  /// 清空当前跟踪状态（如账号切换或页面重载），默认取消在途任务。
  void reset({bool cancelTask = true}) {
    if (_disposed) return;
    ++_epoch;
    if (cancelTask) _task?.cancel();
    _pollTimer?.cancel();
    _pollTimer = null;
    _hideTimer?.cancel();
    _hideTimer = null;
    _task = null;
    _progress = null;
    _label = null;
    _pollFailed = false;
    _cancelled = false;
    _onPollError = null;
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    ++_epoch;
    _task?.cancel();
    _pollTimer?.cancel();
    _hideTimer?.cancel();
    _task = null;
    _onPollError = null;
    super.dispose();
  }
}

/// 列表上方的传输卡片：文件名、阶段、进度；进行中可取消，结束后可关闭。
class BhpanProgressTile extends StatelessWidget {
  const BhpanProgressTile({
    required this.progress,
    this.label,
    this.upload = true,
    this.onCancel,
    this.onClose,
    super.key,
  });
  final BhpanTransferProgress progress;
  final String? label;
  final bool upload;
  final VoidCallback? onCancel, onClose;
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final phase = progress.phase;
    final active = bhpanTransferActive(phase);
    final ratio = progress.total > 0
        ? (progress.bytes / progress.total).clamp(0.0, 1.0)
        : null;
    final moving =
        phase == BhpanTransferPhase.uploading ||
        phase == BhpanTransferPhase.downloading;
    final detail = [
      bhpanPhaseText(phase),
      if (moving && ratio != null) '${(ratio * 100).round()}%',
      if (moving && progress.total > 0)
        '${formatByteSize(progress.bytes)} / ${formatByteSize(progress.total)}',
    ].join(' · ');
    final (icon, tint) = switch (phase) {
      BhpanTransferPhase.completed => (Icons.check_circle, colors.primary),
      BhpanTransferPhase.failed => (Icons.error_outline, colors.error),
      BhpanTransferPhase.outcomeUnknown => (
        Icons.help_outline,
        colors.tertiary,
      ),
      BhpanTransferPhase.cancelled => (Icons.cancel_outlined, colors.outline),
      _ => (
        upload ? Icons.upload_rounded : Icons.download_rounded,
        colors.primary,
      ),
    };
    return Card(
      key: const ValueKey('bhpan-transfer'),
      margin: const EdgeInsets.fromLTRB(16, 4, 16, 8),
      color: colors.surfaceContainerHigh,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 10, 4, 10),
        child: Row(
          children: [
            Container(
              width: 36,
              height: 36,
              decoration: BoxDecoration(
                color: tint.withValues(alpha: .12),
                shape: BoxShape.circle,
              ),
              child: Icon(icon, size: 20, color: tint),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    label ?? (upload ? '上传文件' : '下载文件'),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.titleSmall,
                  ),
                  const SizedBox(height: 2),
                  Text(
                    detail,
                    maxLines: 2,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: colors.onSurfaceVariant,
                    ),
                  ),
                  if (active) ...[
                    const SizedBox(height: 6),
                    ClipRRect(
                      borderRadius: BorderRadius.circular(4),
                      child: LinearProgressIndicator(
                        value: moving ? ratio : null,
                        minHeight: 4,
                      ),
                    ),
                  ],
                ],
              ),
            ),
            IconButton(
              tooltip: active ? '取消任务' : '关闭',
              onPressed: active ? onCancel : onClose,
              icon: const Icon(Icons.close),
            ),
          ],
        ),
      ),
    );
  }
}
