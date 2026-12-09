import 'dart:math' as math;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:ubaa_domain/ubaa_domain.dart';

import '../../common/state_panel.dart' show UiStatePanel;
import '../../common/tag.dart' show UiTag;
import '../../shared/loading.dart' show LoadingPlaceholder;
import '../../theme.dart' show UbaaTheme;
import 'classroom_format.dart' show mediaClock;

/// 播放页侧栏 / 下方页签共用的加载状态：每个页签独立加载、独立重试。
class ClassroomLoad<T> {
  ClassroomLoad(this._loader);
  final Future<T> Function() _loader;
  final ValueNotifier<AsyncSnapshot<T>> state = ValueNotifier(
    const AsyncSnapshot.nothing(),
  );
  var _started = false;
  int _generation = 0;

  void ensure() {
    if (_started) return;
    _started = true;
    reload();
  }

  Future<void> reload() async {
    final generation = ++_generation;
    state.value = const AsyncSnapshot.waiting();
    try {
      final data = await _loader();
      if (generation == _generation) {
        state.value = AsyncSnapshot.withData(ConnectionState.done, data);
      }
    } on Object catch (error, stack) {
      if (generation == _generation) {
        state.value = AsyncSnapshot.withError(
          ConnectionState.done,
          error,
          stack,
        );
      }
    }
  }

  void dispose() {
    _generation++;
    state.dispose();
  }
}

class _LoadView<T> extends StatelessWidget {
  const _LoadView({
    required this.load,
    required this.builder,
    required this.failureTitle,
  });
  final ClassroomLoad<T> load;
  final Widget Function(BuildContext, T) builder;
  final String failureTitle;

  @override
  Widget build(BuildContext context) {
    load.ensure();
    return ValueListenableBuilder<AsyncSnapshot<T>>(
      valueListenable: load.state,
      builder: (context, snapshot, _) {
        if (snapshot.hasData) return builder(context, snapshot.data as T);
        if (snapshot.hasError) {
          final error = snapshot.error is UiError
              ? snapshot.error as UiError
              : null;
          return ListView(
            padding: const EdgeInsets.all(16),
            children: [
              UiStatePanel(
                compact: true,
                icon: Icons.cloud_off,
                title: failureTitle,
                detail: error?.message ?? '请稍后重试',
                error: error,
                action: '重试',
                onAction: load.reload,
              ),
            ],
          );
        }
        return const LoadingPlaceholder();
      },
    );
  }
}

Widget _empty(String title, String detail) => ListView(
  padding: const EdgeInsets.all(16),
  children: [
    UiStatePanel(
      compact: true,
      icon: Icons.notes_outlined,
      title: title,
      detail: detail,
    ),
  ],
);

/// 可点击跳转的时间戳。
class _Stamp extends StatelessWidget {
  const _Stamp(this.ms, {this.active = false});
  final int ms;
  final bool active;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Text(
      mediaClock(Duration(milliseconds: ms)),
      style: theme.textTheme.bodySmall?.copyWith(
        fontSize: 13.5,
        color: active
            ? theme.colorScheme.primary
            : theme.colorScheme.onSurfaceVariant,
        fontFeatures: const [FontFeature.tabularFigures()],
      ),
    );
  }
}

// ───────────────────────────── 章节 ─────────────────────────────

class ClassroomChaptersPanel extends StatefulWidget {
  const ClassroomChaptersPanel({
    super.key,
    required this.load,
    required this.position,
    required this.onSeek,
  });
  final ClassroomLoad<ClassroomSummary> load;
  final ValueListenable<Duration> position;
  final void Function(Duration) onSeek;

  @override
  State<ClassroomChaptersPanel> createState() => _ClassroomChaptersPanelState();
}

class _ClassroomChaptersPanelState extends State<ClassroomChaptersPanel> {
  final _activeIndex = ValueNotifier<int?>(null);

  @override
  void initState() {
    super.initState();
    widget.position.addListener(_syncActive);
    widget.load.state.addListener(_syncActive);
    _syncActive();
  }

