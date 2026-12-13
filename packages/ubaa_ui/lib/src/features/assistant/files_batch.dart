part of 'files.dart';

extension _FileBatches on _FilesState {
  Future<void> _confirmBatch(
    String action,
    Iterable<String> names, {
    String? destination,
  }) => _confirm(
    '确认$action ${names.length} 项？',
    [
      if (destination != null) '目标文件夹：$destination',
      ...names,
      if (_criteria!.exclude.isNotEmpty) '已排除：${_criteria!.exclude.join('、')}',
    ].join('\n'),
    action,
  );

  _Receipt _batchReceipt(
    List<(String, BhpanBatchStatus)> entries, {
    bool cancelled = false,
  }) {
    final unknown = entries.any((e) => e.$2 == BhpanBatchStatus.unknown);
    final done = entries.where((e) => e.$2 == BhpanBatchStatus.done).length;
    final summary = '已完成 $done/${entries.length} 项。${unknown ? _unknown : ''}';
    return _result(
      summary,
      [
        summary,
        for (final (name, status) in entries) '$name：${status.label}',
      ].join('\n'),
      unknown
          ? AiFileOutcome.unknown
          : done == entries.length
          ? AiFileOutcome.completed
          : done > 0
          ? AiFileOutcome.partial
          : cancelled
          ? AiFileOutcome.cancelled
          : AiFileOutcome.failed,
    );
  }

  bool _incompleteBatch(BhpanPage page) =>
      _truncated(page) ||
      (_criteria!.batchAll && page.range == BhpanListRange.unknown);

  Future<ActionResult> _batchWrite(
    BhpanMutation mutation,
    BhpanItem item,
    BhpanRead query,
  ) async {
    await _validateItems();
    final now = await _pageOf(query);
    if (_incompleteBatch(now) || !_sameDriveItem(now, item))
      throw const AiException('目标已变化，未执行。');
    const unknown = UiError(
      code: UbaaErrorCode.outcomeUnknown,
      title: '结果未确认',
      message: _unknown,
    );
    ActionResult result;
    try {
      result = await _dispatch(
        () => _access.write!(mutation),
        batchHandle: item.handle,
      );
    } on UiError catch (error) {
      if (!_uncertain(error)) rethrow;
      throw unknown;
    }
    if (result.operation != WriteOperation.bhpan ||
        result.success && result.bhpanReceipt == null ||
        !result.success && _uncertain(result.issue))
      throw unknown;
    return result;
  }

  Future<_Receipt> _batchDrive(
    BhpanMutationKind? kind, {
    BhpanRead? received,
  }) async {
    final filter = _criteria!;
    if (filter.reference != null) throw const AiException('单条引用不能扩大为批量任务。');
    final parent = received == null
        ? await _folder('$_operation · 选择所在文件夹')
        : null;
    final query =
        received ?? BhpanRead(BhpanReadView.directory, target: parent!.handle);
    final page = await _pageOf(query);
    if (_incompleteBatch(page)) throw const AiException('目录不完整，请缩小范围后再办理。');
    final scope = received == null
        ? BhpanScope.personal
        : BhpanScope.receivedShare;
    final items = filter.batchTargets(
      // “全部文件”不包含文件夹。只有明确点名才允许把目录作为目标。
      page.items.where(
        (e) => e.scope == scope && (!filter.batchAll || !e.isFolder),
      ),
      (e) => {_Field.name: e.name},
    );
    if (items.isEmpty ||
        items.any((i) => i.handle.isEmpty || i.name.trim().isEmpty) ||
        items.map((i) => i.handle).toSet().length != items.length ||
        items.map((i) => i.name).toSet().length != items.length) {
      throw const AiException('未找到所有明确且唯一的目标，请核对目录和完整名称。');
    }
    if (kind == null) {
      await _confirmBatch('下载', items.map((i) => i.name));
      _rechecks.add(() async {
        final now = await _pageOf(query);
        if (_incompleteBatch(now) ||
            items.any((item) => !_sameDriveItem(now, item)))
          throw const AiException('下载目标已变化，未执行。');
      });
      return _download(items.first, batch: items);
    }
    final destination = await _folder(
      '$_operation · 选择目标文件夹',
      personal: true,
      disabled: kind == BhpanMutationKind.move ? parent?.handle : null,
    );
    if (items.any((e) => e.handle == destination.handle))
      throw const AiException('目标目录不能属于本次移动或复制的项目。');
    await _confirmBatch(
      kind == BhpanMutationKind.move ? '移动' : '复制',
      items.map((i) => i.name),
      destination: destination.name,
    );
    final results = await bhpanRunBatch(items, (item) async {
      try {
        return await _batchWrite(
          BhpanMutation(
            kind,
            target: item.handle,
            destination: destination.handle,
          ),
          item,
          query,
        );
      } on AiException {
        if (_sentHandles.contains(item.handle)) rethrow;
        return null;
      }
    }, isCurrent: _current);
    if (results == null) throw _changed;
    await _check();
    return _batchReceipt(results);
  }
}

bool _sameDriveItem(BhpanPage page, BhpanItem expected) {
  final item = page.items
      .where((i) => i.scope == expected.scope && i.name == expected.name)
      .singleOrNull;
  return item != null &&
      item.handle == expected.handle &&
      item.kind == expected.kind &&
      item.bytes == expected.bytes &&
      item.modifiedAt == expected.modifiedAt &&
      page.items.where((i) => i.handle == item.handle).length == 1;
}
