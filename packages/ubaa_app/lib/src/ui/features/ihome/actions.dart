part of 'view.dart';

extension _IhomeActions on _IhomeViewState {
  void _toggle(IhomeEntry entry) {
    if (_busy.contains(entry.appeal.id)) return;
    final key = _entryKey(entry);
    final opening = !_expanded.contains(key);
    _update(() {
      if (opening) {
        _expanded.add(key);
      } else {
        _expanded.remove(key);
      }
    });
    if (opening && !_details.containsKey(entry.appeal.id))
      unawaited(_readDetail(entry.appeal.id));
  }

  Future<void> _readDetail(int id) async {
    final service = widget.service;
    if (service == null ||
        widget.connecting ||
        _detailLoading.contains(id) ||
        _busy.contains(id))
      return;
    final revision = _revision, epoch = _epoch;
    _update(() {
      _detailLoading.add(id);
      _detailErrors.remove(id);
    });
    try {
      final value = await service.detail(id, mine: _scope == IhomeScope.mine);
      if (!mounted || epoch != _epoch || revision != _revision) return;
      _update(() {
        _details[id] = value;
        _uncertain.remove(id);
      });
    } on Object catch (error) {
      if (mounted && epoch == _epoch && revision == _revision)
        _update(() => _detailErrors[id] = _ihomeError(error, '详情读取失败，请重试'));
    } finally {
      if (mounted && epoch == _epoch && revision == _revision)
        _update(() => _detailLoading.remove(id));
    }
  }

  Future<void> _react(IhomeAppeal appeal, IhomeReaction reaction) async {
    final service = widget.service;
    final id = appeal.id;
    final current = reaction == IhomeReaction.follow
        ? appeal.isFollowed
        : appeal.isSupported;
    final detail = _details[id];
    final route = detail == null ? _route : detail.resolvedRoute;
    if (service == null ||
        widget.connecting ||
        route == null ||
        current == null ||
        _loading ||
        _busy.contains(id) ||
        _uncertain.contains(id) ||
        _detailLoading.contains(id))
      return;
    final epoch = _epoch;
    final enabled = !current;
    final label = reaction == IhomeReaction.follow
        ? '关注'
        : _config?.supportLabel ?? '支持';
    _update(() => _busy.add(id));
    try {
      final confirmed = await uiConfirmIrreversible(
        context,
        title: '${enabled ? '' : '取消'}$label',
        message: '确认${enabled ? '' : '取消'}$label这条诉求？',
        action: '确认',
        dismiss: enabled ? '取消' : '保留',
      );
      if (!confirmed || !mounted || widget.connecting || epoch != _epoch)
        return;
      _update(() {
        _detailErrors.remove(id);
        _submitting.add(id);
      });
      final result = await service.setReaction(id, reaction, enabled, route);
      if (result.resolvedRoute != route || result.data.id != id) {
        throw const UiError(
          code: UbaaErrorCode.outcomeUnknown,
          title: '结果未确认',
          message: '请刷新诉求详情后核对',
        );
      }
      if (mounted && epoch == _epoch) _update(() => _details[id] = result);
    } on Object catch (error) {
      if (!mounted || epoch != _epoch) return;
      final issue = _ihomeError(error, '结果未确认，请刷新详情后核对');
      final unknown =
          error is! UiError ||
          issue.action == UiErrorAction.verify ||
          issue.code == UbaaErrorCode.networkError ||
          issue.code == UbaaErrorCode.timeout;
      if (unknown && !widget.connecting) {
        try {
          final value = await service.detail(
            id,
            mine: _scope == IhomeScope.mine,
          );
          if (!mounted || epoch != _epoch) return;
          final actual = reaction == IhomeReaction.follow
              ? value.data.isFollowed
              : value.data.isSupported;
          if (value.resolvedRoute == route &&
              value.data.id == id &&
              actual == enabled) {
            _update(() => _details[id] = value);
            return;
          }
        } on Object {
          // 核对失败时保留提交现场，用户仍可手动刷新详情。
        }
      }
      if (!mounted || epoch != _epoch) return;
      _update(() {
        if (unknown) _uncertain.add(id);
        _detailErrors[id] = issue;
      });
    } finally {
      if (mounted && epoch == _epoch)
        _update(() {
          _busy.remove(id);
          _submitting.remove(id);
        });
    }
  }
}