  @override
  void didUpdateWidget(ClassroomChaptersPanel old) {
    super.didUpdateWidget(old);
    if (old.position != widget.position) {
      old.position.removeListener(_syncActive);
      widget.position.addListener(_syncActive);
    }
    if (old.load != widget.load) {
      old.load.state.removeListener(_syncActive);
      widget.load.state.addListener(_syncActive);
    }
    _syncActive();
  }

  @override
  void dispose() {
    widget.position.removeListener(_syncActive);
    widget.load.state.removeListener(_syncActive);
    _activeIndex.dispose();
    super.dispose();
  }

  void _syncActive() {
    final chapters = widget.load.state.value.data?.chapters ?? const [];
    final ms = widget.position.value.inMilliseconds;
    int? found;
    for (var i = 0; i < chapters.length; i++) {
      final c = chapters[i];
      final next = i + 1 < chapters.length ? chapters[i + 1].startMs : null;
      if (ms >= c.startMs && (next == null ? ms < c.endMs : ms < next)) {
        found = i;
        break;
      }
    }
    if (found != _activeIndex.value) _activeIndex.value = found;
  }

  @override
  Widget build(BuildContext context) => _LoadView<ClassroomSummary>(
    load: widget.load,
    failureTitle: '章节读取失败',
    builder: (context, summary) {
      final chapters = summary.chapters;
      if (chapters.isEmpty) return _empty('本节没有章节', '学校还没有为这节课生成章节');
      return ListView.separated(
        padding: const EdgeInsets.fromLTRB(12, 12, 12, 24),
        itemCount: chapters.length,
        separatorBuilder: (_, _) => const SizedBox(height: 8),
        itemBuilder: (context, i) {
          final c = chapters[i];
          return ValueListenableBuilder<int?>(
            valueListenable: _activeIndex,
            builder: (context, active, _) => _ChapterTile(
              chapter: c,
              index: i + 1,
              active: active == i,
              onTap: () => widget.onSeek(Duration(milliseconds: c.startMs)),
            ),
          );
        },
      );
    },
  );
}

class _ChapterTile extends StatefulWidget {
  const _ChapterTile({
    required this.chapter,
    required this.index,
    required this.active,
    required this.onTap,
  });
  final ClassroomChapter chapter;
  final int index;
  final bool active;
  final VoidCallback onTap;

  @override
  State<_ChapterTile> createState() => _ChapterTileState();
}

