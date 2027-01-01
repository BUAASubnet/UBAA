import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import '../../shared/loading.dart';
import 'package:ubaa_app/domain.dart';
import 'chrome.dart';
import 'selection.dart';
import 'sheets.dart';
import 'write_flow.dart';
import '../../shared/dialogs/scope_boundary.dart';
import '../../shared/feedback.dart';
import '../../shared/refresh.dart';
import '../../common/state_panel.dart';

/// 回收站独立页面：支持完整分页加载、保留策略展示、自动重命名还原与永久删除。
class BhpanRecyclePage extends StatefulWidget {
  const BhpanRecyclePage({
    super.key,
    required this.service,
    required this.runWrite,
    required this.scope,
    this.onChanged,
  });
  final BhpanService service;
  final BhpanWriteRunner? runWrite;
  final ValueListenable<int> scope;
  final VoidCallback? onChanged;
  @override
  State<BhpanRecyclePage> createState() => _BhpanRecyclePageState();
}

class _BhpanRecyclePageState extends State<BhpanRecyclePage> {
  static const _pageSize = 100;

  List<BhpanItem>? _items;
  bool _hasMore = false;
  int _nextStart = 0;
  BhpanRecycleRetention? _retention;
  Object? _error;
  bool _loading = false, _loadingMore = false, _working = false;
  int _generation = 0;
  final _selected = <String>{};
  List<(String, BhpanBatchStatus)>? _results;

