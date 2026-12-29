import 'package:flutter/material.dart';
import 'package:ubaa_app/domain.dart';

import '../shared/loading.dart' show LoadingPlaceholder;
import '../shared/refresh.dart' show PullToRefresh, RefreshViewport;
import '../theme.dart' show UbaaTheme;
import 'error_card.dart'
    show FriendlyErrorCard, UiDiagnosticsScope, uiErrorDetailsAction;
import 'search_field.dart' show UiSearchField;
import 'state_panel.dart' show UiStatePanel;

/// 按键保存页面搜索词的轻量作用域，用于在页面重入时恢复本地搜索输入。
class PageSearchMemoryScope extends InheritedWidget {
  const PageSearchMemoryScope({
    super.key,
    required this.read,
    required this.write,
    required super.child,
  });

  PageSearchMemoryScope.map({
    super.key,
    required Map<String, String> storage,
    required super.child,
  }) : read = ((key) => storage[key] ?? ''),
       write = ((key, value) {
         if (value.isEmpty) {
           storage.remove(key);
         } else {
           storage[key] = value;
         }
       });

  final String Function(String key) read;
  final void Function(String key, String value) write;

  static String readOf(BuildContext context, String key) =>
      context.getInheritedWidgetOfExactType<PageSearchMemoryScope>()?.read(
        key,
      ) ??
      '';

  static void writeOf(BuildContext context, String key, String value) {
    context.getInheritedWidgetOfExactType<PageSearchMemoryScope>()?.write(
      key,
      value,
    );
  }

  @override
  bool updateShouldNotify(PageSearchMemoryScope oldWidget) => false;
}

/// 面向类型化资源槽位的通用页面骨架，通过组合替代继承式详情页基类。
class ResourcePageScaffold<T> extends StatefulWidget {
  const ResourcePageScaffold({
    super.key,
    required this.state,
    required this.isEmpty,
    required this.builder,
    required this.onRetry,
    this.onRefresh,
    this.header,
    this.emptyState,
    this.emptyTitle = '暂无数据',
    this.emptyMessage,
    this.emptyIcon = Icons.inbox_outlined,
    this.loadingPlaceholder,
    this.contentWhenMissing,
    this.writeBusy = false,
    this.hasWriteActions = false,
    this.searchHint,
    this.searchMemoryKey,
    this.onSearchChanged,
    this.onOpenFilter,
    this.hasActiveFilter = false,
    this.activeFilterCount,
    this.overviewBuilder,
    this.allowManualRetry = false,
  });

  final SlotState<ReadResult<T>> state;
  final bool Function(T data) isEmpty;
  final Widget Function(BuildContext context, T data, bool writesEnabled)
  builder;
  final VoidCallback onRetry;
  final Future<void> Function()? onRefresh;
  final Widget? header;
  final Widget? emptyState;
  final String emptyTitle;
  final String? emptyMessage;
  final IconData emptyIcon;
  final Widget? loadingPlaceholder;

  /// 主资源尚无数据时，页面可独立展示的其他内容。
  final Widget? contentWhenMissing;
  final bool writeBusy;
  final bool hasWriteActions;
  final String? searchHint;
  final String? searchMemoryKey;
  final ValueChanged<String>? onSearchChanged;
  final VoidCallback? onOpenFilter;
  final bool hasActiveFilter;
  final int? activeFilterCount;
  final Widget Function(BuildContext context, T data)? overviewBuilder;
  final bool allowManualRetry;

  @override
  State<ResourcePageScaffold<T>> createState() =>
      _ResourcePageScaffoldState<T>();
}

class _ResourcePageScaffoldState<T> extends State<ResourcePageScaffold<T>> {
  late final TextEditingController _searchController;
  bool _hasShownContent = false;
  Widget? _cachedContent;

