part of 'files.dart';

extension _DriveTasks on _FilesState {
  BhpanService get _drive => _files.bhpanService!;
  Map<AiFileKind, _Task> _driveTasks() => {
    if (_files.onPickBhpanDownload != null)
      AiFileKind.bhpanDownload: () async => _criteria?.isBatch == true
          ? _batchDrive(null)
          : _download((await _driveItem()).item),
    if (_files.onPreviewBhpanFile != null)
      AiFileKind.bhpanPreview: () async =>
          _download((await _driveItem(preview: true)).item, preview: true),
    if (_access.write != null) ...{
      if (_files.onPickBhpanFile != null) AiFileKind.bhpanUpload: _upload,
      AiFileKind.bhpanCreateFolder: _create,
      AiFileKind.bhpanRename: _rename,
      AiFileKind.bhpanMove: () => _relocate(move: true),
      AiFileKind.bhpanCopy: () => _relocate(move: false),
      AiFileKind.bhpanRecycle: _recycle,
      AiFileKind.bhpanRestore: () => _trash(restore: true),
      AiFileKind.bhpanDeleteForever: () => _trash(restore: false),
      AiFileKind.bhpanCreateShare: _share,
      AiFileKind.bhpanUpdateShare: () => _editShare(cancel: false),
      AiFileKind.bhpanCancelShare: () => _editShare(cancel: true),
      AiFileKind.bhpanSaveReceived: () => _received(save: true),
    },
    AiFileKind.bhpanCopyLink: _copyLink,
    if (_files.onPickBhpanDownload != null)
      AiFileKind.bhpanDownloadReceived: () => _received(save: false),
  };

  String _itemDetail(BhpanItem item) => [
    item.isFolder ? '文件夹' : '文件',
    if (item.bytes case final bytes?) bhpanBytes(bytes),
    if (item.modifiedAt case final time?) bhpanDate(time),
  ].join(' · ');

  Future<BhpanItem> _folder(
    String title, {
    BhpanItem? exclude,
    String? disabled,
    bool personal = false,
  }) async {
    if (_criteria case AiBusinessCriteria(
      reference: final ref?,
      folder: final folder?,
      confirmPrepared: != null,
    )) {
      final query = BhpanRead(BhpanReadView.directory, target: ref.parent);
      final entries = await _pageOf(query);
      final item = entries.items
          .where(
            (row) =>
                row.handle == ref.id &&
                row.name == folder &&
                row.isFolder &&
                row.scope == BhpanScope.personal,
          )
          .singleOrNull;
      if (item == null) throw _changed;
      _track(query, item);
      return item;
    }
    final name = personal || exclude != null
        ? _criteria?.destination
        : _criteria?.folder;
    final named = await _namedFolder(name);
    if (named != null) {
      if (named.handle == disabled || named.handle == exclude?.handle)
        throw const AiException('目标文件夹不可用。');
      return named;
    }
    if (!mounted) throw _changed;
    final folder = await _required(
      !personal && exclude == null
          ? bhpanSourceFolder(
              context,
              _drive,
              scope: widget.scope,
              title: title,
            )
          : bhpanDestination(
              context,
              _drive,
              scope: widget.scope,
              title: title,
              action: '选择此文件夹',
              exclude: {if (exclude != null) exclude.handle},
              disabledTarget: disabled,
            ),
    );
    if (!folder.isFolder ||
        folder.scope != BhpanScope.personal ||
        (name != null && folder.name != name)) {
      throw const AiException('请选择自己的文件夹。');
    }
    return folder;
  }

  Future<({BhpanItem item, String parent})> _driveItem({
    bool preview = false,
  }) async {
    final ref = _criteria?.reference;
    final parent = ref == null || _criteria?.folder != null
        ? await _folder('$_operation · 选择所在文件夹')
        : null;
    if (ref != null &&
        (ref.parent.isEmpty || parent != null && parent.handle != ref.parent)) {
      throw const AiException('原文件所在目录已变化，未执行。');
    }
    final handle = parent?.handle ?? ref!.parent;
    final query = BhpanRead(BhpanReadView.directory, target: handle);
    final page = await _pageOf(query);
    final item = await _choose(
      '$_operation · ${parent?.name ?? '原目录'}',
      page.items.where(
        (i) =>
            i.scope == BhpanScope.personal && (!preview || bhpanPreviewable(i)),
      ),
      (i) => i.name,
      detail: _itemDetail,
      requireSelection:
          page.range == BhpanListRange.firstHundred &&
              page.items.length >= 100 ||
          _criteria?.terms.isEmpty == true,
    );
    _track(query, item);
    return (item: item, parent: handle);
  }

