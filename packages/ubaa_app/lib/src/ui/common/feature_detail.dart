import 'dart:async' show unawaited;
import 'package:flutter/material.dart';
import 'search_field.dart';
import 'package:ubaa_app/domain.dart';
import '../shared/dialogs/sheet.dart' show UiSheetBody, showUiSheet;
import '../shared/loading.dart' show LoadingPlaceholder;
import '../shared/refresh.dart' show RefreshViewport;
import '../app/home.dart' show uiCacheReadFailureText;
import 'details/detail_list.dart' show FeatureDetailList;
import 'error_card.dart' show FriendlyErrorCard;
import 'landing_menu.dart' show FeatureTabsBar;
import 'filters/feature_filters.dart'
    show FeatureFilterControls, uiFeatureFilterKind;
import '../theme.dart' show UbaaTheme;
import '../features/coursework/coursework_overview.dart'
    show CourseworkOverview;
import '../shared/feature_catalog.dart'
    show
        UiFeatureListActions,
        UiFeatureToolbar,
        uiFeatureIcon,
        uiFeatureRegistration;
import 'state_panel.dart';

bool uiReadableCachedContent(FeatureSnapshot snapshot) =>
    {
      FeatureId.schedule,
      FeatureId.exam,
      FeatureId.grades,
      FeatureId.classroom,
      FeatureId.signin,
      FeatureId.spoc,
      FeatureId.ygdk,
      FeatureId.bykc,
      FeatureId.cgyy,
      FeatureId.libbook,
      FeatureId.evaluation,
    }.contains(snapshot.feature) &&
    snapshot.evidence?.origin == DataOrigin.persisted;

/// 轻量搜索词记忆作用域，用于在重入功能页时恢复本地搜索输入而不常驻离屏子树。
class FeatureSearchMemoryScope extends InheritedWidget {
  const FeatureSearchMemoryScope({
    super.key,
    required this.initialText,
    required this.onChanged,
    required super.child,
  });

  final String initialText;
  final ValueChanged<String> onChanged;

  static FeatureSearchMemoryScope? maybeOf(BuildContext context) =>
      context.getInheritedWidgetOfExactType<FeatureSearchMemoryScope>();

  @override
  bool updateShouldNotify(FeatureSearchMemoryScope oldWidget) => false;
}

class FeatureDetailView extends StatefulWidget {
  const FeatureDetailView({
    required this.feature,
    this.paginationGeneration = 0,
    this.loadingMore = false,
    this.moreError,
    this.hasMore = false,
    this.onLoadMore,
    this.visible = true,
    this.writeBusy = false,
    required this.snapshot,
    this.query,
    required this.onBack,
    required this.onRetry,
    this.onQuery,
    this.onNavigate,
    this.onSwitchView,
    this.backLabel = '返回功能列表',
    this.readCacheEpoch = 0,
    super.key,
  });

  final int paginationGeneration;
  final bool loadingMore, hasMore;
  final String? moreError;
  final Future<void> Function()? onLoadMore;
  final bool visible;

  /// 一点即完成的写入进行中，期间禁用其他写操作按钮。
  final bool writeBusy;
  final FeatureId feature;
  final FeatureSnapshot snapshot;
  final FeatureQuery? query;
  final VoidCallback onBack;
  final Future<void> Function() onRetry;
  final Future<void> Function(FeatureQuery query)? onQuery;
  final Future<void> Function(FeatureReadNavigation)? onNavigate;

  /// 同级页面分段切换；只有根层页面提供。
  final ValueChanged<FeatureQueryView>? onSwitchView;
  final String backLabel;
  final int readCacheEpoch;

  @override
  State<FeatureDetailView> createState() => FeatureDetailViewState();
}

class FeatureDetailViewState extends State<FeatureDetailView> {
  Future<void>? refreshDetails() => null;

  late final TextEditingController _searchController;
  final _filterRevision = ValueNotifier<int>(0);
  bool _filterSheetOpen = false;
  bool _filterBumpScheduled = false;
  bool _hasShownDetails = false;
  bool _wasShowingDetails = false;
  Widget? _cachedDetails;

