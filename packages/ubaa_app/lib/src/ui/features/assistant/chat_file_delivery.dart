import 'dart:async';

import 'package:flutter/material.dart';
import 'package:ubaa_app/domain.dart';

import '../../shared/feedback.dart' show UbaaFeedback, UbaaFeedbackKind;
import '../bhpan/format.dart' show bhpanBytes;
import 'chat_files.dart' show aiFileIcon, aiFileSizeLabel;

final _unsafeNamePattern = RegExp(r'[\\/\r\n]');

/// 对话流中的非阻塞文件交付卡：宿主异步执行保存/预览与进度取消，不阻塞 AI 对话。
class ChatFileDeliveryCard extends StatefulWidget {
  const ChatFileDeliveryCard({
    required this.card,
    this.pickDownload,
    this.previewFile,
    super.key,
  });

  final AiFileDeliveryCard card;
  final AiFileDownloadPicker? pickDownload;
  final AiFileDownloadPicker? previewFile;

  @override
  State<ChatFileDeliveryCard> createState() => _ChatFileDeliveryCardState();
}

class _ChatFileDeliveryCardState extends State<ChatFileDeliveryCard> {
  late Set<String> _selected;
  BhpanTransferTask? _transfer;
  Timer? _pollTimer;
  BhpanTransferProgress? _progress;
  String? _activeLabel;
  String? _statusMessage;
  bool _statusError = false;
  bool _busy = false;
  int _runId = 0;

  @override
  void initState() {
    super.initState();
    _selected = {for (final item in widget.card.items) item.deliveryId};
  }

  @override
  void dispose() {
    _runId++;
    _pollTimer?.cancel();
    _transfer?.cancel();
    _transfer?.dispose();
    super.dispose();
  }

  bool _current(int runId) => mounted && _runId == runId;

  String _suggestedName(AiFileDeliveryItem item) {
    final cleaned = item.name.replaceAll(_unsafeNamePattern, '_').trim();
    final base = cleaned.isEmpty ? '下载文件' : cleaned;
    return item.isFolder && !base.toLowerCase().endsWith('.zip')
        ? '$base.zip'
        : base;
  }

  void _startPolling(BhpanTransferTask task, int runId, String label) {
    _transfer = task;
    _activeLabel = label;
    _progress = const BhpanTransferProgress(
      phase: BhpanTransferPhase.downloading,
      bytes: 0,
      total: 0,
    );
    _pollTimer?.cancel();
    _pollTimer = Timer.periodic(const Duration(milliseconds: 150), (_) async {
      try {
        final next = await task.progress();
        if (_current(runId) && identical(_transfer, task)) {
          setState(() => _progress = next);
        }
      } on Object {
        // 进度轮询失败不影响主下载结果处理。
      }
    });
  }

  void _stopPolling(BhpanTransferTask? task) {
    if (!identical(_transfer, task)) return;
    _pollTimer?.cancel();
    _pollTimer = null;
    _transfer = null;
  }

  void _cancelActive() {
    _transfer?.cancel();
  }

