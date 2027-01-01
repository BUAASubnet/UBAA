part of 'view.dart';

/// 云盘列表的错误、空状态与读取内容。
extension _BhpanContent on _BhpanViewState {
  Future<void> _readLocation(BhpanService service, int generation) async {
    var result = (await service.read(_query)).data;
    if (!_current(generation)) return;
    final cache = BhpanMemoryCache.of(service, scopeKey: widget.scopeKey);
    if (_query.view == BhpanReadView.personalRoot) {
      _baseDepth = 0;
      if (result.items.length == 1) {
        final root = result.items.single;
        cache.personalRoot = root;
        _trail
          ..clear()
          ..add(root);
        _baseDepth = 1;
        _query = BhpanRead(BhpanReadView.directory, target: root.handle);
        result = (await service.read(_query)).data;
        if (!_current(generation)) return;
        if (!_initialPathApplied && widget.initialPath.isNotEmpty) {
          _initialPathApplied = true;
          for (final segment in widget.initialPath) {
            final match = result.items
                .where((i) => i.isFolder && i.name == segment)
                .firstOrNull;
            if (match == null) break;
            _trail.add(match);
            _query = BhpanRead(BhpanReadView.directory, target: match.handle);
            result = (await service.read(_query)).data;
            if (!_current(generation)) return;
          }
        }
      } else {
        cache.personalRoot = null;
        _trail.clear();
      }
    }
    if (!_received) cache.putPage(_query, result);
    if (_current(generation)) {
      _update(() {
        _page = result;
        _pageFromCache = false;
        _selected.retainAll({for (final item in result.items) item.handle});
      });
    }
  }

  List<BhpanItem> _visibleItems() {
    final query = _filter.toLowerCase();
    final key = (_page, query, _sort, _ascending);
    if (_listingKey != key) {
      // 目录快照或筛选变化才重排，传输进度和选择状态复用展示结果。
      _listing = [
        for (final item in _page?.items ?? const <BhpanItem>[])
          if (query.isEmpty || item.name.toLowerCase().contains(query)) item,
      ]..sort(_compare);
      _listingKey = key;
    }
    return _listing;
  }

  Widget _errorPanel(Object error) {
    final diagnostic = error is UiError ? error : null;
    final code = diagnostic?.code;
    // 学校 SSO 会话过期时上游给的是「权限不足」码、认证类错误，按登录失效展示。
    final authExpired =
        error is UiError && error.kind == UbaaErrorKind.authentication;
    if (_received)
      return UiStatePanel(
        icon: Icons.link_off,
        title: '分享打开失败',
        error: diagnostic,
        detail: _message(error),
        action: '重新输入链接',
        onAction: _loading ? null : _receivedShare,
      );
    return switch (code) {
      _ when authExpired => UiStatePanel(
        icon: Icons.lock_outline,
        title: '云盘登录已失效',
        error: diagnostic,
        detail: _message(error),
        action: '重新登录云盘',
        onAction: _loading ? null : () => _load(reconnect: true, keep: true),
      ),
      UbaaErrorCode.authenticationRequired ||
      UbaaErrorCode.invalidCredentials => UiStatePanel(
        icon: Icons.lock_outline,
        title: '云盘登录已失效',
        error: diagnostic,
        detail: '重新登录后恢复当前目录',
        action: '重新登录云盘',
        onAction: _loading ? null : () => _load(reconnect: true, keep: true),
      ),
      UbaaErrorCode.permissionDenied => UiStatePanel(
        icon: Icons.block,
        title: '没有权限访问这里',
        error: diagnostic,
        detail: _message(error),
        action: '重试',
        onAction: _loading ? null : _refresh,
      ),
      UbaaErrorCode.networkError ||
      UbaaErrorCode.timeout ||
      UbaaErrorCode.upstreamUnavailable => UiStatePanel(
        icon: Icons.wifi_off,
        title: '暂时连不上云盘',
        error: diagnostic,
        detail: '请检查网络后重试',
        action: '重试',
        onAction: _loading ? null : _refresh,
      ),
      _ => UiStatePanel(
        icon: Icons.cloud_off_outlined,
        title: '文件夹读取失败',
        error: diagnostic,
        detail: _message(error),
        action: '重试',
        onAction: _loading ? null : _refresh,
      ),
    };
  }

