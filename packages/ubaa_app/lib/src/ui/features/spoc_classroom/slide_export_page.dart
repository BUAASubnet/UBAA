import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:ubaa_app/domain.dart';

import '../../common/chip_strip.dart' show UiChipStrip;
import '../../common/error_card.dart' show FriendlyErrorCard;
import '../../common/state_panel.dart' show UiStatePanel;
import '../../shared/feedback.dart' show UbaaFeedback, UbaaFeedbackKind;
import '../../shared/image_viewer.dart' show showUiImageViewer;
import '../../theme.dart' show UbaaTheme;
import 'classroom_format.dart' show mediaClock;

/// 课堂回放 PPT 智能清洗筛选与导出 PDF 页面。
///
/// 默认排除 iClass 扫码签到页、黑屏/无信号页，并默认折叠连续重复页（保留每组最后一张）。
class ClassroomSlideExportPage extends StatefulWidget {
  const ClassroomSlideExportPage({
    super.key,
    required this.courseTitle,
    required this.sessionTitle,
    required this.slides,
    required this.prepareExport,
    this.beforeSingleExport,
  });

  /// 单次办理在导出前复核权限，交付后将回执交还调用页。
  final Future<void> Function()? beforeSingleExport;
  final String courseTitle, sessionTitle;
  final List<ClassroomSlide> slides;
  final Future<ClassroomSlideExportSession> Function(
    List<ClassroomSlide> slides, {
    void Function(ClassroomSlideExportProgress progress)? onProgress,
  })
  prepareExport;

  @override
  State<ClassroomSlideExportPage> createState() =>
      _ClassroomSlideExportPageState();
}

enum _SlideAction { excludeBefore, excludeAfter, inspect }

class _ClassroomSlideExportPageState extends State<ClassroomSlideExportPage> {
  static const _cardRadius = UbaaTheme.controlRadius;
  static const _cardBorderInset = 2.0;

  ClassroomSlideExportSession? _session;
  ClassroomSlideExportProgress? _prepareProgress;
  ClassroomSlideExportProgress? _exportProgress;
  Object? _error;
  bool _loading = true;
  bool _exporting = false;
  bool _disposed = false;

  bool _excludeSignin = true;
  bool _foldDuplicates = true;
  bool _excludeDarkBlank = true;
  bool _excludeOtherQr = false;
  final Map<int, bool> _manualOverrides = {};
  final Map<int, Future<Uint8List?>> _previewCache = {};
  int _generation = 0;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  @override
  void dispose() {
    _disposed = true;
    _generation++;
    final session = _session;
    _session = null;
    if (session != null) unawaited(session.dispose());
    super.dispose();
  }

  Future<void> _load() async {
    final gen = ++_generation;
    final previous = _session;
    setState(() {
      _loading = true;
      _error = null;
      _session = null;
      _prepareProgress = null;
      _exportProgress = null;
      _previewCache.clear();
    });
    if (previous != null) unawaited(previous.dispose());
    try {
      final session = await widget.prepareExport(
        widget.slides,
        onProgress: (progress) {
          if (_disposed ||
              !mounted ||
              gen != _generation ||
              progress == _prepareProgress) {
            return;
          }
          setState(() => _prepareProgress = progress);
        },
      );
      if (_disposed || gen != _generation) {
        await session.dispose();
        return;
      }
      setState(() {
        _session = session;
        _prepareProgress = null;
        _loading = false;
      });
    } on Object catch (error) {
      if (_disposed || gen != _generation) return;
      setState(() {
        _error = error;
        _prepareProgress = null;
        _loading = false;
      });
    }
  }

  bool _isSelected(ClassroomSlideExportItem item) {
    if (!item.isAvailable) return false;
    if (_manualOverrides[item.index] case final manual?) return manual;
    if (_excludeSignin && item.isIclassSignin) return false;
    if (_excludeDarkBlank && item.isDarkBlank) return false;
    if (_foldDuplicates && item.duplicateOfNext) return false;
    if (_excludeOtherQr && item.hasOtherQr) return false;
    return true;
  }

