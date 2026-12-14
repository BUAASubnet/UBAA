part of 'domain_host.dart';

typedef _Action = BridgeFilesAction;
const _fileOps = {
  _Action.download: [
    _Op.bhpanDownload,
    _Op.courseDownload,
    _Op.spocAttachmentDownload,
    _Op.scanSave,
  ],
  _Action.downloadSubmission: [_Op.spocSubmissionDownload],
  _Action.submitAssignment: [_Op.spocSubmit],
  _Action.preview: [_Op.bhpanPreview, _Op.scanPreview, _Op.printPreview],
  _Action.open: [_Op.bhpanPreview, _Op.scanPreview, _Op.printPreview],
  _Action.rename: [_Op.bhpanRename],
  _Action.move: [_Op.bhpanMove],
  _Action.copy: [_Op.bhpanCopy],
  _Action.recycle: [_Op.bhpanRecycle],
  _Action.restore: [_Op.bhpanRestore],
  _Action.deleteForever: [_Op.bhpanDeleteForever],
  _Action.createShare: [_Op.bhpanCreateShare],
  _Action.updateShare: [_Op.bhpanUpdateShare],
  _Action.cancelShare: [_Op.bhpanCancelShare],
  _Action.copyLink: [_Op.bhpanCopyLink],
  _Action.printCancel: [_Op.printDelete],
  _Action.deleteScan: [_Op.scanDelete],
  _Action.exportPpt: [_Op.classroomPptExport],
};

extension AgentFilesAdapter on AgentDomainHost {
  Future<BridgeFileEntry> _fresh(BridgeFileEntry entry, _Valid valid) async {
    final reader = DomainReader(store, client, valid, owner!)..force = true;
    final rows = await reader.entries(entry.view, entry, true);
    if (reader.stale ||
        !entry.available ||
        entry.id.isEmpty ||
        rows.where((row) => row == entry).length != 1 ||
        !await valid())
      _changed();
    return entry;
  }

  AiFileReference _reference(BridgeFileEntry entry) =>
      (id: entry.id, parent: entry.parent, title: entry.name);
  List<_Op> _operations(BridgeFileEntry entry) => switch (entry.view) {
    _View.directory => [
      _Op.bhpanDownload,
      _Op.bhpanPreview,
      _Op.bhpanRename,
      _Op.bhpanCopy,
      _Op.bhpanMove,
      _Op.bhpanRecycle,
      _Op.bhpanCreateShare,
    ],
    _View.trash => [_Op.bhpanRestore, _Op.bhpanDeleteForever],
    _View.shares => [
      _Op.bhpanUpdateShare,
      _Op.bhpanCancelShare,
      _Op.bhpanCopyLink,
    ],
    _View.documents => [_Op.printPreview, _Op.printDelete],
    _View.scans => [_Op.scanSave, _Op.scanPreview, _Op.scanDelete],
    _View.courses => entry.folder ? [] : [_Op.courseDownload],
    _View.assignments => [
      _Op.spocAttachmentDownload,
      _Op.spocSubmissionDownload,
      _Op.spocSubmit,
    ],
    _View.classroom => entry.folder ? [] : [_Op.classroomPptExport],
  };
  Future<AgentActionForm> _file(
    BridgeFilesRequest request,
    _Valid valid,
  ) async {
    final action = request.action!;
    final target = request.target == null
        ? null
        : await _fresh(request.target!, valid);
    final destination = request.destination == null
        ? null
        : await _fresh(request.destination!, valid);
    final operation = _fileOps[action]
        ?.where((op) => target != null && _operations(target).contains(op))
        .singleOrNull;
    const independent = {
      _Action.upload: AiFileKind.bhpanUpload,
      _Action.createFolder: AiFileKind.bhpanCreateFolder,
      _Action.printSubmit: AiFileKind.printUpload,
      _Action.saveReceived: AiFileKind.bhpanSaveReceived,
      _Action.downloadReceived: AiFileKind.bhpanDownloadReceived,
    };
    final kind =
        independent[action] ??
        (operation == null
            ? _changed()
            : AiFileKind.values.byName(operation.name));
    final file = target == null || operation == null
        ? null
        : _reference(target);
    final folder = destination ?? (operation == null ? target : null);
    if (folder != null && (folder.view != _View.directory || !folder.folder)) {
      _changed();
    }
    final key = target == null ? kind.name : fileKey(target);
    if (action == _Action.copy || action == _Action.move) {
      final parent = _reference(destination ?? _changed());
      if (file == null ||
          file.id == parent.id ||
          action == _Action.move && file.parent == parent.id) {
        _changed();
      }
      return _relocate(request, file, parent, valid);
    }
    final handoff = ui.files ?? _changed();
    Future<_State> run(Future<bool> Function(String)? confirm) async {
      final result = await handoff(
        kind,
        valid,
        criteria: AiBusinessCriteria(
          reference: file ?? (folder == null ? null : _reference(folder)),
          courseFolderId: target?.directory,
          folder:
              folder?.name ?? (action == _Action.createFolder ? '根目录' : null),
          newName: request.name,
          confirmPrepared: confirm,
        ),
      );
      if (result.outcome == AiFileOutcome.completed &&
          const {
            _Action.printCancel,
            _Action.deleteScan,
            _Action.cancelShare,
          }.contains(action)) {
        return _checkRemoval(request);
      }
      return switch (result.outcome) {
        AiFileOutcome.completed => _State.verified,
        AiFileOutcome.unknown ||
        AiFileOutcome.partial ||
        AiFileOutcome.handoff => _State.unknown,
        AiFileOutcome.cancelled ||
        AiFileOutcome.failed ||
        AiFileOutcome.skipped => _State.rejected,
      };
    }

    final title = target?.name ?? kind.label;
    if (const {
      _Action.download,
      _Action.preview,
      _Action.open,
      _Action.exportPpt,
      _Action.copyLink,
      _Action.downloadReceived,
    }.contains(action)) {
      return AgentActionForm(key, 'local', title, kind.label, () => run(null));
    }
    return prepareInteractiveAction(key, title, run);
  }

