part of 'domain_host.dart';

typedef _Action = BridgeFilesAction;

extension AgentFilesAdapter on AgentDomainHost {
  Future<BridgeFileEntry> _fresh(BridgeFileEntry entry, _Valid valid) async {
    final rows = await entries(entry.view, entry);
    if (!entry.available ||
        entry.id.isEmpty ||
        rows.where((row) => row == entry).length != 1 ||
        !await valid()) {
      _changed();
    }
    return entry;
  }

  Future<BridgeFileEntry> _root() async {
    final page = await (client.bhpan ?? _changed()).read(
      const BhpanRead(BhpanReadView.personalRoot),
    );
    final root = page.items.singleOrNull ?? _changed();
    if (!root.isFolder ||
        root.scope != BhpanScope.personal ||
        root.handle.isEmpty) {
      _changed();
    }
    return BridgeFileEntry(
      id: root.handle,
      route: page.route.name,
      parent: '',
      name: '根目录',
      folder: true,
      kind: 'folder',
      view: _View.directory,
      available: true,
    );
  }

  Future<AgentActionForm> _file(
    BridgeFilesRequest request,
    _Valid valid,
  ) async {
    final action = request.action ?? _changed();
    final root = request.target == null && action == _Action.createFolder;
    final file = root
        ? await _root()
        : await _fresh(request.target ?? _changed(), valid);
    if (action == _Action.copy || action == _Action.move) {
      final parent = await _fresh(request.destination ?? _changed(), valid);
      if (file.view != _View.directory ||
          parent.view != _View.directory ||
          !parent.folder ||
          file.id == parent.id ||
          action == _Action.move && file.parent == parent.id) {
        _changed();
      }
      return _relocate(request, file, parent, valid);
    }
    if (action == _Action.printCancel || action == _Action.deleteScan) {
      return _removePrint(request, file, valid);
    }
    final (kind, effect) = _mutation(action, file, request.name);
    return AgentActionForm(
      fileKey(file),
      file.route ?? 'local',
      file.name,
      effect,
      () async {
        final fresh = root ? await _root() : await _fresh(file, valid);
        if (fresh != file || !await valid()) return _State.rejected;
        final job = _job(valid);
        await job.receipt(
          writes.bhpanWrite(
            BhpanMutation(kind, target: file.id, name: request.name),
          ),
        );
        if (job.outcome != AiPhase.applied || action != _Action.cancelShare) {
          return _status(job.outcome);
        }
        return _checkRemoval(request);
      },
    );
  }

  (BhpanMutationKind, String) _mutation(
    _Action action,
    BridgeFileEntry file,
    String? name,
  ) {
    if ((action == _Action.rename || action == _Action.createFolder) &&
        (name == null || name.trim().isEmpty)) {
      _changed();
    }
    return switch ((action, file.view)) {
      (_Action.createFolder, _View.directory) when file.folder => (
        BhpanMutationKind.createFolder,
        '在${file.name}新建$name',
      ),
      (_Action.rename, _View.directory) => (
        BhpanMutationKind.rename,
        '重命名为「$name」',
      ),
      (_Action.recycle, _View.directory) => (
        BhpanMutationKind.recycle,
        '移入回收站',
      ),
      (_Action.restore, _View.trash) => (BhpanMutationKind.restore, '从回收站恢复'),
      (_Action.deleteForever, _View.trash) => (
        BhpanMutationKind.deleteForever,
        '永久删除，无法恢复',
      ),
      (_Action.cancelShare, _View.shares) => (
        BhpanMutationKind.cancelShare,
        '取消分享，原链接将失效',
      ),
      _ => _changed(),
    };
  }

  AgentActionForm _removePrint(
    BridgeFilesRequest request,
    BridgeFileEntry file,
    _Valid valid,
  ) {
    final scans = request.action == _Action.deleteScan;
    if (file.view != (scans ? _View.scans : _View.documents)) _changed();
    return AgentActionForm(
      fileKey(file),
      'local',
      file.name,
      scans ? '永久删除扫描件' : '取消打印任务',
      () async {
        await _fresh(file, valid);
        final service = client.cloudPrint ?? _changed();
        if (!await valid() || !service.isCurrent) return _State.rejected;
        final errors = await service.delete([file.id], scans: scans);
        if (errors.length != 1 || errors.single != null || !await valid()) {
          return _State.unknown;
        }
        return _checkRemoval(request);
      },
    );
  }