  Widget _content(List<BhpanItem> items, bool selecting) {
    if (_error case final error? when _page == null || items.isEmpty)
      return PullToRefresh(
        onRefresh: _refresh,
        child: RefreshViewport(child: _errorPanel(error)),
      );
    // 外层已按宽屏补齐 (pagePadding - 16)，这里只留 16 水平边距以对齐全站页面边线。
    if (_page == null) {
      return const Padding(
        padding: EdgeInsets.fromLTRB(16, 8, 16, 16),
        child: LoadingPlaceholder(compact: true),
      );
    }
    if (items.isEmpty)
      return PullToRefresh(
        onRefresh: _refresh,
        child: RefreshViewport(
          child: _filter.isNotEmpty
              ? UiStatePanel(
                  icon: Icons.search_off,
                  title: '没有找到「$_filter」',
                  detail: '只搜索当前文件夹里的名称',
                )
              : UiStatePanel(
                  icon: Icons.folder_open_outlined,
                  title: '这个文件夹是空的',
                  action: _canUpload ? '上传文件' : null,
                  onAction: _canUpload ? _upload : null,
                ),
        ),
      );
    return PullToRefresh(
      onRefresh: _refresh,
      child: ListView.builder(
        key: ValueKey(
          jsonEncode([
            _base.view.name,
            _base.root.name,
            _base.link,
            for (final folder in _trail) [folder.name, folder.scope.name],
          ]),
        ),
        padding: EdgeInsets.only(bottom: selecting ? 16 : 96),
        itemCount: items.length + 1,
        itemBuilder: (c, index) => index == items.length
            ? _footer(items.length)
            : _row(items[index], selecting),
      ),
    );
  }

  Widget _sortButton() => PopupMenuButton<Object>(
    tooltip: '排序',
    icon: const Icon(Icons.sort),
    onSelected: (value) => _update(() {
      if (value is BhpanSortKey) {
        if (value != _sort) {
          _sort = value;
          // 时间和大小默认从新到旧、从大到小。
          _ascending = value == BhpanSortKey.name;
        }
      } else if (value is bool) {
        _ascending = value;
      }
    }),
    itemBuilder: (_) => [
      for (final (key, label) in const [
        (BhpanSortKey.name, '名称'),
        (BhpanSortKey.modified, '修改时间'),
        (BhpanSortKey.size, '大小'),
      ])
        CheckedPopupMenuItem<Object>(
          value: key,
          checked: _sort == key,
          child: Text(label),
        ),
      const PopupMenuDivider(),
      CheckedPopupMenuItem<Object>(
        value: true,
        checked: _ascending,
        child: Text(switch (_sort) {
          BhpanSortKey.name => 'A → Z',
          BhpanSortKey.modified => '从旧到新',
          BhpanSortKey.size => '从小到大',
        }),
      ),
      CheckedPopupMenuItem<Object>(
        value: false,
        checked: !_ascending,
        child: Text(switch (_sort) {
          BhpanSortKey.name => 'Z → A',
          BhpanSortKey.modified => '从新到旧',
          BhpanSortKey.size => '从大到小',
        }),
      ),
    ],
  );

