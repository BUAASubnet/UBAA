import 'dart:async';
import 'package:flutter/material.dart';
import 'package:ubaa_app/domain.dart';

import '../../common/error_card.dart' show FriendlyErrorCard;
import '../../common/state_panel.dart' show UiStatePanel;
import '../../shared/app_bar_slot.dart' show UiAppBarSlot;
import '../../shared/dialogs/scope_boundary.dart';
import '../../shared/dialogs/sheet.dart' show showUiSheet;
import '../../shared/feedback.dart';
import '../../shared/layout/page_transition.dart' show UiPageTransition;
import '../../shared/layout/period_switcher.dart' show UiPeriodSwitcher;
import '../../shared/loading.dart' show LoadingPlaceholder;
import '../../shared/refresh.dart' show PullToRefresh, RefreshViewport;
import '../../theme.dart';
import '../academic/terms.dart' show AcademicTermDialog;
import 'colors.dart' show ScheduleCourseColors;
import 'import.dart' show ScheduleRefreshError;
import 'week_picker.dart' show AcademicWeekDialog;

/// 课表周次切换、学期选择、整学期导入与表头日期协调容器。
class ScheduleFlow extends StatefulWidget {
  const ScheduleFlow({
    super.key,
    required this.visible,
    required this.epoch,
    required this.term,
    required this.week,
    required this.loadWeeks,
    required this.child,
    this.terms = const <Term>[],
    this.weeks,
    this.settled = true,
    this.loading = false,
    this.resolving = false,
    this.selectionNeeded = false,
    this.error,
    this.loadTerms,
    this.onSelectTerm,
    this.onSelectWeek,
    this.onRetry,
    this.imports = const <String, ScheduleImportState>{},
    this.onSave,
    this.onCancelImport,
    this.onTitle,
  });

  final bool visible;
  final int epoch;
  final String? term;
  final int? week;
  final List<Term> terms;
  final List<Week>? weeks;
  final bool settled;
  final bool loading;
  final bool resolving;
  final bool selectionNeeded;
  final UiError? error;
  final Future<ReadResult<List<Week>>> Function(String term, bool forceRefresh)
  loadWeeks;
  final Future<ReadResult<List<Term>>> Function(bool forceRefresh)? loadTerms;
  final Future<void> Function(String term)? onSelectTerm;
  final Future<void> Function(String term, int week)? onSelectWeek;
  final VoidCallback? onRetry;
  final Widget child;
  final Map<String, ScheduleImportState> imports;
  final Future<void> Function(String term)? onSave;
  final ValueChanged<String>? onCancelImport;
  final ValueChanged<String?>? onTitle;

  @override
  State<ScheduleFlow> createState() => ScheduleFlowState();
}

class ScheduleFlowState extends State<ScheduleFlow> {
  final _pickerEpoch = ValueNotifier(0);

  @override
  void dispose() {
    _pickerEpoch.dispose();
    super.dispose();
  }

  bool _selectingTerm = false;
  int _generation = 0;
  String? _weeksTerm;
  String? _metadataAttempt;
  String? _reportedTitle;
  String? _publishedTermLabel;
  List<Week>? _loadedWeeks;
  final _termTitles = <String, String>{};
  final _downloadAttempts = <String>{};
  final _courseColors = <String, ScheduleCourseColors>{};

  /// 正文当前画出的周；目标周的数据到达后才更新，过渡与内容一起出现。
  (String?, int?) _shownWeek = (null, null);

  @override
  void initState() {
    super.initState();
    _recordTermTitles(widget.terms);
    _scheduleSync();
  }

  @override
  void didUpdateWidget(covariant ScheduleFlow old) {
    super.didUpdateWidget(old);
    if (old.epoch != widget.epoch) {
      _pickerEpoch.value++;
      _generation++;
      _termTitles.clear();
      _downloadAttempts.clear();
      _courseColors.clear();
      _loadedWeeks = null;
      _weeksTerm = null;
      _metadataAttempt = null;
    }
    if (!widget.visible && old.visible) {
      _generation++;
      _metadataAttempt = null;
    }
    if (old.term != widget.term || old.week != widget.week) {
      _generation++;
    }
    _recordTermTitles(widget.terms);
    _scheduleSync();
  }

  void _scheduleSync() => WidgetsBinding.instance.addPostFrameCallback((_) {
    if (mounted) _sync();
  });

  @override
  void deactivate() {
    if (_publishedTermLabel != null) {
      _publishedTermLabel = null;
      UiAppBarSlot.publish(context, FeatureId.schedule, null);
    }
    super.deactivate();
  }

  void _recordTermTitles(Iterable<Term> terms) {
    for (final term in terms) {
      final code = term.itemCode.trim();
      final name = term.itemName.trim();
      if (code.isNotEmpty && name.isNotEmpty) {
        _termTitles[code] = name;
      }
    }
  }