  AgentActionForm _relocate(
    BridgeFilesRequest request,
    AiFileReference file,
    AiFileReference parent,
    _Valid valid,
  ) {
    final copy = request.action == _Action.copy;
    final key = fileKey(request.target!);
    if (request.target!.route != request.destination!.route) _changed();
    late final AgentActionForm prepared;
    prepared = AgentActionForm(
      key,
      request.target!.route!,
      file.title,
      '${copy ? "复制" : "移动"}到「${parent.title}」',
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
    }.contains(request.action))
      return _State.unknown;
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

  Future<BridgeAgentReply> _detail(
    BridgeFilesRequest request,
    _Valid valid,
  ) async {
    final target = await _fresh(request.target!, valid);
    final file = _reference(target);
    if (target.folder) _changed();
    if (target.view == _View.assignments) {
      final result = await _job(valid).read(SpocDetailKey(file.id));
      final data =
          verifiedSpocDetail(result, file.parent, file.id) ?? _changed();
      return _body(data.contentPlainText ?? '', [
        ?data.attachment?.fileName,
        ?data.submittedFile?.fileName,
      ]);
    }
    if (!RegExp(
      r'\.(txt|md|csv)$',
      caseSensitive: false,
    ).hasMatch(file.title)) {
      _changed();
    }
    final temp = await Directory.systemTemp.createTemp('ubaa-agent-');
    try {
      final path = File('${temp.path}/body');
      if (_operations(target).contains(_Op.courseDownload)) {
        final service = client.spocFiles ?? _changed();
        final entries = await service.courseFiles(
          file.parent,
          folderId: target.directory,
        );
        final item =
            entries.data
                .where(
                  (row) =>
                      row.id == file.id &&
                      row.name == file.title &&
                      row.downloadAllowed &&
                      !row.isFolder,
                )
                .singleOrNull ??
            _changed();
        if (!await valid()) _changed();
        await service.downloadCourseFile(item, path.path);
      } else if (_operations(target).contains(_Op.bhpanDownload)) {
        final drive = client.bhpan ?? _changed();
        final transfer = drive.createTransfer();
        try {
          await drive.download(
            [file.id],
            file.title,
            path.path,
            false,
            transfer,
          );
        } finally {
          transfer.dispose();
        }
      } else {
        _changed();
      }
      if (!await valid() || await path.length() > 1024 * 1024) _changed();
      return _body(await path.readAsString(), const []);
    } finally {
      await temp.delete(recursive: true);
    }
  }

  BridgeAgentReply _body(String text, List<String> names) => BridgeAgentReply(
    kind: BridgeAgentReplyKind.read,
    detail: BridgeAgentDetail(body: text, attachments: names, stale: false),
  );
}