  Widget _locationBar() => BhpanLocationBar(
    rootLabel: _rootLabel,
    rootIcon: _received
        ? Icons.move_to_inbox_outlined
        : bhpanLibraryIcons[_rootKind]!,
    names: [for (final f in _trail.skip(_baseDepth)) f.name],
    enabled: !_busy || _canBrowse,
    onPlaces: _places,
    onRoot: _goRoot,
    onIndex: (index) => _goTo(index + _baseDepth),
    actions: [
      IconButton(
        tooltip: '搜索',
        isSelected: _searchVisible,
        onPressed: () => _searchVisible ? _update(_clearSearch) : _openSearch(),
        icon: const Icon(Icons.search),
      ),
      _sortButton(),
      if (!uiIsTouchPlatform(context) && !UiUtilitySyncScope.hasScope(context))
        IconButton(
          tooltip: '刷新',
          onPressed: _busy ? null : _refresh,
          icon: const Icon(Icons.refresh),
        ),
    ],
  );

  Future<void> _runGlobalSearch({bool append = false}) async {
    final service = _service;
    final keyword = _filter.trim();
    if (service == null || keyword.isEmpty) {
      _update(() {
        _searchResult = null;
        _searchError = null;
        _searchingGlobal = false;
        _loadingMoreSearch = false;
      });
      return;
    }
    final existing = _searchResult;
    final start = append && existing != null ? existing.next : 0;
    final gen = ++_searchGeneration;
    _update(() {
      if (append) {
        _loadingMoreSearch = true;
      } else {
        _searchingGlobal = true;
        _searchResult = null;
      }
      _searchError = null;
    });
    try {
      final result = await service.search(keyword, start: start, rows: 50);
      if (!mounted || gen != _searchGeneration) return;
      _update(() {
        _searchResult = append && existing != null
            ? BhpanSearchResult(
                hits: [...existing.hits, ...result.hits],
                totalHits: result.totalHits,
                next: result.next,
              )
            : result;
      });
    } on Object catch (error) {
      if (!mounted || gen != _searchGeneration) return;
      _update(() => _searchError = error);
    } finally {
      if (mounted && gen == _searchGeneration) {
        _update(() {
          _searchingGlobal = false;
          _loadingMoreSearch = false;
        });
      }
    }
  }