  Future<_Receipt> _mutate(BhpanMutation request, String summary) async {
    final kind = request.kind;
    final inline = widget._proposal != null;
    if (inline) {
      final (title, action, _) = bhpanConfirmText(kind);
      await _confirm(
        title,
        [summary, ?bhpanConsequence(kind)].join('\n'),
        action,
      );
      if (!mounted) throw _changed;
    }
    final result = await runBhpanWriteFlow(
      context: context,
      request: request,
      generation: widget.scope,
      isCurrent: _current,
      style: BhpanWriteStyle(summary: summary, confirmed: inline),
      execute: (mutation) async {
        await _validateItems();
        return _dispatch(() => _access.write!(mutation));
      },
    );
    if (result == null) return _cancelled;
    if (!result.success) return _failure(result.issue);
    if (result.operation != WriteOperation.bhpan ||
        result.bhpanReceipt == null) {
      return _uncertainReceipt;
    }
    final share = result.bhpanReceipt?.share;
    if (share != null &&
        kind == BhpanMutationKind.createShare &&
        _current() &&
        mounted) {
      await bhpanShowShareLink(
        context,
        service: _drive,
        share: share,
        boundary: (child) =>
            UiScopeBoundary(generation: widget.scope, child: child),
        isCurrent: _current,
      );
    }
    return _result(
      bhpanDoneText(kind),
      '${bhpanDoneText(kind)}：${result.bhpanReceipt?.item?.name ?? share?.title ?? summary}',
    );
  }

  Future<String> _name(String title, {String initial = ''}) async {
    final name =
        _criteria?.newName ??
        (await _required(
          bhpanText(
            context,
            scope: widget.scope,
            title: title,
            label: '名称',
            initial: initial,
            action: '继续',
          ),
        )).trim();
    if (name.trim().isEmpty ||
        name == '.' ||
        name == '..' ||
        RegExp(r'[\\/\r\n]').hasMatch(name)) {
      throw const AiException('请输入单个名称，不要填写路径。');
    }
    return name;
  }

  Future<_Receipt> _create() async {
    final parent = await _folder('新建文件夹 · 选择位置');
    final name = await _name('新建文件夹');
    _matchName(name);
    return _mutate(
      BhpanMutation(
        BhpanMutationKind.createFolder,
        target: parent.handle,
        name: name,
      ),
      '在「${parent.name}」中新建「$name」',
    );
  }

  Future<_Receipt> _rename() async {
    final item = (await _driveItem()).item;
    final name = await _name('重命名', initial: item.name);
    if (name == item.name)
      return _result('名称未变更。', null, AiFileOutcome.skipped);
    return _mutate(
      BhpanMutation(BhpanMutationKind.rename, target: item.handle, name: name),
      '「${item.name}」改为「$name」',
    );
  }

  Future<_Receipt> _relocate({required bool move}) async {
    if (_criteria?.isBatch == true)
      return _batchDrive(
        move ? BhpanMutationKind.move : BhpanMutationKind.copy,
      );
    final selected = await _driveItem();
    final item = selected.item;
    final destination = await _folder(
      '${move ? '移动' : '复制'}「${item.name}」到…',
      exclude: item,
      disabled: move ? selected.parent : null,
    );
    return _mutate(
      BhpanMutation(
        move ? BhpanMutationKind.move : BhpanMutationKind.copy,
        target: item.handle,
        destination: destination.handle,
      ),
      '「${item.name}」到「${destination.name}」',
    );
  }

  Future<_Receipt> _recycle() async {
    final item = (await _driveItem()).item;
    return _mutate(
      BhpanMutation(BhpanMutationKind.recycle, target: item.handle),
      '${item.name} · ${_itemDetail(item)}',
    );
  }

  Future<_Receipt> _trash({required bool restore}) async {
    const query = BhpanRead(BhpanReadView.recycle);
    final page = await _pageOf(query);
    final item = await _choose(
      '$_operation · 回收站前 100 项',
      page.items.where((i) => i.scope == BhpanScope.recycle),
      (i) => i.name,
      detail: _itemDetail,
      requireSelection:
          page.range == BhpanListRange.firstHundred &&
              page.items.length >= 100 ||
          _criteria?.terms.isEmpty == true,
    );
    _track(query, item);
    return _mutate(
      BhpanMutation(
        restore ? BhpanMutationKind.restore : BhpanMutationKind.deleteForever,
        target: item.handle,
      ),
      '${item.name} · ${_itemDetail(item)}',
    );
  }

  Future<_Receipt> _upload() async {
    final folder = await _folder('上传到云盘 · 选择位置');
    final source = await _files.onPickBhpanFile!();
    if (source == null) return _cancelled;
    try {
      await _check();
      _matchName(source.name);
      final transfer = _transfer = _drive.createTransfer();
      return await _mutate(
        BhpanMutation(
          BhpanMutationKind.upload,
          target: folder.handle,
          source: source,
          transfer: transfer,
        ),
        '上传「${source.name}」到「${folder.name}」',
      );
    } finally {
      _transfer?.dispose();
      _transfer = null;
      await _release(source.release);
    }
  }

