import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:ubaa_app/domain.dart';

import '../../common/state_panel.dart';
import '../../shared/dialogs/scope_boundary.dart';
import '../../shared/feedback.dart';
import '../../shared/loading.dart';
import '../../shared/refresh.dart';
import '../../shared/when.dart' show uiCampusDateTime;
import '../../theme.dart';

/// 文件历史版本列表页：支持下载任意历史版本或确认后回滚到该版本。
class BhpanRevisionsPage extends StatefulWidget {
  const BhpanRevisionsPage({
    super.key,
    required this.service,
    required this.item,
    required this.scope,
    this.pickDownload,
    this.writable = true,
    this.onChanged,
  });

  final BhpanService service;
  final BhpanItem item;
  final ValueListenable<int> scope;
  final Future<BhpanDownloadDestination?> Function(
    String name,
    bool Function() isCurrent,
  )?
  pickDownload;
  final bool writable;
  final VoidCallback? onChanged;

  @override
  State<BhpanRevisionsPage> createState() => _BhpanRevisionsPageState();
}

class _BhpanRevisionsPageState extends State<BhpanRevisionsPage> {
  List<BhpanFileRevision>? _revisions;
  Object? _error;
  bool _loading = false;
  bool _working = false;
  int _generation = 0;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  @override
  void dispose() {
    _generation++;
    super.dispose();
  }

  bool _current(int generation) => mounted && generation == _generation;

