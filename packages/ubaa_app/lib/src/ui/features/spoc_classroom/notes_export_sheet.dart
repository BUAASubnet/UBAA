import 'package:flutter/material.dart';
import 'package:ubaa_app/domain.dart';

import '../../common/error_card.dart' show uiErrorDetailsAction;
import 'classroom_panels.dart' show ClassroomLoad;

/// 打开课堂摘要、章节与逐字稿导出弹窗（窄屏用底部面板，宽屏用居中弹窗）。
Future<ClassroomNotesExportReceipt?> showClassroomNotesExportSheet(
  BuildContext context, {
  required ClassroomNotesMetadata metadata,
  required ClassroomLoad<ClassroomSummary> summaryLoad,
  required ClassroomLoad<ClassroomTranscript> transcriptLoad,
  required ClassroomNotesExporter exportNotes,
}) {
  final wide = MediaQuery.sizeOf(context).width >= 600;
  Widget content() => _ClassroomNotesExportContent(
    metadata: metadata,
    summaryLoad: summaryLoad,
    transcriptLoad: transcriptLoad,
    exportNotes: exportNotes,
    dialog: wide,
  );
  if (wide) {
    return showDialog<ClassroomNotesExportReceipt>(
      context: context,
      builder: (_) => Dialog(
        clipBehavior: Clip.antiAlias,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 460),
          child: content(),
        ),
      ),
    );
  }
  return showModalBottomSheet<ClassroomNotesExportReceipt>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    showDragHandle: true,
    builder: (_) => content(),
  );
}

class _ClassroomNotesExportContent extends StatefulWidget {
  const _ClassroomNotesExportContent({
    required this.metadata,
    required this.summaryLoad,
    required this.transcriptLoad,
    required this.exportNotes,
    required this.dialog,
  });

  final ClassroomNotesMetadata metadata;
  final ClassroomLoad<ClassroomSummary> summaryLoad;
  final ClassroomLoad<ClassroomTranscript> transcriptLoad;
  final ClassroomNotesExporter exportNotes;
  final bool dialog;

  @override
  State<_ClassroomNotesExportContent> createState() =>
      _ClassroomNotesExportContentState();
}