  bool get _writable => widget.runWrite != null && !_working && !_loading;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
    unawaited(_loadRetention());
  }

  @override
  void dispose() {
    _generation++;
    super.dispose();
  }

  bool _current(int generation) => mounted && generation == _generation;
  Widget _boundary(Widget child) =>
      UiScopeBoundary(generation: widget.scope, child: child);

  Future<void> _loadRetention() async {
    try {
      final retention = await widget.service.recycleRetention();
      if (mounted) setState(() => _retention = retention);
    } on Object {
      // 保留期为补充信息，失败不阻塞回收站主列表。
    }
  }

  String _retentionBannerText() {
    final retention = _retention;
    if (retention == null) {
      return '永久删除的文件无法找回，请先确认不再需要。';
    }
    if (retention.days == -1) {
      return '永久保留，手动清空前持续占用空间。永久删除的文件无法找回。';
    }
    return '回收站文件保留 ${retention.days} 天后自动清理。永久删除的文件无法找回。';
  }

  Future<void> _load() async {
    final generation = ++_generation;
    setState(() {
      _loading = true;
      _error = null;
      _selected.clear();
    });
    try {
      final page = await widget.service.recycleListPage(0, _pageSize);
      if (_current(generation)) {
        setState(() {
          _items = List.of(page.items);
          _hasMore = page.hasMore;
          _nextStart = page.start + page.items.length;
        });
      }
    } on Object catch (e) {
      if (_current(generation)) setState(() => _error = e);
    } finally {
      if (_current(generation)) setState(() => _loading = false);
    }
  }

  Future<void> _loadMore() async {
    if (_loadingMore || !_hasMore || _loading) return;
    final generation = _generation;
    setState(() => _loadingMore = true);
    try {
      final page = await widget.service.recycleListPage(_nextStart, _pageSize);
      if (_current(generation)) {
        setState(() {
          _items = [...?_items, ...page.items];
          _hasMore = page.hasMore;
          _nextStart = page.start + page.items.length;
        });
      }
    } on Object catch (e) {
      if (_current(generation)) {
        UbaaFeedback.show(
          context,
          e is UiError ? e.message : '加载更多失败，请重试',
          error: e is UiError ? e : null,
          kind: UbaaFeedbackKind.error,
        );
      }
    } finally {
      if (_current(generation)) setState(() => _loadingMore = false);
    }
  }

  Future<ActionResult?> _run(
    BhpanAction action,
    BhpanItem item, [
    BhpanWriteStyle style = const BhpanWriteStyle(),
  ]) async {
    final run = widget.runWrite;
    if (run == null || _working) return null;
    final generation = _generation;
    setState(() => _working = true);
    try {
      final result = await run(
        BhpanMutation(
          action == BhpanAction.restore
              ? BhpanMutationKind.restore
              : BhpanMutationKind.deleteForever,
          target: item.handle,
        ),
        style,
      );
      if (result != null && result.success) widget.onChanged?.call();
      if (!_current(generation) || result == null) return result;
      if (action == BhpanAction.restore &&
          !result.success &&
          _isConflictMessage(result.message)) {
        final rename = await _askRenameRestore(item);
        if (rename && _current(generation)) {
          await _restoreRename(item);
        }
        return result;
      }
      bhpanShowOutcome(
        context,
        action == BhpanAction.restore
            ? BhpanMutationKind.restore
            : BhpanMutationKind.deleteForever,
        result,
      );
      return result;
    } on Object catch (e) {
      if (_current(generation)) {
        if (action == BhpanAction.restore && _isConflictError(e)) {
          final rename = await _askRenameRestore(item);
          if (rename && _current(generation)) {
            await _restoreRename(item);
          }
          return null;
        }
        UbaaFeedback.show(
          context,
          e is UiError ? e.message : '操作失败，请检查网络后重试',
          error: e is UiError ? e : null,
          kind: UbaaFeedbackKind.error,
        );
      }
      return null;
    } finally {
      if (mounted) setState(() => _working = false);
    }
  }

  bool _isConflictError(Object e) =>
      (e is UiError && e.code == UbaaErrorCode.operationConflict) ||
      _isConflictMessage(e is UiError ? e.message : e.toString());

  bool _isConflictMessage(String? msg) {
    if (msg == null) return false;
    return msg.contains('同名') ||
        msg.contains('已存在') ||
        msg.toLowerCase().contains('conflict');
  }

  Future<bool> _askRenameRestore(BhpanItem item) async =>
      await showDialog<bool>(
        context: context,
        builder: (context) => _boundary(
          AlertDialog(
            title: const Text('还原位置存在同名文件'),
            content: Text('原目录已存在「${item.name}」，是否自动重命名并还原？'),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: const Text('取消'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(context, true),
                child: const Text('自动重命名并还原'),
              ),
            ],
          ),
        ),
      ) ==
      true;

  Future<void> _restoreRename(BhpanItem item) async {
    final generation = _generation;
    setState(() => _working = true);
    try {
      await widget.service.restoreWithPolicy(
        item.handle,
        BhpanDupPolicy.rename,
      );
      widget.onChanged?.call();
      if (_current(generation)) {
        UbaaFeedback.show(
          context,
          '已自动重命名并还原「${item.name}」',
          kind: UbaaFeedbackKind.success,
        );
        await _reload();
      }
    } on Object catch (e) {
      if (_current(generation)) {
        UbaaFeedback.show(
          context,
          e is UiError ? e.message : '自动重命名还原失败，请重试',
          error: e is UiError ? e : null,
          kind: UbaaFeedbackKind.error,
        );
      }
    } finally {
      if (mounted) setState(() => _working = false);
    }
  }

  Future<void> _single(BhpanAction action, BhpanItem item) async {
    if (action == BhpanAction.details) {
      await showBhpanDetails(
        context,
        item: item,
        location: '回收站',
        boundary: _boundary,
      );
      return;
    }
    if (action == BhpanAction.restoreRename) {
      await _restoreRename(item);
      return;
    }
    final result = await _run(action, item);
    if (mounted && result != null) await _reload();
  }

  Future<void> _reload() async {
    final generation = _generation;
    try {
      final page = await widget.service.recycleListPage(0, _pageSize);
      if (_current(generation)) {
        setState(() {
          _items = List.of(page.items);
          _hasMore = page.hasMore;
          _nextStart = page.start + page.items.length;
        });
      }
    } on Object catch (_) {
      // 回读失败时保留当前列表，用户可下拉重试。
    }
  }

  Future<void> _batch(BhpanAction action) async {
    final items =
        _items?.where((i) => _selected.contains(i.handle)).toList() ??
        const <BhpanItem>[];
    if (items.isEmpty ||
        !await bhpanConfirmBatch(
          context,
          kind: action == BhpanAction.restore
              ? BhpanMutationKind.restore
              : BhpanMutationKind.deleteForever,
          items: items,
          boundary: _boundary,
        ) ||
        !mounted)
      return;
    setState(() => _results = null);
    final results = await bhpanRunBatch(
      items,
      (item) => _run(action, item, const BhpanWriteStyle(confirmed: true)),
      isCurrent: () => mounted,
    );
    if (!mounted || results == null) return;
    setState(() {
      _results = results;
      _selected.clear();
    });
    await _reload();
  }

  Future<void> _more(BhpanItem item) async {
    final action = await bhpanActionSheet(
      context,
      item: item,
      actions: const [
        BhpanAction.restore,
        BhpanAction.restoreRename,
        BhpanAction.details,
        BhpanAction.deleteForever,
      ],
      enabled: (a) => a == BhpanAction.details || _writable,
      location: '回收站',
      boundary: _boundary,
    );
    if (action != null && mounted) await _single(action, item);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final items = _items ?? const <BhpanItem>[];
    final selecting = _selected.isNotEmpty;
    Widget content;
    if (_error case final error?) {
      content = PullToRefresh(
        onRefresh: _load,
        child: RefreshViewport(
          child: UiStatePanel(
            icon: Icons.cloud_off_outlined,
            title: '回收站读取失败',
            detail: error is UiError ? error.message : '请检查网络后重试',
            error: error is UiError ? error : null,
            action: '重试',
            onAction: _loading ? null : _load,
          ),
        ),
      );
    } else if (_items == null) {
      content = const LoadingPlaceholder();
    } else if (items.isEmpty) {
      content = PullToRefresh(
        onRefresh: _load,
        child: const RefreshViewport(
          child: UiStatePanel(icon: Icons.delete_outline, title: '回收站是空的'),
        ),
      );
    } else {
      content = PullToRefresh(
        onRefresh: _reload,
        child: ListView.builder(
          padding: const EdgeInsets.only(bottom: 16),
          itemCount: items.length + 1,
          itemBuilder: (context, index) {
            if (index == items.length) {
              return Padding(
                padding: const EdgeInsets.symmetric(vertical: 16),
                child: Column(
                  children: [
                    if (_hasMore)
                      TextButton.icon(
                        key: const ValueKey('bhpan-recycle-load-more'),
                        onPressed: _loadingMore ? null : _loadMore,
                        icon: _loadingMore
                            ? const LoadingGlyph(dimension: 16)
                            : const Icon(Icons.expand_more),
                        label: Text(_loadingMore ? '正在加载…' : '加载更多'),
                      ),
                    Text(
                      _hasMore
                          ? '已加载 ${items.length} 项'
                          : '共 ${items.length} 项',
                      textAlign: TextAlign.center,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: colors.outline,
                      ),
                    ),
                  ],
                ),
              );
            }
            final item = items[index];
            void toggle() => setState(() {
              if (!_selected.remove(item.handle)) _selected.add(item.handle);
            });
            return BhpanItemTile(
              item: item,
              meta: bhpanItemMeta(item, datePrefix: '修改于 '),
              selecting: selecting,
              selected: _selected.contains(item.handle),
              enabled: !_working,
              onTap: selecting ? toggle : () => _more(item),
              onLongPress: toggle,
              onMore: () => _more(item),
            );
          },
        ),
      );
    }
    return Scaffold(
      appBar: AppBar(titleSpacing: 4, title: const Text('回收站')),
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
            child: Text(
              _retentionBannerText(),
              key: const ValueKey('bhpan-recycle-retention'),
              style: theme.textTheme.bodySmall?.copyWith(
                color: _retention?.days == -1
                    ? colors.onTertiaryContainer
                    : colors.onSurfaceVariant,
              ),
            ),
          ),
          if (_results case final results?)
            BhpanBatchResults(
              results: results,
              onClose: () => setState(() => _results = null),
            ),
          Expanded(child: content),
          if (selecting)
            BhpanSelectionBar(
              count: _selected.length,
              allSelected: _selected.length == items.length,
              actions: const [BhpanAction.restore, BhpanAction.deleteForever],
              enabled: (_) => _writable,
              onClear: () => setState(_selected.clear),
              onToggleAll: () => setState(() {
                if (_selected.length == items.length) {
                  _selected.clear();
                } else {
                  _selected.addAll(items.map((i) => i.handle));
                }
              }),
              onAction: _batch,
            ),
        ],
      ),
    );
  }
}