class _ChapterTileState extends State<_ChapterTile> {
  var _expanded = false;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final c = widget.chapter;
    final hasSummary = c.summary.trim().isNotEmpty;
    return Material(
      color: widget.active
          ? colors.primaryContainer.withValues(alpha: .55)
          : colors.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(UbaaTheme.controlRadius),
        side: BorderSide(
          color: widget.active
              ? colors.primary.withValues(alpha: .4)
              : colors.outlineVariant,
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: widget.onTap,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 10, 4, 10),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        _Stamp(c.startMs, active: widget.active),
                        Text(
                          ' – ${mediaClock(Duration(milliseconds: c.endMs))}',
                          style: theme.textTheme.bodySmall?.copyWith(
                            fontSize: 13.5,
                            color: colors.onSurfaceVariant,
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 2),
                    Text(
                      c.headline.trim().isEmpty
                          ? '第 ${widget.index} 章'
                          : c.headline.trim(),
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    if (hasSummary) ...[
                      const SizedBox(height: 4),
                      Text(
                        c.summary.trim(),
                        maxLines: _expanded ? null : 2,
                        overflow: _expanded ? null : TextOverflow.ellipsis,
                        style: theme.textTheme.bodyMedium?.copyWith(
                          fontSize: 14,
                          color: colors.onSurfaceVariant,
                          height: 1.5,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              if (hasSummary)
                IconButton(
                  tooltip: _expanded ? '收起' : '展开',
                  visualDensity: VisualDensity.compact,
                  onPressed: () => setState(() => _expanded = !_expanded),
                  icon: Icon(
                    _expanded ? Icons.expand_less : Icons.expand_more,
                    size: 20,
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

// ───────────────────────────── 逐字稿 ─────────────────────────────

class ClassroomTranscriptPanel extends StatefulWidget {
  const ClassroomTranscriptPanel({
    super.key,
    required this.load,
    required this.position,
    required this.onSeek,
  });
  final ClassroomLoad<ClassroomTranscript> load;
  final ValueListenable<Duration> position;
  final void Function(Duration) onSeek;

  @override
  State<ClassroomTranscriptPanel> createState() =>
      _ClassroomTranscriptPanelState();
}

class _ClassroomTranscriptPanelState extends State<ClassroomTranscriptPanel>
    with AutomaticKeepAliveClientMixin {
  final _search = TextEditingController();
  final _scroll = ScrollController();
  final _follow = ValueNotifier<bool>(true);
  final _current = ValueNotifier<int?>(null);
  final _mountedRows = <int, BuildContext>{};
  var _query = '';
  var _hit = 0;
  var _programmatic = false;
  int _revealToken = 0;
  List<ClassroomTranscriptSegment>? _hitSource;
  String _hitQuery = '';
  List<int> _cachedHits = const [];
  Set<int> _cachedHitSet = const {};
  List<ClassroomTranscriptSegment>? _offsetSource;
  double _offsetWidth = 0;
  List<double> _offsets = const [];

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    widget.position.addListener(_onPosition);
    widget.load.state.addListener(_onLoad);
    _current.value = _indexAt(widget.position.value.inMilliseconds);
  }

  @override
  void didUpdateWidget(ClassroomTranscriptPanel old) {
    super.didUpdateWidget(old);
    if (old.position != widget.position) {
      old.position.removeListener(_onPosition);
      widget.position.addListener(_onPosition);
    }
    if (old.load != widget.load) {
      old.load.state.removeListener(_onLoad);
      widget.load.state.addListener(_onLoad);
    }
    _onPosition();
  }

  @override
  void dispose() {
    widget.position.removeListener(_onPosition);
    widget.load.state.removeListener(_onLoad);
    _search.dispose();
    _scroll.dispose();
    _follow.dispose();
    _current.dispose();
    super.dispose();
  }

  List<ClassroomTranscriptSegment> get _segments =>
      widget.load.state.value.data?.segments ?? const [];

  void _onLoad() => _onPosition();

  int? _indexAt(int ms) {
    final segments = _segments;
    if (segments.isEmpty) return null;
    var lo = 0, hi = segments.length - 1, found = -1;
    while (lo <= hi) {
      final mid = (lo + hi) >> 1;
      if (segments[mid].beginMs <= ms) {
        found = mid;
        lo = mid + 1;
      } else {
        hi = mid - 1;
      }
    }
    return found < 0 ? null : found;
  }

  void _onPosition() {
    final index = _indexAt(widget.position.value.inMilliseconds);
    if (index == _current.value) return;
    _current.value = index;
    if (_follow.value && _query.isEmpty && index != null) _reveal(index);
  }

  void _ensureOffsets(List<ClassroomTranscriptSegment> segments, double width) {
    final quantized = (width / 16).round() * 16.0;
    if (identical(_offsetSource, segments) &&
        (_offsetWidth - quantized).abs() < 1) {
      return;
    }
    _offsetSource = segments;
    _offsetWidth = quantized;
    final charsPerLine = math.max(10, ((width - 92) / 15).floor());
    var y = 4.0;
    final next = List<double>.filled(segments.length, 0);
    for (var i = 0; i < segments.length; i++) {
      next[i] = y;
      final lines = math.max(
        1,
        (segments[i].text.length / charsPerLine).ceil(),
      );
      y += 12.0 + lines * 24.0;
    }
    _offsets = next;
  }

  void _reveal(int index) {
    final token = ++_revealToken;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _revealStep(index, token, remaining: 5);
    });
  }

  void _revealStep(int index, int token, {required int remaining}) {
    if (!mounted || token != _revealToken || !_scroll.hasClients) return;
    final ctx = _mountedRows[index];
    if (ctx != null && ctx.mounted) {
      _programmatic = true;
      Scrollable.ensureVisible(
        ctx,
        alignment: 0.25,
        duration: remaining == 5
            ? const Duration(milliseconds: 250)
            : const Duration(milliseconds: 120),
        curve: Curves.easeOut,
      ).whenComplete(() => _programmatic = false);
      return;
    }
    if (remaining <= 0) return;
    final segments = _segments;
    if (index < 0 || index >= segments.length) return;
    final pos = _scroll.position;
    final target = _estimateTarget(index, segments, pos, first: remaining == 5);
    final clamped = target.clamp(0.0, pos.maxScrollExtent).toDouble();
    _programmatic = true;
    _scroll.jumpTo(clamped);
    _programmatic = false;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _revealStep(index, token, remaining: remaining - 1);
    });
  }

  double _estimateTarget(
    int index,
    List<ClassroomTranscriptSegment> segments,
    ScrollPosition pos, {
    required bool first,
  }) {
    final valid = _mountedRows.entries
        .where(
          (e) => e.value.mounted && e.value.findRenderObject() is RenderBox,
        )
        .toList();
    if (!first && valid.length >= 2) {
      valid.sort((a, b) => a.key.compareTo(b.key));
      final firstEntry = valid.first;
      final lastEntry = valid.last;
      final listBox =
          pos.context.storageContext.findRenderObject() as RenderBox?;
      final firstBox = firstEntry.value.findRenderObject()! as RenderBox;
      final lastBox = lastEntry.value.findRenderObject()! as RenderBox;
      if (listBox != null && firstBox.hasSize && lastBox.hasSize) {
        final firstDy = firstBox
            .localToGlobal(Offset.zero, ancestor: listBox)
            .dy;
        final lastDy = lastBox.localToGlobal(Offset.zero, ancestor: listBox).dy;
        final span = lastEntry.key - firstEntry.key;
        if (span > 0) {
          final avg = ((lastDy - firstDy) / span).clamp(24.0, 200.0);
          return (pos.pixels + firstDy) +
              (index - firstEntry.key) * avg -
              pos.viewportDimension * 0.25;
        }
      }
    }
    _ensureOffsets(segments, _offsetWidth > 0 ? _offsetWidth : 360);
    return index < _offsets.length
        ? _offsets[index] - pos.viewportDimension * 0.25
        : pos.pixels;
  }

  void _ensureHits(List<ClassroomTranscriptSegment> segments) {
    if (identical(_hitSource, segments) && _hitQuery == _query) return;
    _hitSource = segments;
    _hitQuery = _query;
    if (_query.isEmpty) {
      _cachedHits = const [];
      _cachedHitSet = const {};
      return;
    }
    final q = _query.toLowerCase();
    final hits = [
      for (var i = 0; i < segments.length; i++)
        if (segments[i].text.toLowerCase().contains(q)) i,
    ];
    _cachedHits = hits;
    _cachedHitSet = hits.toSet();
  }

  void _jumpHit(List<int> hits, int delta) {
    if (hits.isEmpty) return;
    setState(() => _hit = (_hit + delta) % hits.length);
    if (_hit < 0) _hit += hits.length;
    _reveal(hits[_hit]);
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return _LoadView<ClassroomTranscript>(
      load: widget.load,
      failureTitle: '逐字稿读取失败',
      builder: (context, transcript) {
        if (transcript.segments.isEmpty) {
          return _empty('本节没有逐字稿', '学校还没有为这节课生成语音转写');
        }
        _ensureHits(transcript.segments);
        return Column(
          children: [
            _searchField(context, _cachedHits),
            Expanded(child: _transcriptBody(transcript.segments)),
          ],
        );
      },
    );
  }

  Widget _searchField(BuildContext context, List<int> hits) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 12, 12, 4),
      child: TextField(
        controller: _search,
        textInputAction: TextInputAction.search,
        decoration: InputDecoration(
          isDense: true,
          prefixIcon: const Icon(Icons.search, size: 20),
          hintText: '搜索逐字稿',
          suffixIcon: _query.isEmpty
              ? null
              : Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      hits.isEmpty ? '无结果' : '${_hit + 1}/${hits.length}',
                      style: theme.textTheme.bodySmall?.copyWith(
                        fontSize: 13,
                        color: colors.onSurfaceVariant,
                      ),
                    ),
                    IconButton(
                      tooltip: '上一个',
                      visualDensity: VisualDensity.compact,
                      onPressed: hits.isEmpty ? null : () => _jumpHit(hits, -1),
                      icon: const Icon(Icons.keyboard_arrow_up, size: 20),
                    ),
                    IconButton(
                      tooltip: '下一个',
                      visualDensity: VisualDensity.compact,
                      onPressed: hits.isEmpty ? null : () => _jumpHit(hits, 1),
                      icon: const Icon(Icons.keyboard_arrow_down, size: 20),
                    ),
                    IconButton(
                      tooltip: '清除',
                      visualDensity: VisualDensity.compact,
                      onPressed: () {
                        _search.clear();
                        setState(() {
                          _query = '';
                          _hit = 0;
                        });
                        if (_follow.value && _current.value != null) {
                          _reveal(_current.value!);
                        }
                      },
                      icon: const Icon(Icons.close, size: 18),
                    ),
                  ],
                ),
        ),
        onChanged: (value) {
          setState(() {
            _query = value.trim();
            _hit = 0;
          });
          _ensureHits(_segments);
          if (_cachedHits.isNotEmpty) _reveal(_cachedHits.first);
        },
      ),
    );
  }

  Widget _transcriptBody(List<ClassroomTranscriptSegment> segments) =>
      LayoutBuilder(
        builder: (context, box) {
          _ensureOffsets(segments, box.maxWidth);
          return Stack(
            children: [
              NotificationListener<UserScrollNotification>(
                onNotification: (_) {
                  if (!_programmatic && _follow.value && _query.isEmpty) {
                    _follow.value = false;
                  }
                  return false;
                },
                child: ListView.builder(
                  controller: _scroll,
                  padding: const EdgeInsets.fromLTRB(8, 4, 8, 72),
                  itemCount: segments.length,
                  itemBuilder: (context, i) => _RowAnchor(
                    index: i,
                    mountedRows: _mountedRows,
                    child: ValueListenableBuilder<int?>(
                      valueListenable: _current,
                      builder: (context, activeIndex, _) => _SegmentRow(
                        segment: segments[i],
                        active: i == activeIndex,
                        query: _cachedHitSet.contains(i) ? _query : '',
                        focused:
                            _cachedHits.isNotEmpty && _cachedHits[_hit] == i,
                        onTap: () {
                          _follow.value = true;
                          widget.onSeek(
                            Duration(milliseconds: segments[i].beginMs),
                          );
                        },
                      ),
                    ),
                  ),
                ),
              ),
              if (_query.isEmpty)
                Positioned(
                  right: 12,
                  bottom: 12,
                  child: ValueListenableBuilder<bool>(
                    valueListenable: _follow,
                    builder: (_, follow, _) => follow
                        ? const SizedBox.shrink()
                        : FilledButton.tonalIcon(
                            onPressed: () {
                              _follow.value = true;
                              if (_current.value != null) {
                                _reveal(_current.value!);
                              }
                            },
                            icon: const Icon(Icons.my_location, size: 18),
                            label: const Text('回到当前'),
                          ),
                  ),
                ),
            ],
          );
        },
      );
}