  Future<void> _downloadSingle(
    AiFileDeliveryItem item, {
    bool preview = false,
  }) async {
    final picker = preview ? widget.previewFile : widget.pickDownload;
    if (picker == null || _busy) return;
    final runId = ++_runId;
    final suggested = _suggestedName(item);
    BhpanDownloadDestination? destination;
    BhpanTransferTask? task;
    setState(() {
      _busy = true;
      _statusMessage = null;
      _statusError = false;
      _activeLabel = preview ? '正在打开 $suggested' : '正在保存 $suggested';
      _progress = null;
    });
    try {
      destination = await picker(suggested, () => _current(runId));
      if (destination == null || !_current(runId)) return;
      task = widget.card.createTransfer();
      if (_current(runId)) {
        setState(() {
          _startPolling(
            task!,
            runId,
            preview ? '正在打开 $suggested' : '正在保存 $suggested',
          );
        });
      }
      final receipt = await widget.card.download(
        item.deliveryId,
        destination.path,
        overwrite: destination.overwrite,
        transfer: task,
      );
      if (!_current(runId)) return;
      await destination.deliver(() => _current(runId));
      if (!_current(runId)) return;
      final sizeLabel = bhpanBytes(receipt.bytes);
      final doneText = preview
          ? '已打开 $suggested'
          : '已保存 $suggested（$sizeLabel）';
      setState(() {
        _statusMessage = doneText;
        _statusError = false;
      });
      if (!preview && mounted) {
        UbaaFeedback.show(context, doneText, kind: UbaaFeedbackKind.success);
      }
    } on Object catch (error) {
      if (!_current(runId)) return;
      final message = _errorMessage(error);
      setState(() {
        _statusMessage = message;
        _statusError = true;
      });
      if (mounted) {
        UbaaFeedback.show(context, message, kind: UbaaFeedbackKind.error);
      }
    } finally {
      task?.cancel();
      _stopPolling(task);
      task?.dispose();
      try {
        await destination?.discard();
      } on Object {
        // 清理暂存目录失败不覆盖主状态。
      }
      if (_current(runId)) {
        setState(() {
          _busy = false;
          _activeLabel = null;
          _progress = null;
        });
      }
    }
  }

  Future<void> _downloadSelected() async {
    final picker = widget.pickDownload;
    if (picker == null || _busy) return;
    final chosen = [
      for (final item in widget.card.items)
        if (_selected.contains(item.deliveryId)) item,
    ];
    if (chosen.isEmpty) return;
    if (chosen.length == 1) {
      await _downloadSingle(chosen.single);
      return;
    }

    final allBhpanZip = chosen.every((item) => item.canBatchZip);
    if (allBhpanZip) {
      await _downloadBhpanZip(chosen);
      return;
    }

    final runId = ++_runId;
    var savedCount = 0;
    var totalBytes = 0;
    setState(() {
      _busy = true;
      _statusMessage = null;
      _statusError = false;
    });
    try {
      for (final (index, item) in chosen.indexed) {
        if (!_current(runId)) return;
        final suggested = _suggestedName(item);
        final stepLabel = '正在保存（${index + 1}/${chosen.length}）$suggested';
        BhpanDownloadDestination? destination;
        BhpanTransferTask? task;
        try {
          if (_current(runId)) {
            setState(() {
              _activeLabel = stepLabel;
              _progress = null;
            });
          }
          destination = await picker(suggested, () => _current(runId));
          if (destination == null || !_current(runId)) {
            break;
          }
          task = widget.card.createTransfer();
          if (_current(runId)) {
            setState(() => _startPolling(task!, runId, stepLabel));
          }
          final receipt = await widget.card.download(
            item.deliveryId,
            destination.path,
            overwrite: destination.overwrite,
            transfer: task,
          );
          if (!_current(runId)) return;
          await destination.deliver(() => _current(runId));
          savedCount++;
          totalBytes += receipt.bytes;
        } finally {
          task?.cancel();
          _stopPolling(task);
          task?.dispose();
          try {
            await destination?.discard();
          } on Object {
            // 忽略临时清理错误。
          }
        }
      }
      if (!_current(runId)) return;
      if (savedCount > 0) {
        final summary =
            '已保存 $savedCount/${chosen.length} 个文件（${bhpanBytes(totalBytes)}）';
        setState(() {
          _statusMessage = summary;
          _statusError = false;
        });
        if (mounted) {
          UbaaFeedback.show(context, summary, kind: UbaaFeedbackKind.success);
        }
      }
    } on Object catch (error) {
      if (!_current(runId)) return;
      final message = savedCount > 0
          ? '已保存 $savedCount 项，后续失败：${_errorMessage(error)}'
          : _errorMessage(error);
      setState(() {
        _statusMessage = message;
        _statusError = true;
      });
      if (mounted) {
        UbaaFeedback.show(context, message, kind: UbaaFeedbackKind.error);
      }
    } finally {
      if (_current(runId)) {
        setState(() {
          _busy = false;
          _activeLabel = null;
          _progress = null;
        });
      }
    }
  }

