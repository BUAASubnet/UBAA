import 'package:ubaa_ui/src/theme.dart';
import 'dart:async';
import 'package:flutter/material.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_ui/src/write_callbacks.dart';
import '../../shared/loading.dart' show LoadingGlyph, LoadingPlaceholder;
import 'record_card.dart' show YgdkRecordCard, uiYgdkRecordSearchValues;
import 'summary.dart' show YgdkSummary;
import '../../write/ygdk/draft.dart' show YgdkFormContext;
import '../../write/ygdk/form.dart' show uiCollectYgdkForm;
import '../../shared/create_button.dart';
import '../../common/state_panel.dart';
import '../../common/section.dart' show UiSectionTitle;

/// 旧版阳光首页：概要在前、记录在后，运动项目收在新增流程。
class YgdkHomeFlow extends StatefulWidget {
  const YgdkHomeFlow({
    required this.snapshot,
    required this.formContext,
    required this.query,
    required this.cacheEpoch,
    required this.filter,
    required this.fallback,
    this.onQuery,
    this.onSubmit,
    this.onPickPhoto,
    this.onCapturePhoto,
    this.recordsReadback,
    this.reminderSettings,
    this.reminderError,
    this.onReminderChanged,
    this.searchField,
  });
  final FeatureSnapshot snapshot;
  final YgdkFormContext formContext;
  final FeatureSnapshot? recordsReadback;
  final YgdkReminderSettings? reminderSettings;
  final String? reminderError;
  final ValueChanged<bool>? onReminderChanged;
  final FeatureQuery query;
  final int cacheEpoch;
  final String filter;

  /// 只筛选打卡记录，因此放在“打卡记录”标题下而非页面顶部。
  final Widget? searchField;
  final Widget fallback;
  final Future<void> Function(FeatureQuery)? onQuery;
  final YgdkSubmitStarter? onSubmit;
  final YgdkPhotoPicker? onPickPhoto;
  final YgdkPhotoPicker? onCapturePhoto;
  @override
  State<YgdkHomeFlow> createState() => _YgdkHomeFlowState();
}