class _RowAnchor extends StatefulWidget {
  const _RowAnchor({
    required this.index,
    required this.mountedRows,
    required this.child,
  });

  final int index;
  final Map<int, BuildContext> mountedRows;
  final Widget child;

  @override
  State<_RowAnchor> createState() => _RowAnchorState();
}

class _RowAnchorState extends State<_RowAnchor> {
  @override
  void initState() {
    super.initState();
    widget.mountedRows[widget.index] = context;
  }

  @override
  void didUpdateWidget(_RowAnchor old) {
    super.didUpdateWidget(old);
    if (old.index != widget.index &&
        identical(old.mountedRows[old.index], context)) {
      old.mountedRows.remove(old.index);
    }
    widget.mountedRows[widget.index] = context;
  }

  @override
  void dispose() {
    if (identical(widget.mountedRows[widget.index], context)) {
      widget.mountedRows.remove(widget.index);
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

class _SegmentRow extends StatelessWidget {
  const _SegmentRow({
    required this.segment,
    required this.active,
    required this.query,
    required this.focused,
    required this.onTap,
  });
  final ClassroomTranscriptSegment segment;
  final bool active, focused;
  final String query;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final base = theme.textTheme.bodyMedium?.copyWith(
      fontSize: 15,
      height: 1.6,
      color: active
          ? colors.onSurface
          : colors.onSurface.withValues(alpha: .82),
      fontWeight: active ? FontWeight.w500 : null,
    );
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: active
              ? colors.primaryContainer.withValues(alpha: .45)
              : focused
              ? UbaaTheme.warning(colors).withValues(alpha: .12)
              : Colors.transparent,
          borderRadius: BorderRadius.circular(8),
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: SizedBox(
                  width: 56,
                  child: _Stamp(segment.beginMs, active: active),
                ),
              ),
              Expanded(
                child: Text.rich(_highlight(segment.text, query, base, colors)),
              ),
            ],
          ),
        ),
      ),
    );
  }

  static TextSpan _highlight(
    String text,
    String query,
    TextStyle? base,
    ColorScheme colors,
  ) {
    if (query.isEmpty) return TextSpan(text: text, style: base);
    final lower = text.toLowerCase(), q = query.toLowerCase();
    final spans = <TextSpan>[];
    var start = 0;
    while (true) {
      final at = lower.indexOf(q, start);
      if (at < 0) break;
      if (at > start) spans.add(TextSpan(text: text.substring(start, at)));
      spans.add(
        TextSpan(
          text: text.substring(at, at + q.length),
          style: TextStyle(
            backgroundColor: UbaaTheme.warning(colors).withValues(alpha: .28),
            fontWeight: FontWeight.w600,
          ),
        ),
      );
      start = at + q.length;
    }
    if (start < text.length) spans.add(TextSpan(text: text.substring(start)));
    return TextSpan(style: base, children: spans);
  }
}