  Future<void> _downloadBhpanZip(List<AiFileDeliveryItem> chosen) async {
    final picker = widget.pickDownload;
    if (picker == null) return;
    final runId = ++_runId;
    const zipName = '云盘下载.zip';
    BhpanDownloadDestination? destination;
    BhpanTransferTask? task;
    setState(() {
      _busy = true;
      _statusMessage = null;
      _statusError = false;
      _activeLabel = '正在打包保存 ${chosen.length} 项…';
      _progress = null;
    });
    try {
      destination = await picker(zipName, () => _current(runId));
      if (destination == null || !_current(runId)) return;
      task = widget.card.createTransfer();
      if (_current(runId)) {
        setState(
          () => _startPolling(task!, runId, '正在打包下载 ${chosen.length} 项'),
        );
      }
      final receipt = await widget.card.downloadBhpanZip(
        [for (final item in chosen) item.deliveryId],
        zipName,
        destination.path,
        overwrite: destination.overwrite,
        transfer: task,
      );
      if (!_current(runId)) return;
      await destination.deliver(() => _current(runId));
      if (!_current(runId)) return;
      final summary =
          '已打包保存 ${chosen.length} 项为 $zipName（${bhpanBytes(receipt.bytes)}）';
      setState(() {
        _statusMessage = summary;
        _statusError = false;
      });
      if (mounted) {
        UbaaFeedback.show(context, summary, kind: UbaaFeedbackKind.success);
      }
    } on Object catch (error) {
      if (!_current(runId)) return;
      final message = _errorMessage(error);
      setState(() {
        _statusMessage = message;
        _statusError = true;
      });
      if (mounted) {
        UbaaFeedback.show(context, message, kind: UbaaFeedbackKind.error);
      }
    } finally {
      task?.cancel();
      _stopPolling(task);
      task?.dispose();
      try {
        await destination?.discard();
      } on Object {
        // 忽略清理异常。
      }
      if (_current(runId)) {
        setState(() {
          _busy = false;
          _activeLabel = null;
          _progress = null;
        });
      }
    }
  }