  Future<_Receipt> _download(
    BhpanItem item, {
    bool preview = false,
    List<BhpanItem>? batch,
  }) async {
    final pick = preview
        ? _files.onPreviewBhpanFile!
        : _files.onPickBhpanDownload!;
    final base = batch != null && batch.length > 1
        ? '云盘下载'
        : item.name.replaceAll(RegExp(r'[\\/\r\n]'), '_').trim();
    final name = base.isEmpty ? '云盘下载' : base;
    final suggested = item.isFolder || batch != null && batch.length > 1
        ? '$name.zip'
        : name;
    final destination = await pick(suggested, _current);
    if (destination == null) return _cancelled;
    try {
      await _validateItems();
      final transfer = _transfer = _drive.createTransfer();
      final receipt = await _drive.download(
        [
          for (final selected in batch ?? [item]) selected.handle,
        ],
        name,
        destination.path,
        destination.overwrite,
        transfer,
      );
      await _check();
      if (batch != null && batch.length > 1 && !receipt.batch) {
        return _batchReceipt([
          for (final i in batch) (i.name, BhpanBatchStatus.unknown),
        ]);
      }
      await destination.deliver(_current);
      await _check();
      if (batch != null)
        return _batchReceipt([
          for (final i in batch) (i.name, BhpanBatchStatus.done),
        ]);
      return _result(
        preview ? '已打开云盘预览。' : '云盘文件已保存。',
        '${preview ? '已打开' : '已保存'} $suggested（${bhpanBytes(receipt.bytes)}）',
      );
    } finally {
      _transfer?.dispose();
      _transfer = null;
      await _release(destination.discard);
    }
  }

  Future<_Receipt> _share() async {
    final item = (await _driveItem()).item;
    if (!mounted) throw _changed;
    final settings = await _required(
      bhpanShareDialog(
        context,
        scope: widget.scope,
        title: item.name,
        isFolder: item.isFolder,
      ),
    );
    return _mutate(
      BhpanMutation(
        BhpanMutationKind.createShare,
        target: item.handle,
        settings: settings,
      ),
      '分享「${item.name}」为「${settings.title}」',
    );
  }

  Future<BhpanShare> _chooseShare({bool edit = false}) async => _choose(
    _operation!,
    (await _drive.shares()).where((s) => !edit || s.canUpdate),
    (s) => s.title,
    requireSelection: _criteria?.terms.isEmpty == true,
    detail: (s) => [
      s.passwordRequired ? '需提取码' : '无提取码',
      s.expiresAt == bhpanNeverExpires ? '永久有效' : s.expiresAt,
    ].join(' · '),
  );

  Future<_Receipt> _editShare({required bool cancel}) async {
    final share = await _chooseShare(edit: !cancel);
    _trackShare(share);
    if (cancel) {
      return _mutate(
        BhpanMutation(BhpanMutationKind.cancelShare, target: share.handle),
        share.title,
      );
    }
    if (!mounted) throw _changed;
    final settings = await _required(
      bhpanShareDialog(
        context,
        scope: widget.scope,
        title: share.title,
        existing: share,
      ),
    );
    return _mutate(
      BhpanMutation(
        BhpanMutationKind.updateShare,
        target: share.handle,
        settings: settings,
      ),
      '更新「${share.title}」为「${settings.title}」',
    );
  }

  Future<_Receipt> _copyLink() async {
    final share = await _chooseShare();
    _trackShare(share);
    await _validateItems();
    final link = await _drive.shareLink(share.handle);
    await _check();
    await Clipboard.setData(ClipboardData(text: link));
    return _result('已复制分享链接。', '已复制「${share.title}」的分享链接。');
  }

  Future<_Receipt> _received({required bool save}) async {
    final (link, password) = await _required(
      bhpanOpenShareDialog(context, scope: widget.scope),
    );
    // 由 Core 的分享协议校验来源和标识，只读取分享句柄，不打开用户输入的网址。
    final query = BhpanRead(
      BhpanReadView.receivedShare,
      link: link,
      password: password,
    );
    if (!save && _criteria?.isBatch == true)
      return _batchDrive(null, received: query);
    final page = await _pageOf(query);
    final item = await _choose(
      _operation!,
      page.items.where((i) => i.scope == BhpanScope.receivedShare),
      (i) => i.name,
      detail: _itemDetail,
      requireSelection:
          page.range == BhpanListRange.firstHundred &&
              page.items.length >= 100 ||
          _criteria?.terms.isEmpty == true,
    );
    _track(query, item);
    if (!save) return _download(item);
    final folder = await _folder('转存「${item.name}」到…', personal: true);
    return _mutate(
      BhpanMutation(
        BhpanMutationKind.copy,
        target: item.handle,
        destination: folder.handle,
      ),
      '转存「${item.name}」到「${folder.name}」',
    );
  }
}