  AgentActionForm _relocate(
    BridgeFilesRequest request,
    BridgeFileEntry file,
    BridgeFileEntry parent,
    _Valid valid,
  ) {
    final copy = request.action == _Action.copy;
    final key = fileKey(request.target!);
    if (request.target!.route != request.destination!.route) _changed();
    late final AgentActionForm prepared;
    prepared = AgentActionForm(
      key,
      request.target!.route!,
      file.name,
      '${copy ? "复制" : "移动"}到「${parent.name}」',
      () async {
        await _fresh(request.target!, valid);
        await _fresh(request.destination!, valid);
        if (!await valid()) return _State.rejected;
        final write = await writes.bhpanWrite(
          BhpanMutation(
            copy ? BhpanMutationKind.copy : BhpanMutationKind.move,
            target: file.id,
            destination: parent.id,
          ),
        );
        final job = _job(valid);
        await job.receipt(Future.value(write));
        if (!write.success) return _status(job.outcome);
        final item = write.bhpanReceipt?.item;
        if (item == null) return _State.unknown;
        final moved = BridgeMoveReceipt(handle: item.handle, name: item.name);
        prepared.moved = moved;
        return _checkMove(request, moved);
      },
    );
    return prepared;
  }

  Future<_State> _checkMove(
    BridgeFilesRequest request,
    BridgeMoveReceipt item,
  ) async {
    final destination = request.destination ?? _changed();
    final after = await (client.bhpan ?? _changed()).read(
      BhpanRead(BhpanReadView.directory, target: destination.id),
    );
    return after.route.name == destination.route &&
            after.items.any(
              (entry) => entry.handle == item.handle && entry.name == item.name,
            )
        ? _State.verified
        : _State.unknown;
  }

  Future<_State> _checkRemoval(BridgeFilesRequest request) async {
    if (request.moved case final moved?) return _checkMove(request, moved);
    if (!const {
      _Action.printCancel,
      _Action.deleteScan,
      _Action.cancelShare,
    }.contains(request.action)) {
      return _State.unknown;
    }
    final file = request.target;
    if (file == null) return _State.unknown;
    if (request.action == _Action.cancelShare) {
      final shares = await (client.bhpan ?? _changed()).shares();
      return shares.any((entry) => entry.handle == file.id)
          ? _State.unknown
          : _State.verified;
    }
    final service = client.cloudPrint ?? _changed();
    final docs = await service.documents(
      scans: request.action == _Action.deleteScan,
    );
    return service.isCurrent && !docs.any((doc) => doc.id == file.id)
        ? _State.verified
        : _State.unknown;
  }

  Future<List<BridgeFileEntry>> entries(
    BridgeFilesView view,
    BridgeFileEntry? target,
  ) async {
    switch (view) {
      case _View.documents:
      case _View.scans:
        final service = client.cloudPrint ?? _changed();
        final docs = await service.documents(scans: view == _View.scans);
        if (!service.isCurrent) _changed();
        return [
          for (final doc in docs)
            BridgeFileEntry(
              id: doc.id,
              parent: '',
              name: doc.name,
              folder: false,
              updatedAt: doc.date,
              kind: view == _View.scans ? 'scan' : 'document',
              view: view,
              available: !doc.expired,
            ),
        ];
      case _View.shares:
        final shares = await (client.bhpan ?? _changed()).shares();
        return [
          for (final share in shares)
            BridgeFileEntry(
              id: share.handle,
              parent: '',
              name: share.title,
              folder: false,
              kind: 'share',
              view: view,
              available: true,
            ),
        ];
      case _View.trash:
      case _View.directory:
        return _drive(view, target?.parent);
      case _View.assignments:
      case _View.courses:
      case _View.classroom:
        _changed();
    }
  }

  Future<List<BridgeFileEntry>> _drive(
    BridgeFilesView view,
    String? directory,
  ) async {
    final service = client.bhpan ?? _changed();
    final trash = view == _View.trash;
    var parent = directory ?? '';
    if (!trash && parent.isEmpty) _changed();
    final data = await service.read(
      trash
          ? const BhpanRead(BhpanReadView.recycle)
          : BhpanRead(BhpanReadView.directory, target: parent),
    );
    return [
      for (final item in data.items)
        if (item.scope == (trash ? BhpanScope.recycle : BhpanScope.personal))
          BridgeFileEntry(
            id: item.handle,
            route: data.route.name,
            parent: parent,
            name: item.name,
            folder: item.isFolder,
            kind: item.isFolder ? 'folder' : 'file',
            view: view,
            size: item.bytes?.toString(),
            updatedAt: item.modifiedAt?.toIso8601String(),
            available: true,
          ),
    ];
  }
}

String fileKey(BridgeFileEntry entry) =>
    '${entry.view.name}:${entry.parent}:${entry.id}';