  @override
  void initState() {
    super.initState();
    _searchController = TextEditingController(
      text: FeatureSearchMemoryScope.maybeOf(context)?.initialText ?? '',
    );
  }

  void _scheduleFilterRefresh() {
    if (!_filterSheetOpen || _filterBumpScheduled) return;
    _filterBumpScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _filterBumpScheduled = false;
      if (mounted && _filterSheetOpen) _filterRevision.value++;
    });
  }

  /// 筛选只调整当前列表；没有可调条件的页面不提供入口。
  void togglePanel() {
    if (_filterSheetOpen) {
      Navigator.maybePop(context);
      return;
    }
    if (_activeFilterControls == null) return;
    FocusManager.instance.primaryFocus?.unfocus();
    _filterSheetOpen = true;
    unawaited(
      showUiSheet<void>(
        context,
        builder: (sheetContext) => ValueListenableBuilder<int>(
          valueListenable: _filterRevision,
          builder: (_, _, _) => UiSheetBody(
            title: '筛选',
            closeTooltip: '关闭筛选',
            onClose: () => Navigator.of(sheetContext).pop(),
            children: [
              if (_activeFilterControls case final controls?)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: controls,
                ),
            ],
          ),
        ),
      ).whenComplete(() {
        _filterSheetOpen = false;
      }),
    );
  }

  FeatureFilterControls? get _activeFilterControls => filterControls;

  @protected
  bool get showEmptyDetails => false;

  @protected
  Widget? get detailsNotice => null;

  @protected
  String? get emptyTitle => null;

  @protected
  bool get allowManualRetry => false;

  /// 只有可浏览的结果列表提供搜索；菜单、详情、预约流程和课表沿各自入口操作。
  @protected
  bool get showsToolbar =>
      (_listActions != null ||
      (_toolbarRegistration.statusViews.isNotEmpty &&
          _activeFilterControls != null));

  @protected
  bool get hasListFilters =>
      _listActions == UiFeatureListActions.searchAndFilter;

  UiFeatureListActions? get _listActions =>
      _toolbarRegistration.listActions[widget.query?.view ??
          FeatureQueryView.summary];

  UiFeatureToolbar get _toolbarRegistration =>
      uiFeatureRegistration(widget.feature).toolbar;

  /// 读取失败或功能本身没有条目时不提供搜索与筛选；条件导致的空结果保留入口。
  bool get _hasNothingToFilter {
    final snapshot = widget.snapshot;
    if (snapshot.details.isNotEmpty) return false;
    if (snapshot.status == FeatureLoadStatus.failure) return true;
    // 已确认空结果的刷新期间仍显示空状态，搜索栏不能来回出现。
    // 带概览的成功结果（如评教 0/0）同样没有可筛的条目；普通成功空列表
    // 可能来自分类等服务端条件，保留入口以便撤销。
    final empty =
        snapshot.status == FeatureLoadStatus.empty ||
        (snapshot.status == FeatureLoadStatus.success &&
            snapshot.overview != null) ||
        (snapshot.status == FeatureLoadStatus.loading &&
            snapshot.updatedAt != null);
    if (!empty) return false;
    final query = widget.query;
    return (_activeFilterControls?.activeCount ?? 0) == 0 &&
        query?.term == null &&
        _searchController.text.isEmpty;
  }

  @protected
  String get searchHint => _toolbarRegistration.searchHint;

  @protected
  String get searchText => _searchController.text;

  void _clearSearch() {
    _searchController.clear();
    FeatureSearchMemoryScope.maybeOf(context)?.onChanged('');
    setState(() {});
  }

  @override
  void didUpdateWidget(covariant FeatureDetailView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.readCacheEpoch != widget.readCacheEpoch) {
      FocusManager.instance.primaryFocus?.unfocus();
    }
  }

  @override
  void dispose() {
    _filterRevision.dispose();
    _searchController.dispose();
    super.dispose();
  }

  bool _showOverview(FeatureOverview overview) =>
      overview is YgdkOverview ||
      overview is EvaluationProgressOverview && overview.totalCourses > 0;

  @override
  Widget build(BuildContext context) {
    if (widget.visible && _filterSheetOpen) {
      _scheduleFilterRefresh();
    }
    final showDetails =
        (widget.snapshot.status == FeatureLoadStatus.success ||
                widget.snapshot.status == FeatureLoadStatus.stale ||
                widget.snapshot.status == FeatureLoadStatus.loading) &&
            widget.snapshot.details.isNotEmpty ||
        (showEmptyDetails && widget.snapshot.status == FeatureLoadStatus.empty);
    if (showDetails) {
      _hasShownDetails = true;
      _wasShowingDetails = true;
      _cachedDetails = buildDetails(context);
    } else if (_wasShowingDetails) {
      // 刚从列表切到空/加载/失败态时同步一次，复位分页加载状态，后续保持冻结。
      _wasShowingDetails = false;
      _cachedDetails = buildDetails(context);
    }
    final defaultContent = Column(
      children: [
        ?detailsNotice,
        if (widget.snapshot.evidence?.cacheFailure case final failure?
            when widget.snapshot.status != FeatureLoadStatus.loading)
          if (uiCacheReadFailureText(failure) case final message?)
            Padding(padding: const EdgeInsets.all(12), child: Text(message)),
        if (widget.snapshot.status == FeatureLoadStatus.stale &&
            widget.snapshot.error != null)
          MaterialBanner(
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [Text(widget.snapshot.error!.message)],
            ),
            leading: const Icon(Icons.sync_problem),
            actions: [
              TextButton(
                onPressed: () => widget.onRetry(),
                child: const Text('重试'),
              ),
            ],
          ),
        if (widget.snapshot.overview case final overview?
            when _showOverview(overview) &&
                (widget.snapshot.status == FeatureLoadStatus.success ||
                    widget.snapshot.status == FeatureLoadStatus.empty ||
                    widget.snapshot.status == FeatureLoadStatus.stale ||
                    widget.snapshot.status == FeatureLoadStatus.loading))
          CourseworkOverview(
            overview: overview,
            complete: widget.snapshot.evidence?.complete ?? true,
          ),
        Expanded(
          key: const ValueKey<String>('stable-detail-list'),
          child: Stack(
            fit: StackFit.expand,
            children: [
              // 同一列表始终保留State；首次展示详情前不提前构建与布局列表。
              if (_hasShownDetails)
                ExcludeFocus(
                  excluding: !showDetails,
                  child: TickerMode(
                    enabled: showDetails,
                    child: Offstage(
                      offstage: !showDetails,
                      child: _cachedDetails!,
                    ),
                  ),
                ),
              if (!showDetails)
                switch (widget.snapshot.status) {
                  FeatureLoadStatus.loading
                      when widget.snapshot.evidence?.complete != false &&
                          (uiReadableCachedContent(widget.snapshot) ||
                              widget.snapshot.updatedAt != null) =>
                    _empty(context),
                  FeatureLoadStatus.loading || FeatureLoadStatus.idle =>
                    const RefreshViewport(child: LoadingPlaceholder()),
                  FeatureLoadStatus.failure => _error(context),
                  _ => _empty(context),
                },
            ],
          ),
        ),
      ],
    );
    final content = wrapDetails(defaultContent);
    final controls = _activeFilterControls;
    final switchView = widget.onSwitchView;
    final showToolbar = showsToolbar && !_hasNothingToFilter;
    final body = showToolbar || switchView != null
        ? Column(
            children: [
              if (switchView != null)
                FeatureTabsBar(
                  feature: widget.feature,
                  query: widget.query,
                  onSelect: selectView,
                ),
              if (showToolbar) _toolbar(context, controls),
              Expanded(child: content),
            ],
          )
        : content;
    return body;
  }

  Widget _toolbar(BuildContext context, FeatureFilterControls? controls) {
    final count = controls?.activeCount ?? 0;
    return Padding(
      padding: UbaaTheme.pageInsets(context, top: 12, bottom: 4),
      child: Row(
        children: [
          Expanded(child: buildSearchField(context)),
          if (controls != null) ...[
            const SizedBox(width: 8),
            Badge(
              key: const ValueKey<String>('feature-filter-button'),
              isLabelVisible: count > 0,
              label: Text('$count'),
              backgroundColor: Theme.of(context).colorScheme.primary,
              textColor: Theme.of(context).colorScheme.onPrimary,
              // 与搜索框同高，左右两侧的边缘对齐。
              child: count > 0
                  ? IconButton.filledTonal(
                      style: IconButton.styleFrom(
                        fixedSize: const Size.square(UiSearchField.height),
                      ),
                      tooltip: '筛选（$count 项生效）',
                      onPressed: togglePanel,
                      icon: const Icon(Icons.tune),
                    )
                  : IconButton.outlined(
                      style: IconButton.styleFrom(
                        fixedSize: const Size.square(UiSearchField.height),
                      ),
                      tooltip: '筛选',
                      onPressed: togglePanel,
                      icon: const Icon(Icons.tune),
                    ),
            ),
          ],
        ],
      ),
    );
  }

  @protected
  Widget buildSearchField(BuildContext context) => UiSearchField(
    fieldKey: const ValueKey<String>('feature-search-field'),
    controller: _searchController,
    hintText: searchHint,
    onChanged: (value) {
      FeatureSearchMemoryScope.maybeOf(context)?.onChanged(value);
      setState(() {});
    },
    onClear: _clearSearch,
  );

  @protected
  FeatureFilterControls? get filterControls {
    final kind = uiFeatureFilterKind(widget.feature, widget.query);
    if (kind == null) return null;
    return FeatureFilterControls(
      kind: kind,
      feature: widget.feature,
      query: widget.query ?? const FeatureQuery(),
      details: widget.snapshot.details,
      onQuery: widget.onQuery,
      readCacheEpoch: () => widget.readCacheEpoch,
    );
  }

  @protected
  void selectView(FeatureQueryView view) => widget.onSwitchView?.call(view);

  @protected
  Widget wrapDetails(Widget child) => child;

  @protected
  Widget buildDetails(BuildContext context) => FeatureDetailList(
    feature: widget.feature,
    writesEnabled:
        (widget.snapshot.status != FeatureLoadStatus.loading ||
            widget.loadingMore) &&
        !widget.writeBusy,
    details: widget.snapshot.details,
    filter: searchText,
    pagination: widget.snapshot.pagination,
    paginationGeneration: widget.paginationGeneration,
    loadingMore: widget.loadingMore,
    moreError: widget.moreError,
    hasMore: widget.hasMore,
    onLoadMore: widget.onLoadMore,
    query: widget.query ?? const FeatureQuery(),
    onQuery: widget.onQuery == null
        ? null
        : (query) {
            return widget.onQuery!(query);
          },
    onNavigate: widget.onNavigate,
  );

  @protected
  Widget? buildEmptyDetails() => null;

  Widget _empty(BuildContext context) =>
      buildEmptyDetails() ??
      RefreshViewport(
        child: UiStatePanel(
          icon: uiFeatureIcon(widget.feature),
          title:
              emptyTitle ??
              (widget.snapshot.evidence?.complete == false
                  ? '暂时没有可显示的内容'
                  : switch (widget.feature) {
                      FeatureId.signin => '今天没有课程',
                      FeatureId.evaluation when _noEvaluationCourses =>
                        '当前没有评教任务',
                      _ => '暂无${widget.feature.title}数据',
                    }),
          detail: switch (widget.snapshot.summary) {
            _ when _noEvaluationCourses => null,
            final summary? when summary.trim().isNotEmpty => summary,
            _ => null,
          },
        ),
      );

  /// 评教总数为 0（或未提供进度）时，空状态不再重复“已评 0/0 门”。
  bool get _noEvaluationCourses =>
      widget.feature == FeatureId.evaluation &&
      switch (widget.snapshot.overview) {
        EvaluationProgressOverview p => p.totalCourses == 0,
        _ => true,
      };

  Widget _error(BuildContext context) => RefreshViewport(
    child: Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 560),
          child: FriendlyErrorCard(
            error:
                widget.snapshot.error ??
                const UiError(
                  code: UbaaErrorCode.internalError,
                  title: '读取失败',
                  message: '暂时无法加载该功能，请稍后重试。',
                  retryable: true,
                ),
            allowManualRetry: allowManualRetry,
            onRetry: () => widget.onRetry(),
          ),
        ),
      ),
    ),
  );
}