class _YgdkHomeFlowState extends State<YgdkHomeFlow> {
  FeatureSnapshot? _consumed;
  FeatureSnapshot? _consumedReadback;
  YgdkOverview? _overview;
  List<FeatureDetail> _items = [];
  List<YgdkRecordPresentation> _records = [];
  ConnectionMode? _route;
  YgdkHomeRecords? _page;
  int? _appendPage, _afterRevision;
  bool _initialRequested = false, _requesting = false;
  int _generation = 0;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _consume();
  }

  @override
  void didUpdateWidget(covariant YgdkHomeFlow oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.cacheEpoch != widget.cacheEpoch) {
      _generation++;
      _overview = null;
      _items = [];
      _records = [];
      _page = null;
      _consumed = null;
      _consumedReadback = null;
      _initialRequested = false;
      _afterRevision = oldWidget.snapshot.readContext?.requestRevision ?? -1;
    }
    _consume();
  }

  void _consume() {
    if (!TickerMode.valuesOf(context).enabled) return;
    final snapshot = widget.snapshot;
    if (snapshot.status != FeatureLoadStatus.success &&
        snapshot.status != FeatureLoadStatus.stale &&
        !(snapshot.status == FeatureLoadStatus.loading &&
            snapshot.evidence?.origin == DataOrigin.persisted))
      return;
    if (_afterRevision != null &&
        (snapshot.readContext?.requestRevision ?? -1) <= _afterRevision!)
      return;
    final overview = snapshot.overview;
    if (overview is! YgdkOverview) return;
    if (!identical(snapshot, _consumed) ||
        !identical(widget.recordsReadback, _consumedReadback)) {
      _afterRevision = null;
      _consumed = snapshot;
      _consumedReadback = widget.recordsReadback;
      var next = overview.records;
      final readback = widget.recordsReadback;
      if (next == null &&
          readback != null &&
          readback.readContext?.requestRevision ==
              snapshot.readContext?.requestRevision &&
          readback.readContext?.query?.view == FeatureQueryView.ygdkRecords) {
        if (readback.status == FeatureLoadStatus.failure) {
          next = YgdkHomeRecords(
            page: 1,
            size: 20,
            errorCode: readback.error?.code ?? UbaaErrorCode.internalError,
          );
        } else if ((readback.status == FeatureLoadStatus.success ||
                readback.status == FeatureLoadStatus.empty) &&
            readback.resolvedRoute == snapshot.resolvedRoute) {
          next = YgdkHomeRecords(
            page: readback.pagination?.page ?? 1,
            size: readback.pagination?.size ?? 20,
            total: readback.pagination?.total,
            hasMore: readback.pagination?.hasMore,
            content: readback.details
                .map((d) => d.presentation)
                .whereType<YgdkRecordPresentation>()
                .toList(),
          );
        }
      }
      final sameScope =
          _route == snapshot.resolvedRoute &&
          _overview?.classifyId == overview.classifyId;
      if (!sameScope) _records = [];
      if (next?.classifyId != null && next!.classifyId != overview.classifyId) {
        next = YgdkHomeRecords(
          page: next.page,
          size: next.size,
          classifyId: overview.classifyId,
          errorCode: UbaaErrorCode.operationConflict,
        );
        _records = [];
      }
      if (next != null &&
          (next.errorCode == null ||
              next.evidence?.origin == DataOrigin.persisted)) {
        final append =
            _appendPage == next.page &&
            _page?.page == next.page - 1 &&
            _page?.size == next.size &&
            sameScope &&
            next.errorCode == null;
        _records = append ? [..._records, ...next.content] : [...next.content];
      } else if (_route != snapshot.resolvedRoute || next == null) {
        _records = [];
      }
      _page = next;
      _appendPage = null;
      _overview = overview;
      _items = snapshot.details;
      _route = snapshot.resolvedRoute;
    }
    // 仅页面首次消费后台默认读取时补记录。显式查询及写后固定回读不触发Auto。
    if (!_initialRequested &&
        overview.records == null &&
        snapshot.readContext != null &&
        snapshot.readContext?.query == null &&
        widget.onQuery != null) {
      _initialRequested = true;
      final generation = _generation;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted &&
            generation == _generation &&
            TickerMode.valuesOf(context).enabled) {
          unawaited(_load(const FeatureQuery()));
        } else if (mounted) {
          _initialRequested = false;
        }
      });
    }
  }

  Future<void> _load(FeatureQuery query, {bool append = false}) async {
    if (_requesting || widget.onQuery == null) return;
    setState(() {
      _requesting = true;
      _appendPage = append ? query.page : null;
    });
    try {
      await widget.onQuery!(query);
    } finally {
      if (mounted) setState(() => _requesting = false);
    }
  }

  Future<void> _add() async {
    final items = _items
        .where((d) => d.presentation is YgdkItemPresentation)
        .toList();
    final input = await uiCollectYgdkForm(
      context,
      items: items,
      onPickPhoto: widget.onPickPhoto,
      onCapturePhoto: widget.onCapturePhoto,
      formContext: YgdkFormContext(
        draft: widget.formContext.draft,
        route: _route,
      ),
    );
    if (mounted &&
        input != null &&
        _items.any(
          (d) => identical(d.action<YgdkSubmitAction>(), input.action),
        )) {
      await widget.onSubmit?.call(input);
    }
  }

  List<Widget> _headerItems(
    YgdkOverview overview,
    bool loading,
    List<YgdkRecordPresentation> visible,
    String filter,
  ) => [
    Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            YgdkSummary(
              overview,
              statisticsKnown:
                  widget.snapshot.evidence?.complete != false ||
                  widget.snapshot.evidence?.origin == DataOrigin.mixed,
            ),
          ],
        ),
      ),
    ),
    const SizedBox(height: 12),
    if (widget.onReminderChanged != null)
      Card(
        child: SwitchListTile(
          title: const Text('首页提醒'),
          subtitle: widget.reminderError == null
              ? null
              : Text(widget.reminderError!),
          value: widget.reminderSettings?.enabled ?? false,
          onChanged: widget.reminderSettings == null
              ? null
              : widget.onReminderChanged,
        ),
      ),
    const UiSectionTitle('打卡记录'),
    if (widget.searchField case final field?) ...[
      field,
      const SizedBox(height: 12),
    ],
    if (loading && visible.isEmpty && _page == null)
      const LoadingPlaceholder(compact: true),
    if (!loading &&
        (_page?.errorCode != null || widget.snapshot.error != null))
      UiInlineRetry(
        message: '打卡记录读取失败',
        onRetry: () => _load(widget.query),
      )
    else if (_page == null && !loading)
      TextButton(
        onPressed: () => _load(widget.query),
        child: const Text('加载打卡记录'),
      ),
    if (_page != null &&
        _page!.errorCode == null &&
        _page!.evidence?.complete != false &&
        visible.isEmpty)
      UiStatePanel(
        compact: true,
        icon: filter.isEmpty ? Icons.inbox_outlined : Icons.search_off,
        title: filter.isEmpty ? '暂无打卡记录' : '没有匹配的打卡记录',
      ),
  ];

  @override
  Widget build(BuildContext context) {
    final overview = _overview;
    if (overview == null) return widget.fallback;
    final loading =
        _requesting || widget.snapshot.status == FeatureLoadStatus.loading;
    final filter = widget.filter.trim().toLowerCase();
    final visible = _records
        .where(
          (p) => uiYgdkRecordSearchValues(
            p,
          ).any((v) => v.toLowerCase().contains(filter)),
        )
        .toList();
    final insets = UbaaTheme.pageInsets(context, top: 16, bottom: 96);
    final showMore =
        _page?.hasMore == true &&
        _page?.errorCode == null &&
        _page?.evidence?.complete != false;
    return Stack(
      children: [
        CustomScrollView(
          slivers: [
            SliverPadding(
              padding: EdgeInsets.fromLTRB(
                insets.left,
                insets.top,
                insets.right,
                0,
              ),
              sliver: SliverList.list(
                children: _headerItems(overview, loading, visible, filter),
              ),
            ),
            if (visible.isNotEmpty)
              SliverPadding(
                padding: EdgeInsets.fromLTRB(
                  insets.left,
                  0,
                  insets.right,
                  showMore ? 0 : insets.bottom,
                ),
                sliver: SliverList.builder(
                  itemCount: visible.length,
                  itemBuilder: (context, index) => Padding(
                    padding: const EdgeInsets.only(bottom: 12),
                    child: YgdkRecordCard(visible[index]),
                  ),
                ),
              ),
            if (showMore)
              SliverPadding(
                padding: EdgeInsets.fromLTRB(
                  insets.left,
                  0,
                  insets.right,
                  insets.bottom,
                ),
                sliver: SliverToBoxAdapter(
                  child: OutlinedButton.icon(
                    icon: loading
                        ? const LoadingGlyph()
                        : const Icon(Icons.expand_more),
                    onPressed: loading
                        ? null
                        : () => _load(
                            FeatureQuery(
                              page: _page!.page + 1,
                              size: _page!.size,
                            ),
                            append: true,
                          ),
                    label: const Text('加载更多'),
                  ),
                ),
              )
            else if (visible.isEmpty)
              SliverToBoxAdapter(child: SizedBox(height: insets.bottom)),
          ],
        ),
        if (widget.onSubmit != null)
          ubaaPositionedCreateButton(
            tooltip: '新增打卡',
            onPressed:
                loading ||
                    !_items.any(
                      (item) =>
                          item.action<YgdkSubmitAction>()?.eligibility ==
                          ActionEligibility.allowed,
                    ) ||
                    (widget.snapshot.status != FeatureLoadStatus.success &&
                        !(widget.snapshot.status == FeatureLoadStatus.stale &&
                            widget.snapshot.evidence != null &&
                            widget.snapshot.evidence?.origin !=
                                DataOrigin.persisted &&
                            widget.snapshot.error == null))
                ? null
                : _add,
          ),
      ],
    );
  }
}
