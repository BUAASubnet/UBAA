part of 'view.dart';

/// 云盘列表的错误、空状态与读取内容。
extension _BhpanContent on _BhpanViewState {
  Future<void> _readLocation(BhpanService service, int generation) async {
    var result = await service.read(_query);
    if (!_current(generation)) return;
    if (_query.view == BhpanReadView.personalRoot) {
      _baseDepth = 0;
      if (result.items.length == 1) {
        final root = result.items.single;
        _trail
          ..clear()
          ..add(root);
        _baseDepth = 1;
        _query = BhpanRead(BhpanReadView.directory, target: root.handle);
        result = await service.read(_query);
      }
    }
    if (_current(generation)) _update(() => _page = result);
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
    // 首次进入目录只留空白，进度显示在标题栏右上角。
    if (_page == null) return const LoadingPlaceholder();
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
}