  String _errorMessage(Object error) {
    if (error is UiError) return error.message;
    if (error is AiException) return error.message;
    return '下载失败，请稍后重试';
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final items = widget.card.items;
    if (items.isEmpty) return const SizedBox.shrink();
    final multi = items.length > 1;
    final canSave = widget.pickDownload != null;
    final canPreview = widget.previewFile != null;
    final selectedItems = [
      for (final item in items)
        if (_selected.contains(item.deliveryId)) item,
    ];
    final batchZip =
        selectedItems.length >= 2 &&
        selectedItems.every((item) => item.canBatchZip);

    return Card(
      elevation: 0,
      margin: const EdgeInsets.only(bottom: 10),
      color: colors.surfaceContainerLow,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(color: colors.outlineVariant.withValues(alpha: .55)),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Icon(
                  Icons.download_for_offline_outlined,
                  size: 18,
                  color: colors.primary,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    multi ? '可下载文件（${items.length} 项）' : '可下载文件',
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            for (final (index, item) in items.indexed) ...[
              if (index > 0)
                Divider(
                  height: 12,
                  thickness: .6,
                  color: colors.outlineVariant.withValues(alpha: .45),
                ),
              _itemRow(
                context,
                item,
                multi: multi,
                canSave: canSave,
                canPreview: canPreview,
              ),
            ],
            if (_busy && _activeLabel != null) ...[
              const SizedBox(height: 10),
              _progressBar(context),
            ],
            if (_statusMessage case final message?) ...[
              const SizedBox(height: 8),
              Row(
                children: [
                  Icon(
                    _statusError
                        ? Icons.error_outline_rounded
                        : Icons.check_circle_outline_rounded,
                    size: 16,
                    color: _statusError ? colors.error : colors.primary,
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      message,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: _statusError
                            ? colors.error
                            : colors.onSurfaceVariant,
                      ),
                    ),
                  ),
                ],
              ),
            ],
            if (!multi) ...[
              const SizedBox(height: 10),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  FilledButton.tonalIcon(
                    onPressed: canSave && !_busy
                        ? () => _downloadSingle(items.single)
                        : null,
                    icon: const Icon(Icons.download_rounded, size: 18),
                    label: Text(items.single.isFolder ? '打包保存' : '保存文件'),
                  ),
                  if (canPreview && !items.single.isFolder)
                    OutlinedButton.icon(
                      onPressed: !_busy
                          ? () => _downloadSingle(items.single, preview: true)
                          : null,
                      icon: const Icon(Icons.visibility_outlined, size: 18),
                      label: const Text('预览'),
                    ),
                ],
              ),
            ] else ...[
              const SizedBox(height: 10),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  FilledButton.tonalIcon(
                    onPressed: canSave && !_busy && selectedItems.isNotEmpty
                        ? _downloadSelected
                        : null,
                    icon: const Icon(Icons.download_rounded, size: 18),
                    label: Text(
                      batchZip
                          ? '打包保存所选（${selectedItems.length}）'
                          : '保存所选（${selectedItems.length}）',
                    ),
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _itemRow(
    BuildContext context,
    AiFileDeliveryItem item, {
    required bool multi,
    required bool canSave,
    required bool canPreview,
  }) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final size = aiFileSizeLabel(item.sizeBytes, item.sizeText);
    final meta = [item.sourceLabel, ?size].join(' · ');
    final checked = _selected.contains(item.deliveryId);
    return Row(
      children: [
        if (multi)
          Checkbox(
            visualDensity: VisualDensity.compact,
            value: checked,
            onChanged: _busy
                ? null
                : (value) => setState(() {
                    if (value == true) {
                      _selected.add(item.deliveryId);
                    } else {
                      _selected.remove(item.deliveryId);
                    }
                  }),
          ),
        Icon(
          aiFileIcon(item.name, isFolder: item.isFolder),
          size: 20,
          color: colors.primary,
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                item.name,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodyMedium?.copyWith(
                  fontWeight: FontWeight.w500,
                ),
              ),
              Text(
                meta,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: colors.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
        if (multi && canPreview && !item.isFolder)
          IconButton(
            tooltip: '预览 ${item.name}',
            visualDensity: VisualDensity.compact,
            onPressed: _busy
                ? null
                : () => _downloadSingle(item, preview: true),
            icon: const Icon(Icons.visibility_outlined, size: 18),
          ),
        if (multi && canSave)
          IconButton(
            tooltip: '保存 ${item.name}',
            visualDensity: VisualDensity.compact,
            onPressed: _busy ? null : () => _downloadSingle(item),
            icon: const Icon(Icons.download_outlined, size: 18),
          ),
      ],
    );
  }

  Widget _progressBar(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final progress = _progress;
    final ratio = progress != null && progress.total > 0
        ? (progress.bytes / progress.total).clamp(0.0, 1.0)
        : null;
    final bytesText = progress != null && progress.bytes > 0
        ? (progress.total > 0
              ? '${bhpanBytes(progress.bytes)} / ${bhpanBytes(progress.total)}'
              : bhpanBytes(progress.bytes))
        : null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                bytesText == null
                    ? _activeLabel!
                    : '$_activeLabel · $bytesText',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.labelSmall?.copyWith(
                  color: colors.onSurfaceVariant,
                ),
              ),
            ),
            if (_transfer != null)
              TextButton(
                style: TextButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                ),
                onPressed: _cancelActive,
                child: const Text('取消'),
              ),
          ],
        ),
        const SizedBox(height: 4),
        ClipRRect(
          borderRadius: BorderRadius.circular(4),
          child: LinearProgressIndicator(value: ratio, minHeight: 4),
        ),
      ],
    );
  }
}