  Widget _quotaBar(BuildContext context) {
    final quota = _quota;
    if (quota == null || _received || _rootKind != BhpanRootKind.personal) {
      return const SizedBox.shrink();
    }
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final total = quota.allocatedBytes;
    final used = quota.usedBytes;
    final ratio = total > 0 ? (used / total).clamp(0.0, 1.0) : 0.0;
    final high = ratio >= 0.9;
    return Padding(
      key: const ValueKey('bhpan-quota-bar'),
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
      child: Row(
        children: [
          Expanded(
            child: ClipRRect(
              borderRadius: BorderRadius.circular(999),
              child: LinearProgressIndicator(
                value: total > 0 ? ratio : null,
                minHeight: 4,
                backgroundColor: colors.surfaceContainerHighest,
                color: high ? colors.error : colors.primary,
              ),
            ),
          ),
          const SizedBox(width: 10),
          Text(
            total > 0
                ? '${formatByteSize(used)} / ${formatByteSize(total)}'
                : '已用 ${formatByteSize(used)}',
            style: theme.textTheme.labelSmall?.copyWith(
              color: high ? colors.error : colors.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }

  Widget _globalSearchContent(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    if (_filter.trim().isEmpty) {
      return const UiStatePanel(
        icon: Icons.search,
        title: '输入关键词搜索全云盘',
        detail: '按回车或点击搜索按钮开始跨目录查找',
      );
    }
    if (_searchingGlobal && _searchResult == null) {
      return const Padding(
        padding: EdgeInsets.fromLTRB(16, 8, 16, 16),
        child: LoadingPlaceholder(compact: true),
      );
    }
    if (_searchError case final error? when _searchResult == null) {
      return UiStatePanel(
        icon: Icons.cloud_off_outlined,
        title: '全云盘搜索失败',
        detail: error is UiError ? error.message : '请检查网络后重试',
        error: error is UiError ? error : null,
        action: '重试',
        onAction: () => unawaited(_runGlobalSearch()),
      );
    }
    final result = _searchResult;
    if (result == null) {
      return UiStatePanel(
        icon: Icons.search,
        title: '按回车或点击「搜索」开始查找',
        detail: '将在全云盘范围内搜索「${_filter.trim()}」',
      );
    }
    if (result.hits.isEmpty) {
      return UiStatePanel(
        icon: Icons.search_off,
        title: '全云盘没有找到「${_filter.trim()}」',
      );
    }
    final hasMore = result.hits.length < result.totalHits;
    return ListView.builder(
      key: const ValueKey('bhpan-global-search-results'),
      padding: const EdgeInsets.only(bottom: 32),
      itemCount: result.hits.length + 2,
      itemBuilder: (context, index) {
        if (index == 0) {
          return Padding(
            padding: const EdgeInsets.fromLTRB(16, 2, 16, 6),
            child: Text(
              '全云盘共找到 ${result.totalHits} 项',
              style: theme.textTheme.labelMedium?.copyWith(
                color: colors.onSurfaceVariant,
              ),
            ),
          );
        }
        if (index == result.hits.length + 1) {
          return Padding(
            padding: const EdgeInsets.symmetric(vertical: 16),
            child: Column(
              children: [
                if (hasMore)
                  TextButton.icon(
                    key: const ValueKey('bhpan-search-load-more'),
                    onPressed: _loadingMoreSearch
                        ? null
                        : () => unawaited(_runGlobalSearch(append: true)),
                    icon: _loadingMoreSearch
                        ? const LoadingGlyph(dimension: 16)
                        : const Icon(Icons.expand_more),
                    label: Text(_loadingMoreSearch ? '正在加载…' : '加载更多'),
                  ),
                Text(
                  '已显示 ${result.hits.length} / ${result.totalHits} 项',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: colors.outline,
                  ),
                ),
              ],
            ),
          );
        }
        final hit = result.hits[index - 1];
        final item = hit.item;
        final meta = [
          bhpanItemMeta(item),
          if (hit.parentPath != null && hit.parentPath!.trim().isNotEmpty)
            hit.parentPath!.trim(),
        ].where((s) => s.isNotEmpty).join(' · ');
        return BhpanItemTile(
          item: item,
          meta: meta,
          selecting: false,
          selected: false,
          enabled: !_busy,
          onTap: () => item.isFolder ? _open(item) : _tapFile(item),
          onLongPress: () {},
          onMore: () async {
            final action = await bhpanActionSheet(
              context,
              item: item,
              actions: _actionsForItem(item),
              enabled: _actionEnabled,
              location: hit.parentPath ?? _locationText,
              boundary: _dialogScope,
            );
            if (action != null && mounted) await _action(action, item);
          },
        );
      },
    );
  }

  Widget _buildBody(
    List<BhpanItem> items,
    List<BhpanItem> all,
    bool selecting,
  ) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      _locationBar(),
      _quotaBar(context),
      if (_searchVisible)
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
                    child: UiSearchField(
                      controller: _search,
                      focusNode: _searchFocus,
                      hintText: _globalSearch ? '搜索全云盘文件' : '在此文件夹中搜索',
                      clearTooltip: '清除',
                      onChanged: (v) => _update(() {
                        _filter = v;
                        if (!_globalSearch) _searchResult = null;
                      }),
                      onSubmitted: (_) {
                        if (_globalSearch) unawaited(_runGlobalSearch());
                      },
                    ),
                  ),
                  if (_globalSearch) ...[
                    const SizedBox(width: 6),
                    FilledButton.tonal(
                      key: const ValueKey('bhpan-search-submit'),
                      onPressed: _filter.trim().isEmpty || _searchingGlobal
                          ? null
                          : () => unawaited(_runGlobalSearch()),
                      child: const Text('搜索'),
                    ),
                  ],
                ],
              ),
              if (!_received) ...[
                const SizedBox(height: 6),
                Wrap(
                  spacing: 8,
                  children: [
                    ChoiceChip(
                      key: const ValueKey('bhpan-search-scope-folder'),
                      label: const Text('当前文件夹'),
                      selected: !_globalSearch,
                      onSelected: (selected) {
                        if (selected && _globalSearch) {
                          _update(() {
                            _globalSearch = false;
                            _searchResult = null;
                            _searchError = null;
                          });
                        }
                      },
                    ),
                    ChoiceChip(
                      key: const ValueKey('bhpan-search-scope-all'),
                      label: const Text('全云盘搜索'),
                      selected: _globalSearch,
                      onSelected: (selected) {
                        if (selected && !_globalSearch) {
                          _update(() {
                            _globalSearch = true;
                            _searchResult = null;
                            _searchError = null;
                          });
                          if (_filter.trim().isNotEmpty) {
                            unawaited(_runGlobalSearch());
                          }
                        }
                      },
                    ),
                  ],
                ),
              ],
            ],
          ),
        ),
      ListenableBuilder(
        listenable: _transfer,
        builder: (_, _) => switch (_transfer.progress) {
          final progress? => BhpanProgressTile(
            progress: progress,
            label: _transfer.label,
            upload: _transfer.upload,
            onCancel: _transfer.cancel,
            onClose: _transfer.dismiss,
          ),
          null => const SizedBox.shrink(),
        },
      ),
      if (_batchResults case final results?)
        BhpanBatchResults(
          results: results,
          onClose: () => _update(() => _batchResults = null),
        ),
      Expanded(
        child: _searchVisible && _globalSearch
            ? _globalSearchContent(context)
            : UiPageTransition(
                pageKey: (
                  _rootKind,
                  _received,
                  _trail.length <= _baseDepth
                      ? null
                      : _trail.lastOrNull?.handle,
                ),
                order: (_trail.length - _baseDepth).clamp(0, _trail.length),
                lane: (_rootKind, _received),
                onBack:
                    uiIsTouchPlatform(context) &&
                        _hasInnerBack &&
                        (_canBrowse || !_busy)
                    ? () => _handleBack()
                    : null,
                child: _content(items, selecting),
              ),
      ),
      if (selecting)
        BhpanSelectionBar(
          count: _selected.length,
          allSelected: _selected.length == all.length,
          actions: _received
              ? const [BhpanAction.download]
              : const [
                  BhpanAction.download,
                  BhpanAction.move,
                  BhpanAction.copy,
                  BhpanAction.recycle,
                ],
          enabled: (a) => a == BhpanAction.download ? !_busy : _writable,
          onClear: () => _update(_selected.clear),
          onToggleAll: () => _update(() {
            if (_selected.length == all.length) {
              _selected.clear();
            } else {
              _selected.addAll(all.map((i) => i.handle));
            }
          }),
          onAction: _batch,
        ),
    ],
  );

  Widget _footer(int count) => Column(
    children: [
      if (_error case final error?) _errorPanel(error),
      Padding(
        padding: const EdgeInsets.symmetric(vertical: 16),
        child: Text(
          _filter.isNotEmpty ? '找到 $count 项' : '共 $count 项',
          textAlign: TextAlign.center,
          style: Theme.of(context).textTheme.bodySmall?.copyWith(
            color: Theme.of(context).colorScheme.outline,
          ),
        ),
      ),
    ],
  );

  Widget _row(BhpanItem item, bool selecting) {
    void toggle() => _update(() {
      if (!_selected.remove(item.handle)) _selected.add(item.handle);
    });
    return BhpanItemTile(
      item: item,
      selecting: selecting,
      selected: _selected.contains(item.handle),
      enabled: _canBrowse,
      onTap: selecting
          ? toggle
          : () => item.isFolder ? _open(item) : _tapFile(item),
      onLongPress: toggle,
      onMore: () async {
        final action = await bhpanActionSheet(
          context,
          item: item,
          actions: _actionsForItem(item),
          enabled: _actionEnabled,
          location: _locationText,
          boundary: _dialogScope,
        );
        if (action != null && mounted) await _action(action, item);
      },
    );
  }
}
