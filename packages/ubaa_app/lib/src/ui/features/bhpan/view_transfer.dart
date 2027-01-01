part of 'view.dart';

/// 上传与下载：共用传输卡片，账号或位置变化后旧任务不得继续交付。
extension _BhpanTransfers on _BhpanViewState {
  Future<void> Function() _track(
    BhpanTransferTask transfer, {
    required String label,
    required bool upload,
  }) {
    _transfer.start(
      transfer,
      label: label,
      upload: upload,
      cancelOnPollError: true,
      onPollError: (error) {
        if (mounted) _notifyError(error);
      },
    );
    return () => _transfer.poll(transfer);
  }

  /// 传输结束后停止轮询；完成或取消的卡片稍后自动收起，失败与待核对保留。
  void _finishTrack(BhpanTransferTask? task) =>
      _transfer.finish(task, autoHideAfter: const Duration(seconds: 3));

  bool _isUploadNameConflict(Object error) {
    if (error is UiError && error.code == UbaaErrorCode.operationConflict) {
      return true;
    }
    final text = error is UiError ? error.message : error.toString();
    return text.contains('同名') ||
        text.contains('已存在') ||
        text.toLowerCase().contains('conflict');
  }

  Future<void> _uploadWithPolicy(
    BhpanService service,
    BhpanItem parent,
    BhpanLocalFile source,
    BhpanDupPolicy policy,
    int generation,
  ) async {
    final transfer = service.createTransfer();
    final refresh = _track(transfer, label: source.name, upload: true);
    _update(() => _working = true);
    try {
      await service.uploadWithPolicy(
        parent: parent.handle,
        path: source.path,
        name: source.name,
        policy: policy,
        transfer: transfer,
      );
      BhpanMemoryCache.of(service).clearPages();
      await refresh();
      _transfer.complete(
        const BhpanTransferProgress(
          phase: BhpanTransferPhase.completed,
          bytes: 0,
          total: 0,
        ),
        expected: transfer,
      );
      if (_current(generation)) {
        _notify('上传成功', UbaaFeedbackKind.success);
        await _load(keep: true);
      }
    } finally {
      transfer.cancel();
      _finishTrack(transfer);
      transfer.dispose();
      if (mounted) _update(() => _working = false);
    }
  }

  Future<void> _uploadSelectingPolicy() async {
    final service = _service, pick = widget.access.pickFile;
    if (service == null ||
        pick == null ||
        _trail.isEmpty ||
        !_trail.last.isFolder ||
        _trail.last.scope == BhpanScope.recycle) {
      return;
    }
    final generation = _generation, parent = _trail.last;
    BhpanLocalFile? selected;
    try {
      final source = await pick();
      selected = source;
      if (!_current(generation) || source == null) return;
      final policy = await bhpanUploadPolicyDialog(
        context,
        scope: _scope,
        fileName: source.name,
      );
      if (policy == null || !_current(generation)) return;
      await _uploadWithPolicy(service, parent, source, policy, generation);
    } on Object catch (error) {
      if (_current(generation) &&
          _isUploadNameConflict(error) &&
          selected != null) {
        final retryPolicy = await bhpanUploadPolicyDialog(
          context,
          scope: _scope,
          fileName: selected.name,
          isConflictRetry: true,
        );
        if (retryPolicy != null && _current(generation)) {
          try {
            await _uploadWithPolicy(
              service,
              parent,
              selected,
              retryPolicy,
              generation,
            );
          } on Object catch (retryError) {
            if (_current(generation)) _notifyError(retryError);
          }
        }
      } else if (mounted && identical(service, _service)) {
        _notifyError(error);
      }
    } finally {
      try {
        await selected?.release();
      } on Object catch (error) {
        if (_current(generation)) _notifyError(error);
      }
    }
  }