// ───────────────────────────── 摘要 ─────────────────────────────

class ClassroomSummaryPanel extends StatelessWidget {
  const ClassroomSummaryPanel({
    super.key,
    required this.load,
    required this.onSeek,
  });
  final ClassroomLoad<ClassroomSummary> load;
  final void Function(Duration) onSeek;

  @override
  Widget build(BuildContext context) => _LoadView<ClassroomSummary>(
    load: load,
    failureTitle: '摘要读取失败',
    builder: (context, summary) {
      final text = summary.summary?.trim() ?? '';
      if (text.isEmpty && summary.keywords.isEmpty && summary.qa.isEmpty) {
        return _empty('本节没有摘要', '学校还没有为这节课生成智能摘要');
      }
      final theme = Theme.of(context);
      final colors = theme.colorScheme;
      final heading = theme.textTheme.titleSmall?.copyWith(
        fontWeight: FontWeight.w600,
      );
      return ListView(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
        children: [
          if (text.isNotEmpty) ...[
            Text('总结', style: heading),
            const SizedBox(height: 6),
            SelectableText(
              text,
              style: theme.textTheme.bodyMedium?.copyWith(
                fontSize: 15,
                height: 1.6,
              ),
            ),
            const SizedBox(height: 20),
          ],
          if (summary.keywords.isNotEmpty) ...[
            Text('关键词', style: heading),
            const SizedBox(height: 8),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [for (final k in summary.keywords) UiTag(k)],
            ),
            const SizedBox(height: 20),
          ],
          if (summary.qa.isNotEmpty) ...[
            Text('问答', style: heading),
            const SizedBox(height: 4),
            for (final q in summary.qa)
              Theme(
                data: theme.copyWith(dividerColor: Colors.transparent),
                child: ExpansionTile(
                  tilePadding: EdgeInsets.zero,
                  childrenPadding: const EdgeInsets.only(bottom: 12),
                  expandedCrossAxisAlignment: CrossAxisAlignment.start,
                  title: Text(
                    q.question,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      fontSize: 15,
                      height: 1.5,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                  children: [
                    SelectableText(
                      q.answer,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        fontSize: 15,
                        height: 1.6,
                        color: colors.onSurfaceVariant,
                      ),
                    ),
                    const SizedBox(height: 4),
                    TextButton.icon(
                      style: TextButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                      ),
                      onPressed: () =>
                          onSeek(Duration(milliseconds: q.startMs)),
                      icon: const Icon(Icons.play_arrow_rounded, size: 18),
                      label: Text(
                        '跳到 ${mediaClock(Duration(milliseconds: q.startMs))}',
                      ),
                    ),
                  ],
                ),
              ),
          ],
        ],
      );
    },
  );
}