  String? _autoTag(ClassroomSlideExportItem item) {
    if (!item.isAvailable) return '下载失败';
    if (item.isIclassSignin) return '签到';
    if (item.isDarkBlank) return '黑屏';
    if (item.duplicateOfNext) return '重复';
    if (item.hasOtherQr) return '二维码';
    return null;
  }

  void _toggleSingle(ClassroomSlideExportItem item) {
    if (!item.isAvailable || _exporting) return;
    final next = !_isSelected(item);
    setState(() => _manualOverrides[item.index] = next);
  }

  void _excludeRange({required int from, required int to}) {
    final items = _session?.items;
    if (items == null || _exporting) return;
    setState(() {
      for (var i = from; i <= to; i++) {
        if (i >= 0 && i < items.length && items[i].isAvailable) {
          _manualOverrides[items[i].index] = false;
        }
      }
    });
  }

  void _clearOverridesWhere(bool Function(ClassroomSlideExportItem) test) {
    final items = _session?.items;
    if (items == null) return;
    for (final item in items) {
      if (test(item)) _manualOverrides.remove(item.index);
    }
  }

  void _selectAllAvailable() {
    if (_session == null || _exporting) return;
    setState(() {
      _excludeSignin = false;
      _foldDuplicates = false;
      _excludeDarkBlank = false;
      _excludeOtherQr = false;
      _manualOverrides.clear();
    });
  }

  void _resetSmartFilters() {
    if (_exporting) return;
    setState(() {
      _excludeSignin = true;
      _foldDuplicates = true;
      _excludeDarkBlank = true;
      _excludeOtherQr = false;
      _manualOverrides.clear();
    });
  }

  Future<Uint8List?> _previewFor(
    ClassroomSlideExportSession session,
    int index,
  ) => _previewCache.putIfAbsent(index, () => session.readPreviewBytes(index));

  Future<void> _exportPdf() async {
    final session = _session;
    if (session == null || _exporting) return;
    final indices = [
      for (final item in session.items)
        if (_isSelected(item)) item.index,
    ];
    if (indices.isEmpty) return;
    setState(() {
      _exporting = true;
      _exportProgress = null;
    });
    try {
      if (widget.beforeSingleExport case final check?) {
        await check();
        if (!mounted || ModalRoute.isCurrentOf(context) != true) return;
      }
      final receipt = await session.exportPdf(
        indices,
        suggestedFileName: '${widget.courseTitle}_${widget.sessionTitle}_PPT',
        onProgress: (progress) {
          if (_disposed || !mounted || progress == _exportProgress) return;
          setState(() => _exportProgress = progress);
        },
      );
      if (!mounted) return;
      if (receipt == null) {
        UbaaFeedback.show(context, '已取消导出');
      } else if (widget.beforeSingleExport != null) {
        if (ModalRoute.isCurrentOf(context) == true) {
          Navigator.pop(context, receipt);
        }
      } else {
        UbaaFeedback.show(
          context,
          '已导出 ${receipt.pageCount} 页 PDF',
          kind: UbaaFeedbackKind.success,
        );
      }
    } on UiError catch (error) {
      if (mounted) UbaaFeedback.showError(context, error.message, error);
    } on Object catch (error) {
      if (mounted) UbaaFeedback.showError(context, '导出 PDF 失败，请稍后重试', error);
    } finally {
      if (mounted) {
        setState(() {
          _exporting = false;
          _exportProgress = null;
        });
      }
    }
  }

  Future<void> _inspectSlide(
    ClassroomSlideExportSession session,
    ClassroomSlideExportItem item,
  ) => showUiImageViewer(
    context,
    backgroundColor: Colors.black,
    closeTooltip: '关闭大图',
    child: _SlidePreviewImage(
      future: _previewFor(session, item.index),
      thumbUrl: item.thumbUrl,
      cacheWidth: null,
    ),
  );