  void _syncTermSlot() {
    final term = widget.term ?? _weeksTerm;
    final label =
        widget.visible &&
            widget.loadTerms != null &&
            !widget.resolving &&
            term != null
        ? _termTitles[term]
        : null;
    if (label == _publishedTermLabel) return;
    _publishedTermLabel = label;
    UiAppBarSlot.publish(
      context,
      FeatureId.schedule,
      label == null
          ? null
          : Tooltip(
              message: '选择学期',
              child: TextButton.icon(
                onPressed: selectTerm,
                iconAlignment: IconAlignment.end,
                icon: const Icon(Icons.arrow_drop_down),
                label: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 140),
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ),
            ),
    );
  }

  List<Week> _weekCandidates(String term) {
    final source = widget.weeks != null && widget.term == term
        ? widget.weeks!
        : (_weeksTerm == term
              ? _loadedWeeks ?? const <Week>[]
              : const <Week>[]);
    return source
        .where((w) => w.term == term && w.serialNumber > 0)
        .toList(growable: false);
  }

  Week? get _headerWeek {
    final term = widget.term;
    final week = widget.week;
    if (term == null || week == null) return null;
    final matching = _weekCandidates(
      term,
    ).where((w) => w.serialNumber == week).toList(growable: false);
    return matching.length == 1 ? matching.single : null;
  }

  void _sync() {
    if (!widget.visible) {
      _syncTermSlot();
      return;
    }
    _recordTermTitles(widget.terms);
    _syncTermSlot();
    _downloadSemester();
    final term = widget.term;
    if (widget.settled &&
        term != null &&
        term.isNotEmpty &&
        widget.weeks == null &&
        _weeksTerm != term &&
        _metadataAttempt != term) {
      _metadataAttempt = term;
      final generation = _generation;
      unawaited(_loadMetadata(term, generation));
    }
    final title = _headerWeek?.name;
    if (_reportedTitle != title) {
      _reportedTitle = title;
      widget.onTitle?.call(title);
    }
  }

  void _downloadSemester() {
    final term = widget.term;
    if (!widget.settled ||
        term == null ||
        term.trim().isEmpty ||
        widget.onSave == null ||
        widget.imports.containsKey(term) ||
        !_downloadAttempts.add(term)) {
      return;
    }
    unawaited(_startDownload(term, widget.epoch));
  }

  Future<void> _startDownload(String term, int epoch) async {
    try {
      await widget.onSave!(term);
    } on Object catch (error) {
      if (mounted &&
          widget.visible &&
          widget.epoch == epoch &&
          widget.term == term) {
        UbaaFeedback.showError(
          context,
          error is UiError ? error.message : '刷新失败，请稍后重试',
          error,
        );
      }
    }
  }

  Future<void> _loadMetadata(String term, int generation) async {
    try {
      final result = await widget.loadWeeks(term, false);
      if (!mounted ||
          !widget.visible ||
          generation != _generation ||
          widget.term != term) {
        return;
      }
      if (result.partialError == null) {
        setState(() {
          _weeksTerm = term;
          _loadedWeeks = result.data;
        });
        _scheduleSync();
      }
    } on Object {
      // 元数据失败不覆盖已经成功的课表；按需面板保留明确重试入口。
    }
  }

  Future<void> selectTerm() async {
    final loader = widget.loadTerms;
    if (!widget.visible ||
        loader == null ||
        widget.onSelectTerm == null ||
        _selectingTerm) {
      return;
    }
    setState(() => _selectingTerm = true);
    final generation = _generation;
    final epoch = widget.epoch;
    final selected = await showUiSheet<String>(
      context,
      builder: (_) => AcademicTermDialog(
        loader: (force) async {
          final result = await loader(force);
          if (mounted && widget.epoch == epoch) _recordTermTitles(result.data);
          return result;
        },
        selected: widget.term ?? '',
      ),
    );
    if (!mounted) return;
    setState(() => _selectingTerm = false);
    if (!widget.visible || generation != _generation || epoch != widget.epoch) {
      _scheduleSync();
      return;
    }
    if (selected == null || selected == widget.term) {
      _scheduleSync();
      return;
    }
    await widget.onSelectTerm!(selected);
  }

  Future<void> _openWeekDialog(BuildContext context, String term) async {
    final generation = _generation;
    final epoch = widget.epoch;
    final selected = await showUiSheet<int>(
      context,
      builder: (_) => UiScopeBoundary(
        generation: _pickerEpoch,
        child: AcademicWeekDialog(
          term: term,
          selected: widget.week,
          loader: (force) => widget.loadWeeks(term, force),
        ),
      ),
    );
    if (!mounted ||
        selected == null ||
        !widget.visible ||
        generation != _generation ||
        epoch != widget.epoch) {
      return;
    }
    await widget.onSelectWeek?.call(term, selected);
  }

  @override
  Widget build(BuildContext context) {
    if (widget.resolving) {
      return const RefreshViewport(child: LoadingPlaceholder());
    }
    if (widget.error != null && widget.week == null) {
      final errorBody = RefreshViewport(
        child: Center(
          child: Padding(
            padding: UbaaTheme.pageInsets(context),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 560),
              child: FriendlyErrorCard(
                error: widget.error!,
                onRetry: widget.onRetry,
              ),
            ),
          ),
        ),
      );
      return widget.onRetry == null
          ? errorBody
          : PullToRefresh(
              onRefresh: () async => widget.onRetry!(),
              child: errorBody,
            );
    }
    final term = widget.term ?? _weeksTerm;
    final candidates = term != null ? _weekCandidates(term) : const <Week>[];
    final currentWeekNum = widget.week ?? _headerWeek?.serialNumber;
    final currentIndex = candidates.indexWhere(
      (w) => w.serialNumber == currentWeekNum,
    );
    final prevWeek = currentIndex >= 0
        ? (currentIndex > 0 ? candidates[currentIndex - 1].serialNumber : null)
        : (currentWeekNum != null && currentWeekNum > 1
              ? currentWeekNum - 1
              : null);
    final nextWeek = currentIndex >= 0
        ? (currentIndex < candidates.length - 1
              ? candidates[currentIndex + 1].serialNumber
              : null)
        : (currentWeekNum != null ? currentWeekNum + 1 : null);
    VoidCallback? goWeek(int? week) =>
        term == null || week == null || widget.onSelectWeek == null
        ? null
        : () => unawaited(widget.onSelectWeek!(term, week));
    final goPrev = goWeek(prevWeek), goNext = goWeek(nextWeek);

    final weekHeader = Padding(
      // 紧贴标题栏：周次切换与上方的学期选择统一采用 12px 控件风格。
      padding: UbaaTheme.pageInsets(context, top: 4, bottom: 4),
      child: UiPeriodSwitcher(
        prevTooltip: '上一周',
        nextTooltip: '下一周',
        onPrev: goPrev,
        onNext: goNext,
        centerChild: InkWell(
          borderRadius: BorderRadius.circular(UbaaTheme.controlRadius),
          onTap: term == null ? null : () => _openWeekDialog(context, term),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Flexible(
                  child: Text(
                    _headerWeek?.name ??
                        (currentWeekNum != null ? '第$currentWeekNum周' : '选择周次'),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),
                const SizedBox(width: 4),
                const Icon(Icons.arrow_drop_down, size: 20),
              ],
            ),
          ),
        ),
      ),
    );

    Widget content;
    if (widget.selectionNeeded || term == null || widget.week == null) {
      final emptyBody = RefreshViewport(
        child: UiStatePanel(
          icon: Icons.calendar_view_week_outlined,
          title: term == null ? '请选择学期' : '请选择教学周',
          action: term == null ? '选择学期' : '选择教学周',
          actionIcon: Icons.calendar_view_week,
          onAction: term == null
              ? selectTerm
              : () => _openWeekDialog(context, term),
        ),
      );
      content = widget.onRetry == null
          ? emptyBody
          : PullToRefresh(
              onRefresh: () async => widget.onRetry!(),
              child: emptyBody,
            );
    } else {
      if (!widget.loading || _shownWeek == (null, null)) {
        _shownWeek = (widget.term, widget.week);
      }
      content = UiPageTransition(
        pageKey: _shownWeek,
        order: _shownWeek.$2 ?? 0,
        lane: _shownWeek.$1,
        child: widget.child,
      );
    }

    return ScheduleWeekScope(
      colors: _courseColors.putIfAbsent(term ?? '', ScheduleCourseColors.new),
      week: _headerWeek,
      child: Column(
        children: [
          if (term != null) weekHeader,
          if (term != null && widget.onSave != null)
            ScheduleRefreshError(
              term: term,
              state: widget.imports[term],
              onRefresh: widget.onSave!,
            ),
          // 正文左右滑动切换周次，与表头箭头一致。
          Expanded(
            child: GestureDetector(
              key: const ValueKey('schedule-swipe'),
              behavior: HitTestBehavior.translucent,
              onHorizontalDragEnd: (details) {
                final v = details.primaryVelocity ?? 0;
                if (v.abs() < 200) return;
                (v < 0 ? goNext : goPrev)?.call();
              },
              child: content,
            ),
          ),
        ],
      ),
    );
  }
}

class ScheduleWeekScope extends InheritedWidget {
  const ScheduleWeekScope({
    super.key,
    required this.week,
    required super.child,
    this.colors,
  });

  final ScheduleCourseColors? colors;
  final Week? week;

  static ScheduleCourseColors? colorsOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<ScheduleWeekScope>()?.colors;

  static Week? of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<ScheduleWeekScope>()?.week;

  @override
  bool updateShouldNotify(ScheduleWeekScope old) =>
      !identical(old.colors, colors) || !identical(old.week, week);
}