  /// 上传文件：个人文档库先试秒传；云端没有相同文件时再准备普通上传，
  /// 普通上传支持同名冲突策略选择与冲突后一键「自动重命名重试」或「覆盖上传」。
  Future<void> _upload() async {
    final service = _service, pick = widget.access.pickFile;
    if (service == null ||
        pick == null ||
        _trail.isEmpty ||
        !_trail.last.isFolder ||
        _trail.last.scope == BhpanScope.recycle)
      return;
    final generation = _generation, parent = _trail.last;
    BhpanTransferTask? task;
    BhpanLocalFile? selected;
    Future<void> Function()? refresh;
    try {
      final source = await pick();
      selected = source;
      if (!_current(generation) || source == null) return;
      var note = '上传到「${parent.name}」。';
      if (_tryFastUpload) {
        final fast = service.createTransfer();
        task = fast;
        try {
          final result = await _mutate(
            BhpanMutation(
              BhpanMutationKind.uploadFast,
              target: parent.handle,
              source: source,
              transfer: fast,
            ),
            BhpanWriteStyle(
              onConfirmed: () =>
                  refresh = _track(fast, label: source.name, upload: true),
            ),
            true,
          );
          await refresh?.call();
          // 用户在秒传确认框取消，或秒传已有结果，都不再继续。
          if (result != null ||
              (await fast.progress()).phase != BhpanTransferPhase.blocked)
            return;
        } on Object catch (error) {
          await refresh?.call();
          final phase = (await fast.progress()).phase;
          if (phase != BhpanTransferPhase.blocked) {
            if (_current(generation)) _notifyError(error);
            return;
          }
        } finally {
          fast.cancel();
          if (!identical(task, fast)) fast.dispose();
        }
        if (!_current(generation)) return;
        note = '云端没有相同的文件，需要完整上传文件内容到「${parent.name}」。';
      }
      final transfer = service.createTransfer();
      task = transfer;
      // 同一个控制柄贯穿准备、确认和提交；仅在用户确认后才展示进度卡片与轮询。
      final result = await _mutate(
        BhpanMutation(
          BhpanMutationKind.upload,
          target: parent.handle,
          source: source,
          transfer: transfer,
        ),
        BhpanWriteStyle(
          note: note,
          onConfirmed: () =>
              refresh = _track(transfer, label: source.name, upload: true),
        ),
        true,
      );
      await refresh?.call();
      if (result != null &&
          !result.success &&
          _isUploadNameConflict(result.message) &&
          _current(generation)) {
        final policy = await bhpanUploadPolicyDialog(
          context,
          scope: _scope,
          fileName: source.name,
          isConflictRetry: true,
        );
        if (policy != null && _current(generation)) {
          await _uploadWithPolicy(service, parent, source, policy, generation);
        }
      }
    } on Object catch (error) {
      if (_current(generation) &&
          _isUploadNameConflict(error) &&
          selected != null) {
        final policy = await bhpanUploadPolicyDialog(
          context,
          scope: _scope,
          fileName: selected.name,
          isConflictRetry: true,
        );
        if (policy != null && _current(generation)) {
          try {
            await _uploadWithPolicy(
              service,
              parent,
              selected,
              policy,
              generation,
            );
          } on Object catch (retryError) {
            if (_current(generation)) _notifyError(retryError);
          }
        }
      } else if (mounted && identical(service, _service)) {
        _notifyError(error);
      }
    } finally {
      try {
        await selected?.release();
      } on Object catch (error) {
        if (_current(generation)) _notifyError(error);
      }
      task?.cancel();
      await refresh?.call();
      if (_transfer.isTracking(task) &&
          _transfer.progress?.phase == BhpanTransferPhase.awaitingConfirmation)
        _transfer.dismiss();
      _finishTrack(task);
      task?.dispose();
    }
  }

  /// [preview] 为 true 时下载到宿主给出的临时位置并调起系统预览。
  Future<void> _download(List<BhpanItem> items, {bool preview = false}) async {
    final service = _service,
        pick = preview ? widget.access.previewFile : widget.access.pickDownload;
    if (service == null ||
        pick == null ||
        items.isEmpty ||
        _working ||
        widget.connecting ||
        _page == null)
      return;
    final generation = _generation, activity = Object();
    final batch = items.length != 1 || items.single.isFolder;
    final name = items.length == 1
        ? sanitizeFileName(items.single.name, fallback: '云盘下载')
        : '云盘下载';
    final suggested = batch ? '$name.zip' : name;
    BhpanDownloadDestination? destination;
    BhpanTransferTask? task;
    Future<void> Function()? refresh;
    var platformDelivery = true;
    _update(() {
      _working = true;
      _mutationActivity = activity;
    });
    try {
      destination = await pick(
        suggested,
        () => _current(generation) && identical(service, _service),
      );
      if (destination == null || !_current(generation)) return;
      platformDelivery = false;
      final transfer = service.createTransfer();
      task = transfer;
      refresh = _track(
        transfer,
        label: preview ? '正在打开 $suggested' : suggested,
        upload: false,
      );
      final receipt = await service.download(
        items.map((item) => item.handle).toList(),
        name,
        destination.path,
        destination.overwrite,
        transfer,
      );
      if (!_current(generation)) return;
      platformDelivery = true;
      await destination.deliver(
        () => _current(generation) && identical(service, _service),
      );
      platformDelivery = false;
      await refresh();
      if (_current(generation)) {
        if (!preview)
          _notify(
            '已保存 $suggested（${formatByteSize(receipt.bytes)}）',
            UbaaFeedbackKind.success,
          );
        _transfer.complete(
          BhpanTransferProgress(
            phase: BhpanTransferPhase.completed,
            bytes: receipt.bytes,
            total: receipt.bytes,
          ),
          expected: task,
        );
      }
    } on Object catch (error, stackTrace) {
      if (_current(generation) && identical(service, _service)) {
        final record = widget.access.recordDeliveryFailure;
        final safe =
            platformDelivery &&
                record != null &&
                (error is! UiError || error.issueId == null)
            ? record(service, error, stackTrace)
            : error;
        _notifyError(safe);
      }
    } finally {
      task?.cancel();
      if (_transfer.isTracking(task) &&
          _transfer.progress?.phase != BhpanTransferPhase.completed)
        await refresh?.call();
      _finishTrack(task);
      task?.dispose();
      try {
        await destination?.discard();
      } on Object catch (error) {
        if (_current(generation)) _notifyError(error);
      }
      if (mounted && identical(_mutationActivity, activity))
        _update(() {
          _working = false;
          _mutationActivity = null;
        });
    }
  }
}