  @override
  Widget build(BuildContext context) {
    final session = _session;
    return Scaffold(
      appBar: AppBar(titleSpacing: 4, title: const Text('导出 PPT')),
      body: _body(context, session),
      bottomNavigationBar: session == null
          ? null
          : _bottomBar(context, session),
    );
  }

  Widget _body(BuildContext context, ClassroomSlideExportSession? session) {
    if (_loading) return _loadingBody(context);
    if (_error != null) {
      final error = _error;
      return Center(
        child: Padding(
          padding: UbaaTheme.pageInsets(context),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 560),
            child: error is UiError
                ? FriendlyErrorCard(
                    error: error,
                    allowManualRetry: true,
                    onRetry: _load,
                  )
                : UiStatePanel(
                    icon: Icons.cloud_off,
                    title: 'PPT 读取失败',
                    detail: '请检查网络后重试',
                    action: '重试',
                    onAction: _load,
                  ),
          ),
        ),
      );
    }
    if (session == null || session.items.isEmpty) {
      return const UiStatePanel(
        icon: Icons.slideshow_outlined,
        title: '没有可导出的 PPT',
      );
    }
    return Column(
      children: [
        _filterStrip(context, session),
        if (session.failedCount > 0)
          _partialWarning(context, session.failedCount),
        Expanded(child: _grid(context, session)),
      ],
    );
  }

  String _prepareTitle(ClassroomSlideExportProgress? progress) {
    final phase = progress?.phase;
    if (phase == null) return '正在准备 ${widget.slides.length} 张 PPT';
    return switch (phase) {
      ClassroomSlideExportPhase.downloading when progress!.total > 0 =>
        '正在下载 PPT（${progress.completed} / ${progress.total}）',
      ClassroomSlideExportPhase.analyzing when progress!.total > 0 =>
        '正在智能分析 PPT（${progress.completed} / ${progress.total}）',
      ClassroomSlideExportPhase.preparing ||
      ClassroomSlideExportPhase.downloading ||
      ClassroomSlideExportPhase.analyzing ||
      ClassroomSlideExportPhase.generatingPdf ||
      ClassroomSlideExportPhase.writingPdf ||
      ClassroomSlideExportPhase.completed ||
      ClassroomSlideExportPhase.failed => '正在准备 ${widget.slides.length} 张 PPT',
    };
  }

  Widget _loadingBody(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final progress = _prepareProgress;
    final phase = progress?.phase;
    final isDeterminate =
        progress != null &&
        progress.total > 0 &&
        (phase == ClassroomSlideExportPhase.downloading ||
            phase == ClassroomSlideExportPhase.analyzing);
    final fraction = isDeterminate ? progress.fraction : null;
    final title = _prepareTitle(progress);
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 360),
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.downloading_outlined, size: 42, color: colors.primary),
              const SizedBox(height: 16),
              Text(
                title,
                textAlign: TextAlign.center,
                style: theme.textTheme.titleMedium,
              ),
              const SizedBox(height: 16),
              ClipRRect(
                borderRadius: BorderRadius.circular(4),
                child: LinearProgressIndicator(value: fraction, minHeight: 6),
              ),
              if (fraction != null) ...[
                const SizedBox(height: 8),
                Text(
                  '${(fraction * 100).round()}%',
                  style: theme.textTheme.labelMedium?.copyWith(
                    color: colors.primary,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
              const SizedBox(height: 8),
              Text(
                '自动识别扫码签到、黑屏与连续重复页',
                textAlign: TextAlign.center,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: colors.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _filterStrip(
    BuildContext context,
    ClassroomSlideExportSession session,
  ) {
    final items = session.items;
    final signinCount = items.where((e) => e.isIclassSignin).length;
    final dupCount = items.where((e) => e.duplicateOfNext).length;
    final darkCount = items.where((e) => e.isDarkBlank).length;
    final otherQrCount = items.where((e) => e.hasOtherQr).length;
    return SizedBox(
      width: double.infinity,
      child: UiChipStrip(
        spacing: 8,
        padding: UbaaTheme.pageInsets(context, top: 8, bottom: 8),
        children: [
          FilterChip(
            label: Text('排除签到页 ($signinCount)'),
            selected: _excludeSignin,
            onSelected: _exporting
                ? null
                : (v) => setState(() {
                    _excludeSignin = v;
                    _clearOverridesWhere((e) => e.isIclassSignin);
                  }),
          ),
          FilterChip(
            label: Text('折叠连续重复 ($dupCount)'),
            selected: _foldDuplicates,
            onSelected: _exporting
                ? null
                : (v) => setState(() {
                    _foldDuplicates = v;
                    _clearOverridesWhere((e) => e.duplicateOfNext);
                  }),
          ),
          FilterChip(
            label: Text('排除黑屏/无信号 ($darkCount)'),
            selected: _excludeDarkBlank,
            onSelected: _exporting
                ? null
                : (v) => setState(() {
                    _excludeDarkBlank = v;
                    _clearOverridesWhere((e) => e.isDarkBlank);
                  }),
          ),
          if (otherQrCount > 0)
            FilterChip(
              label: Text('排除其他二维码 ($otherQrCount)'),
              selected: _excludeOtherQr,
              onSelected: _exporting
                  ? null
                  : (v) => setState(() {
                      _excludeOtherQr = v;
                      _clearOverridesWhere((e) => e.hasOtherQr);
                    }),
            ),
          ActionChip(
            label: const Text('全选'),
            onPressed: _exporting ? null : _selectAllAvailable,
          ),
          ActionChip(
            label: const Text('恢复智能筛选'),
            onPressed: _exporting ? null : _resetSmartFilters,
          ),
        ],
      ),
    );
  }

  Widget _partialWarning(BuildContext context, int failedCount) => Container(
    width: double.infinity,
    color: Theme.of(context).colorScheme.surfaceContainerHighest,
    padding: UbaaTheme.pageInsets(context, top: 6, bottom: 6),
    child: Text(
      '有 $failedCount 张 PPT 原图下载失败，已跳过并保留其余可用页面',
      style: Theme.of(context).textTheme.bodySmall,
    ),
  );

  Widget _grid(BuildContext context, ClassroomSlideExportSession session) {
    final items = session.items;
    final gutter = UbaaTheme.pagePadding(MediaQuery.sizeOf(context).width);
    return LayoutBuilder(
      builder: (context, box) {
        final columns = box.maxWidth >= 900
            ? 4
            : box.maxWidth >= 600
            ? 3
            : 2;
        final tileWidth = math.max(
          0.0,
          (box.maxWidth - gutter * 2 - 10.0 * (columns - 1)) / columns,
        );
        final innerWidth = math.max(0.0, tileWidth - _cardBorderInset * 2);
        final textScale = MediaQuery.textScalerOf(context).scale(12) / 12;
        final footerHeight = math.max(36.0, 20.0 * textScale + 16.0);
        return GridView.builder(
          padding: EdgeInsets.fromLTRB(gutter, 4, gutter, 16),
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: columns,
            crossAxisSpacing: 10,
            mainAxisSpacing: 10,
            mainAxisExtent:
                innerWidth * 9 / 16 + footerHeight + _cardBorderInset * 2,
          ),
          itemCount: items.length,
          itemBuilder: (_, i) =>
              _slideCard(context, session, items[i], footerHeight),
        );
      },
    );
  }

  Widget _slideCard(
    BuildContext context,
    ClassroomSlideExportSession session,
    ClassroomSlideExportItem item,
    double footerHeight,
  ) {
    final selected = _isSelected(item);
    final colors = Theme.of(context).colorScheme;
    final tag = _autoTag(item);
    return Material(
      color: selected
          ? colors.surfaceContainerLow
          : colors.surfaceContainerLowest,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(_cardRadius),
        side: BorderSide(
          color: selected ? colors.primary : colors.outlineVariant,
          width: selected ? 2 : 1,
        ),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(_cardRadius),
        onTap: item.isAvailable ? () => _toggleSingle(item) : null,
        child: Padding(
          padding: const EdgeInsets.all(_cardBorderInset),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(
                child: ClipRRect(
                  borderRadius: const BorderRadius.vertical(
                    top: Radius.circular(_cardRadius - _cardBorderInset),
                  ),
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      _SlidePreviewImage(
                        future: _previewFor(session, item.index),
                        thumbUrl: item.thumbUrl,
                        cacheWidth: 360,
                        dimmed: !selected,
                      ),
                      Positioned(
                        top: 6,
                        left: 6,
                        child: _selectionBadge(colors, selected),
                      ),
                      if (tag != null)
                        Positioned(
                          top: 6,
                          right: 6,
                          child: _tagPill(tag, dimmed: !selected),
                        ),
                    ],
                  ),
                ),
              ),
              _cardFooter(
                context,
                session,
                item,
                footerHeight,
                dimmed: !selected,
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _selectionBadge(ColorScheme colors, bool selected) => Container(
    width: 24,
    height: 24,
    decoration: BoxDecoration(
      color: selected ? colors.primary : Colors.black38,
      shape: BoxShape.circle,
      border: Border.all(
        color: selected ? Colors.white : Colors.white70,
        width: 1.5,
      ),
    ),
    child: selected
        ? Icon(Icons.check, size: 15, color: colors.onPrimary)
        : null,
  );

  Widget _tagPill(String label, {bool dimmed = false}) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
    decoration: BoxDecoration(
      color: dimmed ? Colors.black54 : Colors.black87,
      borderRadius: BorderRadius.circular(4),
    ),
    child: Text(
      label,
      style: TextStyle(
        color: dimmed ? Colors.white70 : Colors.white,
        fontSize: 11,
      ),
    ),
  );

  Widget _cardFooter(
    BuildContext context,
    ClassroomSlideExportSession session,
    ClassroomSlideExportItem item,
    double height, {
    bool dimmed = false,
  }) {
    final baseStyle = Theme.of(context).textTheme.bodySmall?.copyWith(
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    final labelStyle = dimmed
        ? baseStyle?.copyWith(
            color: (baseStyle.color ?? Theme.of(context).colorScheme.onSurface)
                .withValues(alpha: 0.48),
          )
        : baseStyle;
    return SizedBox(
      height: height,
      child: Padding(
        padding: const EdgeInsets.only(left: 8),
        child: Row(
          children: [
            Expanded(
              child: Text(
                '#${item.index + 1} · ${mediaClock(Duration(milliseconds: item.offsetMs))}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: labelStyle,
              ),
            ),
            PopupMenuButton<_SlideAction>(
              tooltip: '页面操作',
              iconSize: 18,
              iconColor: dimmed
                  ? Theme.of(
                      context,
                    ).colorScheme.onSurfaceVariant.withValues(alpha: 0.48)
                  : null,
              padding: EdgeInsets.zero,
              style: IconButton.styleFrom(
                minimumSize: const Size(36, 36),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              onSelected: (action) => switch (action) {
                _SlideAction.excludeBefore => _excludeRange(
                  from: 0,
                  to: item.index,
                ),
                _SlideAction.excludeAfter => _excludeRange(
                  from: item.index,
                  to: session.items.length - 1,
                ),
                _SlideAction.inspect => _inspectSlide(session, item),
              },
              itemBuilder: (_) => const [
                PopupMenuItem(
                  value: _SlideAction.excludeBefore,
                  child: Text('排除此页及之前'),
                ),
                PopupMenuItem(
                  value: _SlideAction.excludeAfter,
                  child: Text('排除此页及之后'),
                ),
                PopupMenuItem(value: _SlideAction.inspect, child: Text('查看大图')),
              ],
            ),
          ],
        ),
      ),
    );
  }

  String _exportStatusText(
    int selectedCount,
    int totalAvailable,
    ClassroomSlideExportProgress? exportProgress,
  ) {
    if (!_exporting) return '已选 $selectedCount / $totalAvailable 页';
    final phase = exportProgress?.phase;
    if (phase == null) return '正在准备导出（$selectedCount 页）...';
    return switch (phase) {
      ClassroomSlideExportPhase.writingPdf => '正在写入 PDF 文件...',
      ClassroomSlideExportPhase.generatingPdf when exportProgress!.total > 0 =>
        '正在生成 PDF（${exportProgress.completed} / ${exportProgress.total} 页）',
      ClassroomSlideExportPhase.preparing ||
      ClassroomSlideExportPhase.downloading ||
      ClassroomSlideExportPhase.analyzing ||
      ClassroomSlideExportPhase.generatingPdf ||
      ClassroomSlideExportPhase.completed ||
      ClassroomSlideExportPhase.failed => '正在准备导出（$selectedCount 页）...',
    };
  }

  Widget _bottomBar(BuildContext context, ClassroomSlideExportSession session) {
    final totalAvailable = session.items.where((e) => e.isAvailable).length;
    final selectedCount = session.items.where(_isSelected).length;
    final exportProgress = _exportProgress;
    final exportFraction =
        _exporting &&
            exportProgress?.phase == ClassroomSlideExportPhase.generatingPdf
        ? exportProgress?.fraction
        : null;
    final statusText = _exportStatusText(
      selectedCount,
      totalAvailable,
      exportProgress,
    );
    return SafeArea(
      top: false,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: Theme.of(context).colorScheme.surface,
          border: Border(
            top: BorderSide(
              color: Theme.of(context).colorScheme.outlineVariant,
            ),
          ),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (_exporting)
              LinearProgressIndicator(value: exportFraction, minHeight: 3),
            Padding(
              padding: UbaaTheme.pageInsets(context, top: 10, bottom: 10),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      statusText,
                      style: Theme.of(context).textTheme.titleSmall,
                    ),
                  ),
                  FilledButton.icon(
                    onPressed: selectedCount == 0 || _exporting
                        ? null
                        : _exportPdf,
                    icon: _exporting
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.picture_as_pdf_outlined),
                    label: Text(_exporting ? '正在生成...' : '导出 PDF'),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _SlidePreviewImage extends StatelessWidget {
  const _SlidePreviewImage({
    required this.future,
    required this.thumbUrl,
    required this.cacheWidth,
    this.dimmed = false,
  });

  static const _dimmedOpacity = AlwaysStoppedAnimation<double>(0.48);

  final Future<Uint8List?> future;
  final String thumbUrl;
  final int? cacheWidth;
  final bool dimmed;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final opacity = dimmed ? _dimmedOpacity : null;
    return FutureBuilder<Uint8List?>(
      future: future,
      builder: (_, snapshot) {
        final bytes = snapshot.data;
        if (bytes != null && bytes.isNotEmpty) {
          return Image.memory(
            bytes,
            fit: BoxFit.contain,
            cacheWidth: cacheWidth,
            opacity: opacity,
          );
        }
        if (snapshot.connectionState == ConnectionState.waiting) {
          return ColoredBox(color: colors.surfaceContainerHighest);
        }
        return Image.network(
          thumbUrl,
          fit: BoxFit.contain,
          cacheWidth: cacheWidth,
          opacity: opacity,
          errorBuilder: (_, _, _) => ColoredBox(
            color: colors.surfaceContainerHighest,
            child: Icon(
              Icons.image_not_supported_outlined,
              color: colors.onSurfaceVariant,
            ),
          ),
        );
      },
    );
  }
}