  @override
  void initState() {
    super.initState();
    final initial = _readRememberedSearch();
    _searchController = TextEditingController(text: initial);
    if (initial.isNotEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _searchController.text == initial) {
          widget.onSearchChanged?.call(initial);
        }
      });
    }
  }

  @override
  void didUpdateWidget(covariant ResourcePageScaffold<T> oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.searchMemoryKey != widget.searchMemoryKey) {
      final remembered = _readRememberedSearch();
      if (_searchController.text != remembered) {
        _searchController.text = remembered;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && _searchController.text == remembered) {
            widget.onSearchChanged?.call(remembered);
          }
        });
      }
    }
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  String _readRememberedSearch() => switch (widget.searchMemoryKey) {
    final key? => PageSearchMemoryScope.readOf(context, key),
    null => '',
  };

  void _handleSearchChanged(String value) {
    if (widget.searchMemoryKey case final key?) {
      PageSearchMemoryScope.writeOf(context, key, value);
    }
    widget.onSearchChanged?.call(value);
    setState(() {});
  }

  void _clearSearch() {
    _searchController.clear();
    _handleSearchChanged('');
  }

  ({
    UiError? error,
    IconData icon,
    String message,
    String actionLabel,
    VoidCallback onAction,
  })?
  _resolveBanner(
    BuildContext context,
    SlotState<ReadResult<T>> state,
    ReadResult<T>? result,
  ) {
    if (state.isBusy || (result == null && widget.contentWhenMissing == null)) {
      return null;
    }
    final login = UiDiagnosticsScope.of(context)?.onLogin;
    if (state.issue case final issue?) {
      final isLogin = issue.action == UiErrorAction.login && login != null;
      return (
        error: issue,
        icon: Icons.sync_problem,
        message: issue.message,
        actionLabel: isLogin ? '重新登录' : '重试',
        onAction: isLogin ? () => login(context) : widget.onRetry,
      );
    }
    if (result == null) return null;
    if (result.partialError case final partial?) {
      final isLogin = partial.action == UiErrorAction.login && login != null;
      return (
        error: partial,
        icon: Icons.sync_problem,
        message: partial.message,
        actionLabel: isLogin ? '重新登录' : '重试',
        onAction: isLogin ? () => login(context) : widget.onRetry,
      );
    }
    if (widget.hasWriteActions &&
        result.evidence?.origin == DataOrigin.persisted) {
      return (
        error: null,
        icon: Icons.cloud_off_outlined,
        message: '当前显示已保存数据，刷新后可执行操作。',
        actionLabel: '刷新',
        onAction: widget.onRetry,
      );
    }
    if (result.evidence?.complete == false) {
      return (
        error: null,
        icon: Icons.sync_problem,
        message: widget.hasWriteActions ? '部分数据未更新完整，刷新后可执行操作。' : '部分数据未更新完整。',
        actionLabel: '重试',
        onAction: widget.onRetry,
      );
    }
    if (widget.hasWriteActions && state.stale) {
      return (
        error: null,
        icon: Icons.sync_problem,
        message: '当前数据已过期，刷新后可执行操作。',
        actionLabel: '刷新',
        onAction: widget.onRetry,
      );
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final state = widget.state;
    final result = state.data;
    final hasData = result != null;
    final dataEmpty = result == null || widget.isEmpty(result.data);
    final showContent = hasData
        ? !dataEmpty
        : widget.contentWhenMissing != null;
    final writesEnabled = state.canExecuteWrites && !widget.writeBusy;

    if (showContent) {
      _hasShownContent = true;
      _cachedContent = result == null
          ? widget.contentWhenMissing
          : widget.builder(context, result.data, writesEnabled);
    }

    final hasToolbarControls =
        widget.searchHint != null || widget.onOpenFilter != null;
    final showToolbar =
        hasToolbarControls &&
        (showContent ||
            (hasData &&
                (widget.hasActiveFilter || _searchController.text.isNotEmpty)));

    final cacheFailureMessage =
        !state.isBusy && result?.evidence?.cacheFailure != null
        ? _cacheReadFailureText(result!.evidence!.cacheFailure!)
        : null;
    final banner = _resolveBanner(context, state, result);

    final body = Column(
      children: [
        ?widget.header,
        if (showToolbar) _buildToolbar(context),
        if (cacheFailureMessage case final message?)
          Padding(padding: const EdgeInsets.all(12), child: Text(message)),
        if (banner case final b?) _buildStatusBanner(context, b),
        if (result != null && widget.overviewBuilder != null)
          widget.overviewBuilder!(context, result.data),
        Expanded(
          key: const ValueKey<String>('resource-scaffold-body'),
          child: Stack(
            fit: StackFit.expand,
            children: [
              // 保留已展示子树的状态与滚动位置；首次有数据前不提前构建内容。
              if (_hasShownContent)
                ExcludeFocus(
                  excluding: !showContent,
                  child: TickerMode(
                    enabled: showContent,
                    child: Offstage(
                      offstage: !showContent,
                      child: _cachedContent!,
                    ),
                  ),
                ),
              if (!showContent) _buildFallback(context, state, result),
            ],
          ),
        ),
      ],
    );

    if (widget.onRefresh case final onRefresh?) {
      return PullToRefresh(
        onRefresh: onRefresh,
        enabled: !widget.writeBusy,
        child: body,
      );
    }
    return body;
  }

  Widget _buildStatusBanner(
    BuildContext context,
    ({
      UiError? error,
      IconData icon,
      String message,
      String actionLabel,
      VoidCallback onAction,
    })
    banner,
  ) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final error = banner.error;
    final isError =
        error != null &&
        !error.isUpstreamServiceIssue &&
        error.action != UiErrorAction.login;
    final accent = isError ? colors.error : UbaaTheme.warning(colors);
    final buttonStyle = TextButton.styleFrom(
      visualDensity: VisualDensity.compact,
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      minimumSize: const Size(0, 32),
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
    );
    final showDetails = uiErrorDetailsAction(context, error);
    final actions = <Widget>[
      if (showDetails != null)
        TextButton(
          style: buttonStyle,
          onPressed: showDetails,
          child: const Text('错误详情'),
        ),
      TextButton(
        style: buttonStyle,
        onPressed: banner.onAction,
        child: Text(banner.actionLabel),
      ),
    ];
    final messageText = Text(
      banner.message,
      style: theme.textTheme.bodySmall?.copyWith(
        color: colors.onSurface,
        height: 1.35,
      ),
    );
    return Padding(
      padding: UbaaTheme.pageInsets(context, top: 8, bottom: 4),
      child: Container(
        key: const Key('resource-status-banner'),
        decoration: BoxDecoration(
          color: Color.alphaBlend(
            accent.withValues(alpha: isDark ? 0.12 : 0.06),
            colors.surfaceContainerLow,
          ),
          borderRadius: BorderRadius.circular(UbaaTheme.controlRadius),
          border: Border.all(
            color: accent.withValues(alpha: isDark ? 0.30 : 0.22),
          ),
        ),
        child: LayoutBuilder(
          builder: (context, constraints) {
            final stackActions =
                (constraints.maxWidth < 400 && showDetails != null) ||
                MediaQuery.textScalerOf(context).scale(14) > 16;
            if (stackActions) {
              return Padding(
                padding: const EdgeInsets.fromLTRB(12, 10, 8, 6),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Padding(
                          padding: const EdgeInsets.only(top: 1),
                          child: Icon(banner.icon, size: 18, color: accent),
                        ),
                        const SizedBox(width: 10),
                        Expanded(child: messageText),
                      ],
                    ),
                    const SizedBox(height: 6),
                    Wrap(
                      alignment: WrapAlignment.end,
                      spacing: 4,
                      runSpacing: 4,
                      children: actions,
                    ),
                  ],
                ),
              );
            }
            return Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 6, 8),
              child: Row(
                children: [
                  Icon(banner.icon, size: 18, color: accent),
                  const SizedBox(width: 10),
                  Expanded(child: messageText),
                  ...actions,
                ],
              ),
            );
          },
        ),
      ),
    );
  }

  Widget _buildToolbar(BuildContext context) => Padding(
    padding: UbaaTheme.pageInsets(context, top: 12, bottom: 4),
    child: Row(
      children: [
        if (widget.searchHint case final hint?)
          Expanded(
            child: UiSearchField(
              fieldKey: const ValueKey<String>('resource-search-field'),
              controller: _searchController,
              hintText: hint,
              onChanged: _handleSearchChanged,
              onClear: _clearSearch,
            ),
          )
        else
          const Spacer(),
        if (widget.onOpenFilter case final openFilter?) ...[
          if (widget.searchHint != null) const SizedBox(width: 8),
          Badge(
            key: const ValueKey<String>('resource-filter-button'),
            isLabelVisible: widget.hasActiveFilter,
            label: widget.activeFilterCount == null
                ? null
                : Text('${widget.activeFilterCount}'),
            backgroundColor: Theme.of(context).colorScheme.primary,
            child: widget.hasActiveFilter
                ? IconButton.filledTonal(
                    style: IconButton.styleFrom(
                      fixedSize: const Size.square(UiSearchField.height),
                    ),
                    tooltip: '筛选（已生效）',
                    onPressed: openFilter,
                    icon: const Icon(Icons.tune),
                  )
                : IconButton.outlined(
                    style: IconButton.styleFrom(
                      fixedSize: const Size.square(UiSearchField.height),
                    ),
                    tooltip: '筛选',
                    onPressed: openFilter,
                    icon: const Icon(Icons.tune),
                  ),
          ),
        ],
      ],
    ),
  );

  Widget _buildFallback(
    BuildContext context,
    SlotState<ReadResult<T>> state,
    ReadResult<T>? result,
  ) {
    if (result == null) {
      if (!state.isBusy && state.issue != null) {
        return RefreshViewport(
          child: Center(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 560),
                child: FriendlyErrorCard(
                  error: state.issue!,
                  onRetry: widget.onRetry,
                  allowManualRetry: widget.allowManualRetry,
                ),
              ),
            ),
          ),
        );
      }
      return RefreshViewport(
        child: widget.loadingPlaceholder ?? const LoadingPlaceholder(),
      );
    }
    if (state.isBusy && result.evidence?.complete == false) {
      return RefreshViewport(
        child: widget.loadingPlaceholder ?? const LoadingPlaceholder(),
      );
    }
    return widget.emptyState ??
        RefreshViewport(
          child: UiStatePanel(
            icon: widget.emptyIcon,
            title: widget.emptyTitle,
            detail: widget.emptyMessage,
          ),
        );
  }
}

/// 提示存储空间不足或刷新已被替代，其他保存失败不影响已显示内容。
String? _cacheReadFailureText(CacheError failure) => switch (failure) {
  CacheError.capacity => '手机存储空间不足，本次内容未能保存。',
  CacheError.superseded => '本次刷新已被较新的请求替代。',
  _ => null,
};