  Future<void> _load() async {
    final generation = ++_generation;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final list = await widget.service.fileRevisions(widget.item.handle);
      if (_current(generation)) {
        setState(() => _revisions = list);
      }
    } on Object catch (error) {
      if (_current(generation)) setState(() => _error = error);
    } finally {
      if (_current(generation)) setState(() => _loading = false);
    }
  }

  String _revLabel(String rev) =>
      rev.length > 10 ? '${rev.substring(0, 10)}…' : rev;

  String _revFilePrefix(String rev) =>
      rev.length > 8 ? rev.substring(0, 8) : rev;

  DateTime? _revTime(int modifiedAt) => modifiedAt <= 0
      ? null
      : DateTime.fromMicrosecondsSinceEpoch(modifiedAt, isUtc: true);

  Future<void> _download(BhpanFileRevision rev) async {
    final pick = widget.pickDownload;
    if (pick == null || _working) return;
    final generation = _generation;
    setState(() => _working = true);
    BhpanDownloadDestination? dest;
    BhpanTransferTask? transfer;
    try {
      final suggested = sanitizeFileName(
        '${_revFilePrefix(rev.rev)}_${rev.name.isEmpty ? widget.item.name : rev.name}',
        fallback: widget.item.name,
      );
      dest = await pick(suggested, () => _current(generation));
      if (dest == null || !_current(generation)) return;
      transfer = widget.service.createTransfer();
      final receipt = await widget.service.downloadRevision(
        fileHandle: widget.item.handle,
        rev: rev.rev,
        destPath: dest.path,
        overwrite: dest.overwrite,
        transfer: transfer,
      );
      if (!_current(generation)) return;
      await dest.deliver(() => _current(generation));
      if (_current(generation)) {
        UbaaFeedback.show(
          context,
          '已下载版本 ${_revLabel(rev.rev)}（${formatByteSize(receipt.bytes)}）',
          kind: UbaaFeedbackKind.success,
        );
      }
    } on Object catch (error) {
      if (_current(generation)) {
        UbaaFeedback.show(
          context,
          error is UiError ? error.message : '下载历史版本失败，请重试',
          error: error is UiError ? error : null,
          kind: UbaaFeedbackKind.error,
        );
      }
    } finally {
      transfer?.cancel();
      transfer?.dispose();
      try {
        await dest?.discard();
      } on Object {}
      if (mounted) setState(() => _working = false);
    }
  }

  Future<void> _restore(BhpanFileRevision rev) async {
    if (!widget.writable || _working) return;
    final confirmed =
        await showDialog<bool>(
          context: context,
          builder: (context) => UiScopeBoundary(
            generation: widget.scope,
            child: AlertDialog(
              title: const Text('恢复到此版本？'),
              content: Text(
                '将把「${widget.item.name}」恢复为版本 ${_revLabel(rev.rev)}（${formatByteSize(rev.size)}）。云盘会保留现有历史记录。',
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(context, false),
                  child: const Text('取消'),
                ),
                FilledButton(
                  key: const ValueKey('bhpan-revision-restore-confirm'),
                  onPressed: () => Navigator.pop(context, true),
                  child: const Text('确认恢复'),
                ),
              ],
            ),
          ),
        ) ==
        true;
    if (!confirmed || !mounted) return;
    final generation = _generation;
    setState(() => _working = true);
    try {
      await widget.service.restoreRevision(widget.item.handle, rev.rev);
      widget.onChanged?.call();
      if (_current(generation)) {
        UbaaFeedback.show(
          context,
          '已恢复到版本 ${_revLabel(rev.rev)}',
          kind: UbaaFeedbackKind.success,
        );
        await _load();
      }
    } on Object catch (error) {
      if (_current(generation)) {
        UbaaFeedback.show(
          context,
          error is UiError ? error.message : '恢复版本失败，请重试',
          error: error is UiError ? error : null,
          kind: UbaaFeedbackKind.error,
        );
      }
    } finally {
      if (mounted) setState(() => _working = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final revisions = _revisions;

    Widget content;
    if (_error case final error?) {
      content = PullToRefresh(
        onRefresh: _load,
        child: RefreshViewport(
          child: UiStatePanel(
            icon: Icons.cloud_off_outlined,
            title: '历史版本读取失败',
            detail: error is UiError ? error.message : '请检查网络后重试',
            error: error is UiError ? error : null,
            action: '重试',
            onAction: _loading ? null : _load,
          ),
        ),
      );
    } else if (revisions == null) {
      content = const LoadingPlaceholder();
    } else if (revisions.isEmpty) {
      content = PullToRefresh(
        onRefresh: _load,
        child: const RefreshViewport(
          child: UiStatePanel(icon: Icons.history, title: '暂无历史版本记录'),
        ),
      );
    } else {
      content = PullToRefresh(
        onRefresh: _load,
        child: ListView.separated(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 20),
          itemCount: revisions.length,
          separatorBuilder: (_, _) => const SizedBox(height: 8),
          itemBuilder: (context, index) {
            final rev = revisions[index];
            final current = index == 0;
            final time = _revTime(rev.modifiedAt);
            final subtitle = [
              formatByteSize(rev.size),
              if (time != null) uiCampusDateTime(time),
              if (rev.editor.trim().isNotEmpty) rev.editor.trim(),
            ].join(' · ');
            return Card(
              key: ValueKey('bhpan-revision-${rev.rev}'),
              margin: EdgeInsets.zero,
              color: current
                  ? Color.alphaBlend(
                      colors.primary.withValues(alpha: .06),
                      colors.surfaceContainerLow,
                    )
                  : colors.surfaceContainerLow,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(14, 12, 10, 10),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        Icon(
                          current ? Icons.check_circle_outline : Icons.history,
                          size: 20,
                          color: current
                              ? colors.primary
                              : colors.onSurfaceVariant,
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                current
                                    ? '当前版本 · ${_revLabel(rev.rev)}'
                                    : '版本 ${_revLabel(rev.rev)}',
                                style: theme.textTheme.titleSmall?.copyWith(
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                subtitle,
                                style: theme.textTheme.bodySmall?.copyWith(
                                  color: colors.onSurfaceVariant,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 8,
                      runSpacing: 4,
                      children: [
                        if (widget.pickDownload != null)
                          TextButton.icon(
                            key: ValueKey('bhpan-revision-download-${rev.rev}'),
                            onPressed: _working ? null : () => _download(rev),
                            icon: const Icon(Icons.download_outlined, size: 18),
                            label: const Text('下载此版本'),
                          ),
                        if (!current && widget.writable)
                          FilledButton.tonalIcon(
                            key: ValueKey('bhpan-revision-restore-${rev.rev}'),
                            onPressed: _working ? null : () => _restore(rev),
                            style: FilledButton.styleFrom(
                              minimumSize: const Size(0, 34),
                              padding: const EdgeInsets.symmetric(
                                horizontal: 12,
                              ),
                            ),
                            icon: const Icon(Icons.restore, size: 18),
                            label: const Text('恢复到此版本'),
                          ),
                      ],
                    ),
                  ],
                ),
              ),
            );
          },
        ),
      );
    }

    return Scaffold(
      appBar: AppBar(
        toolbarHeight: UbaaTheme.appBarHeight(
          MediaQuery.sizeOf(context).width >= 600,
        ),
        titleSpacing: 4,
        title: Text(
          '「${widget.item.name}」历史版本',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
      ),
      body: content,
    );
  }
}
