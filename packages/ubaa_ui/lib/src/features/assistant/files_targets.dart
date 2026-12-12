part of 'files.dart';

extension on _FilesState {
  bool _truncated(BhpanPage page) =>
      page.range == BhpanListRange.firstHundred && page.items.length >= 100;

  Future<BhpanPage> _pageOf(BhpanRead query) async {
    await _check();
    final page = await _drive.read(query);
    await _check();
    _bindRoute(page.route);
    return page;
  }

  void _matchName(String name) {
    if (!(_criteria?.matches({_Field.name: name}) ?? true)) {
      throw const AiException('名称与本次指定目标不一致，未执行。');
    }
  }

  Future<void> _validateItems() async {
    for (final check in _rechecks) {
      await check();
    }
    await _check();
  }

  /// 目录、回收站、收到的分享只接受本轮在线读取产生的句柄。
  void _track(BhpanRead query, BhpanItem expected) {
    if (_criteria == null) return;
    final manual = _manualTarget;
    _rechecks.add(() async {
      final page = await _pageOf(query);
      final names = page.items.where(
        (i) => i.scope == expected.scope && i.name == expected.name,
      );
      final rows = page.items.where((i) => i.handle == expected.handle);
      // 移动或复制后目录自身时间和大小会改变，仍须核对目录名、作用域及唯一句柄。
      final batchFolder = _criteria!.isBatch && expected.isFolder;
      if ((!manual && (names.length != 1 || _truncated(page))) ||
          rows.length != 1 ||
          rows.single.kind != expected.kind ||
          rows.single.scope != expected.scope ||
          rows.single.name != expected.name ||
          !batchFolder &&
              (rows.single.modifiedAt != expected.modifiedAt ||
                  rows.single.bytes != expected.bytes)) {
        throw const AiException('云盘目标已变化，未提交。');
      }
    });
  }

  Future<BhpanItem?> _namedFolder(String? name) async {
    if (name == null) return null;
    const query = BhpanRead(BhpanReadView.personalRoot);
    final roots = await _pageOf(query);
    final root = roots.items.singleOrNull;
    if (root == null || !root.isFolder || root.scope != BhpanScope.personal)
      throw const AiException('无法确定个人云盘根目录。');
    if (name == root.name || name == '根目录') {
      _track(query, root);
      return root;
    }
    final directory = BhpanRead(BhpanReadView.directory, target: root.handle);
    final entries = await _pageOf(directory);
    if (_truncated(entries)) throw const AiException('目录不完整，无法唯一核对文件夹。');
    final folder = entries.items
        .where(
          (i) => i.name == name && i.scope == BhpanScope.personal && i.isFolder,
        )
        .singleOrNull;
    if (folder != null) _track(directory, folder);
    return folder;
  }

  void _trackShare(BhpanShare expected) {
    if (_criteria == null) return;
    _rechecks.add(() async {
      await _check();
      final items = await _drive.shares();
      final item = items.where((s) => s.handle == expected.handle).singleOrNull;
      if (!_manualTarget &&
          items.where((s) => s.title == expected.title).length != 1)
        throw const AiException('无法核实唯一的分享，未执行。');
      if (item == null ||
          item.canUpdate != expected.canUpdate ||
          item.title != expected.title ||
          item.expiresAt != expected.expiresAt ||
          item.limitedTimes != expected.limitedTimes ||
          item.passwordRequired != expected.passwordRequired ||
          !listEquals(item.permissions, expected.permissions))
        throw const AiException('分享状态已变化，未提交。');
    });
  }
}