class _ClassroomNotesExportContentState
    extends State<_ClassroomNotesExportContent> {
  var _format = ClassroomNotesFormat.markdown;
  var _includeSummary = true;
  var _includeChapters = true;
  var _includeTranscript = true;
  var _includeTimestamps = true;
  var _exporting = false;
  String? _statusMessage;
  UiError? _statusError;
  var _statusIsError = false;

  @override
  void initState() {
    super.initState();
    // 播放页默认懒加载未打开的页签，打开导出面板时同步预拉取两项资料。
    widget.summaryLoad.ensure();
    widget.transcriptLoad.ensure();
  }

  static bool _hasSummaryData(ClassroomSummary? data) =>
      data != null &&
      ((data.summary?.trim().isNotEmpty ?? false) ||
          data.keywords.isNotEmpty ||
          data.qa.isNotEmpty);

  static bool _hasChaptersData(ClassroomSummary? data) =>
      data != null && data.chapters.isNotEmpty;

  static bool _hasTranscriptData(ClassroomTranscript? data) =>
      data != null && data.segments.any((s) => s.text.trim().isNotEmpty);

  Future<void> _submit(
    ClassroomSummary? summary,
    ClassroomTranscript? transcript,
    ClassroomNotesExportOptions options,
  ) async {
    if (_exporting) return;
    setState(() {
      _exporting = true;
      _statusMessage = null;
      _statusError = null;
      _statusIsError = false;
    });
    try {
      final receipt = await widget.exportNotes(
        metadata: widget.metadata,
        summary: summary,
        transcript: transcript,
        options: options,
        isCurrent: () => mounted,
      );
      if (!mounted) return;
      if (receipt == null) {
        setState(() {
          _statusMessage = '已取消保存';
          _statusError = null;
          _statusIsError = false;
        });
      } else {
        Navigator.of(context).pop(receipt);
      }
    } on UiError catch (error) {
      if (!mounted) return;
      setState(() {
        _statusMessage = error.message;
        _statusError = error;
        _statusIsError = true;
      });
    } on Object {
      if (!mounted) return;
      setState(() {
        _statusMessage = '导出失败，请稍后重试';
        _statusError = null;
        _statusIsError = true;
      });
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([
        widget.summaryLoad.state,
        widget.transcriptLoad.state,
      ]),
      builder: (context, _) {
        final summarySnap = widget.summaryLoad.state.value;
        final transcriptSnap = widget.transcriptLoad.state.value;
        final summary = summarySnap.data;
        final transcript = transcriptSnap.data;

        final summaryLoading =
            summarySnap.connectionState == ConnectionState.waiting ||
            summarySnap.connectionState == ConnectionState.none;
        final transcriptLoading =
            transcriptSnap.connectionState == ConnectionState.waiting ||
            transcriptSnap.connectionState == ConnectionState.none;
        final summaryError = summarySnap.hasError;
        final transcriptError = transcriptSnap.hasError;

        final hasSummary = _hasSummaryData(summary);
        final hasChapters = _hasChaptersData(summary);
        final hasTranscript = _hasTranscriptData(transcript);
        final isSrt = _format == ClassroomNotesFormat.srt;

        final effSummary = !isSrt && _includeSummary && hasSummary;
        final effChapters = !isSrt && _includeChapters && hasChapters;
        final effTranscript = (isSrt || _includeTranscript) && hasTranscript;

        final waitingSelected =
            (!isSrt &&
                (_includeSummary || _includeChapters) &&
                summaryLoading) ||
            ((isSrt || _includeTranscript) && transcriptLoading);
        final canExport =
            !_exporting &&
            !waitingSelected &&
            (effSummary || effChapters || effTranscript);

        final options = ClassroomNotesExportOptions(
          format: _format,
          includeSummary: effSummary,
          includeChapters: effChapters,
          includeTranscript: effTranscript,
          includeTimestamps: isSrt ? true : _includeTimestamps,
        );

        final hint = _buildHint(
          isSrt: isSrt,
          waitingSelected: waitingSelected,
          hasSummary: hasSummary,
          hasChapters: hasChapters,
          hasTranscript: hasTranscript,
          summaryLoading: summaryLoading,
          transcriptLoading: transcriptLoading,
          summaryError: summaryError,
          transcriptError: transcriptError,
          anyEffective: effSummary || effChapters || effTranscript,
        );

        final theme = Theme.of(context);
        final colors = theme.colorScheme;
        return SafeArea(
          top: false,
          child: SingleChildScrollView(
            padding: EdgeInsets.fromLTRB(20, widget.dialog ? 20 : 4, 20, 20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        '导出课堂笔记',
                        style: theme.textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    if (widget.dialog)
                      IconButton(
                        tooltip: '关闭',
                        visualDensity: VisualDensity.compact,
                        onPressed: _exporting
                            ? null
                            : () => Navigator.of(context).pop(),
                        icon: const Icon(Icons.close, size: 20),
                      ),
                  ],
                ),
                const SizedBox(height: 12),
                Text(
                  '导出内容',
                  style: theme.textTheme.labelLarge?.copyWith(
                    color: colors.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    FilterChip(
                      label: Text(
                        _chipLabel(
                          '摘要',
                          loading: summaryLoading,
                          error: summaryError,
                          available: hasSummary,
                        ),
                      ),
                      selected:
                          !isSrt &&
                          _includeSummary &&
                          (summaryLoading || hasSummary),
                      onSelected:
                          _exporting ||
                              isSrt ||
                              (!summaryLoading && !hasSummary)
                          ? null
                          : (value) => setState(() {
                              _includeSummary = value;
                              _statusMessage = null;
                              _statusError = null;
                            }),
                    ),
                    FilterChip(
                      label: Text(
                        _chipLabel(
                          '章节',
                          loading: summaryLoading,
                          error: summaryError,
                          available: hasChapters,
                          count: hasChapters ? summary!.chapters.length : null,
                        ),
                      ),
                      selected:
                          !isSrt &&
                          _includeChapters &&
                          (summaryLoading || hasChapters),
                      onSelected:
                          _exporting ||
                              isSrt ||
                              (!summaryLoading && !hasChapters)
                          ? null
                          : (value) => setState(() {
                              _includeChapters = value;
                              _statusMessage = null;
                              _statusError = null;
                            }),
                    ),
                    FilterChip(
                      label: Text(
                        _chipLabel(
                          '逐字稿',
                          loading: transcriptLoading,
                          error: transcriptError,
                          available: hasTranscript,
                        ),
                      ),
                      selected:
                          (isSrt || _includeTranscript) &&
                          (transcriptLoading || hasTranscript),
                      onSelected:
                          _exporting ||
                              isSrt ||
                              (!transcriptLoading && !hasTranscript)
                          ? null
                          : (value) => setState(() {
                              _includeTranscript = value;
                              _statusMessage = null;
                              _statusError = null;
                            }),
                    ),
                  ],
                ),
                if (summaryError || transcriptError) ...[
                  const SizedBox(height: 10),
                  _loadErrorBanner(
                    context,
                    summaryError: summaryError,
                    transcriptError: transcriptError,
                  ),
                ],
                const SizedBox(height: 16),
                Text(
                  '导出格式',
                  style: theme.textTheme.labelLarge?.copyWith(
                    color: colors.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 8),
                SegmentedButton<ClassroomNotesFormat>(
                  showSelectedIcon: false,
                  segments: const [
                    ButtonSegment(
                      value: ClassroomNotesFormat.markdown,
                      label: Text('Markdown'),
                    ),
                    ButtonSegment(
                      value: ClassroomNotesFormat.text,
                      label: Text('纯文本'),
                    ),
                    ButtonSegment(
                      value: ClassroomNotesFormat.srt,
                      label: Text('SRT 字幕'),
                    ),
                  ],
                  selected: {_format},
                  onSelectionChanged: _exporting
                      ? null
                      : (selected) => setState(() {
                          _format = selected.first;
                          _statusMessage = null;
                          _statusError = null;
                        }),
                ),
                const SizedBox(height: 10),
                if (isSrt)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 6),
                    child: Text(
                      'SRT 字幕仅导出逐字稿，并自动保留精确起止时间轴。',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: colors.onSurfaceVariant,
                      ),
                    ),
                  )
                else
                  SwitchListTile.adaptive(
                    contentPadding: EdgeInsets.zero,
                    dense: true,
                    title: const Text('包含时间戳'),
                    subtitle: Text(
                      hasChapters ? '逐字稿默认按章节分段，关闭时间戳更适合纯阅读' : '关闭时间戳后仅输出正文内容',
                    ),
                    value: _includeTimestamps,
                    onChanged: _exporting
                        ? null
                        : (value) => setState(() => _includeTimestamps = value),
                  ),
                if (_statusMessage case final message?) ...[
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Icon(
                        _statusIsError
                            ? Icons.error_outline_rounded
                            : Icons.info_outline_rounded,
                        size: 16,
                        color: _statusIsError
                            ? colors.error
                            : colors.onSurfaceVariant,
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          message,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: _statusIsError
                                ? colors.error
                                : colors.onSurfaceVariant,
                          ),
                        ),
                      ),
                      if (uiErrorDetailsAction(context, _statusError)
                          case final onDetails?)
                        TextButton(
                          style: TextButton.styleFrom(
                            visualDensity: VisualDensity.compact,
                            padding: const EdgeInsets.symmetric(horizontal: 8),
                          ),
                          onPressed: onDetails,
                          child: const Text('错误详情'),
                        ),
                    ],
                  ),
                ] else if (hint != null) ...[
                  const SizedBox(height: 8),
                  Text(
                    hint,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: colors.onSurfaceVariant,
                    ),
                  ),
                ],
                const SizedBox(height: 16),
                FilledButton.icon(
                  onPressed: canExport
                      ? () => _submit(summary, transcript, options)
                      : null,
                  icon: _exporting || waitingSelected
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.download_outlined, size: 18),
                  label: Text(
                    _exporting
                        ? '正在保存...'
                        : waitingSelected
                        ? '正在加载资料...'
                        : '保存文件',
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  String _chipLabel(
    String name, {
    required bool loading,
    required bool error,
    required bool available,
    int? count,
  }) {
    if (loading) return '$name（加载中）';
    if (error) return '$name（读取失败）';
    if (!available) return '$name（暂无）';
    return count != null ? '$name ($count)' : name;
  }

  String? _buildHint({
    required bool isSrt,
    required bool waitingSelected,
    required bool hasSummary,
    required bool hasChapters,
    required bool hasTranscript,
    required bool summaryLoading,
    required bool transcriptLoading,
    required bool summaryError,
    required bool transcriptError,
    required bool anyEffective,
  }) {
    if (waitingSelected) return '正在读取所需课堂资料，请稍候…';
    if (isSrt && !transcriptLoading && !hasTranscript) {
      return transcriptError ? '逐字稿读取失败，请重试后再导出字幕' : '本节暂无可导出的逐字稿';
    }
    if (!anyEffective) {
      if (!summaryLoading &&
          !transcriptLoading &&
          !summaryError &&
          !transcriptError &&
          !hasSummary &&
          !hasChapters &&
          !hasTranscript) {
        return '本节尚未生成摘要、章节或逐字稿';
      }
      return '请至少选择一项有内容的资料';
    }
    return null;
  }

  Widget _loadErrorBanner(
    BuildContext context, {
    required bool summaryError,
    required bool transcriptError,
  }) {
    final colors = Theme.of(context).colorScheme;
    final failed = [
      if (summaryError) '摘要/章节',
      if (transcriptError) '逐字稿',
    ].join('、');
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 6, 4, 6),
      decoration: BoxDecoration(
        color: colors.errorContainer.withValues(alpha: 0.45),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Row(
        children: [
          Icon(Icons.cloud_off, size: 16, color: colors.error),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              '$failed读取失败',
              style: Theme.of(
                context,
              ).textTheme.bodySmall?.copyWith(color: colors.onSurface),
            ),
          ),
          TextButton(
            onPressed: _exporting
                ? null
                : () {
                    if (summaryError) widget.summaryLoad.reload();
                    if (transcriptError) widget.transcriptLoad.reload();
                  },
            child: const Text('重试'),
          ),
        ],
      ),
    );
  }
}
