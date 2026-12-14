part of 'files.dart';

extension _PrintTasks on _FilesState {
  CloudPrintService get _printer => _files.cloudPrintService!.service;
  bool _printCurrent() => _current() && _printer.isCurrent;

  Map<AiFileKind, _Task> _printTasks() => {
    if (_files.cloudPrintService!.pickFiles != null)
      AiFileKind.printUpload: _uploadPrint,
    if (_files.cloudPrintService!.pickFolder != null)
      AiFileKind.scanSave: () => _document(scans: true, save: true),
    AiFileKind.printPreview: () => _document(scans: false, preview: true),
    AiFileKind.scanPreview: () => _document(scans: true, preview: true),
    AiFileKind.printDelete: () => _document(scans: false),
    AiFileKind.scanDelete: () => _document(scans: true),
  };

  _Receipt _printResults(
    List<String> names,
    List<UiError?> results,
    String success,
  ) {
    if (names.length != results.length) return _uncertainReceipt;
    final statuses = [
      for (final issue in results)
        issue == null ? _result(success) : _failure(issue),
    ];
    return _result(
      statuses.map((s) => s.summary).toSet().join('；'),
      [
        for (final (index, name) in names.indexed)
          '$name：${statuses[index].detail}',
      ].join('\n'),
      statuses.any((s) => s.outcome == AiFileOutcome.unknown)
          ? AiFileOutcome.unknown
          : results.contains(null) && results.any((error) => error != null)
          ? AiFileOutcome.partial
          : results.any((error) => error != null)
          ? AiFileOutcome.failed
          : AiFileOutcome.completed,
    );
  }

  Future<_Receipt> _uploadPrint() async {
    if (!_printCurrent()) throw _changed;
    final sources = await _files.cloudPrintService!.pickFiles!();
    try {
      await _check();
      if (!mounted || !_printCurrent()) throw _changed;
      if (sources.isEmpty) return _cancelled;
      if (_criteria != null && sources.length != 1)
        throw const AiException('本次只能上传一份文档，未提交。');
      if (sources.length > 20) throw const AiException('一次最多上传 20 份文档。');
      for (final source in sources) {
        _matchName(source.name);
      }
      final options = await _required(
        showDialog<PrintOptions>(
          context: context,
          builder: (_) => UiScopeBoundary(
            generation: widget.scope,
            child: PrintUploadDialog(files: sources),
          ),
        ),
      );
      if (_criteria?.confirmPrepared != null) {
        await _confirm(
          '提交打印任务',
          '${sources.single.name} · ${options.copies} 份 · ${options.color ? "彩色" : "黑白"} · ${options.paper.name} · ${options.duplex.name} · ${options.from ?? 1} 至 ${options.to ?? "末页"}',
          '提交',
        );
      }
      final results = await _dispatch(() {
        if (!_printCurrent()) throw _changed;
        return _printer.upload(sources, options);
      });
      return _printResults(
        [for (final source in sources) source.name],
        results,
        '已加入待打印，请到设备取件',
      );
    } finally {
      for (final source in sources) {
        await _release(source.release);
      }
    }
  }

  Future<_Receipt> _document({
    required bool scans,
    bool save = false,
    bool preview = false,
  }) async {
    if (!_printCurrent()) throw _changed;
    final docs = await _printer.documents(scans: scans);
    if (!_printCurrent()) throw _changed;
    final entries = save && _criteria?.reference != null
        ? docs.map(PrintDocumentEntry.single)
        : printDocumentEntries(docs, scans: scans);
    final entry = await _choose(
      _operation!,
      entries.where(
        (e) => !e.expired && (!preview || scans || (e.first.pages ?? 0) > 0),
      ),
      (e) => e.name,
      facts: _printFacts,
      requireSelection: _criteria?.terms.isEmpty == true,
      detail: (e) {
        final doc = e.files.first;
        return [
          '${doc.date} ${doc.time}',
          if (e.files.length > 1) '${e.files.length} 份合并',
          if (!scans && doc.pages != null) '${doc.pages} 页',
        ].join(' · ');
      },
    );
    if (!_printCurrent()) throw _changed;
    if (preview) {
      if (!mounted) throw _changed;
      final access = _files.cloudPrintService!;
      await Navigator.of(context).push<void>(
        MaterialPageRoute(
          builder: (_) => UiScopeBoundary(
            generation: widget.scope,
            child: entry.preview(
              service: access.service,
              scans: scans,
              isCurrent: _printCurrent,
              previewPdf: access.previewPdf,
              renderPdf: access.renderPdf,
            ),
          ),
        ),
      );
      return _result('预览已关闭。');
    }
    final ids = [for (final doc in entry.files) doc.id];
    if (_criteria != null && ids.length != 1)
      throw const AiException('单项委托不能办理整组文档，请在云打印中选择。');
    if (!save) {
      if (ids.length > 20) throw const AiException('一次最多删除 20 份文档。');
      await _confirm(
        '确认$_operation？',
        entry.files.map((e) => '${e.name} · ${e.date} ${e.time}').join('\n'),
        '删除',
      );
      if (_criteria != null) {
        await _check();
        final latest =
            printDocumentEntries(
              await _printer.documents(scans: scans),
              scans: scans,
            ).where(
              (e) =>
                  !e.expired &&
                  (!_manualTarget || e.id == entry.id) &&
                  _criteria!.matches(_printFacts(e)),
            );
        if (latest.length != 1 ||
            latest.single.name != entry.name ||
            latest.single.id != entry.id ||
            !listEquals(ids, latest.single.files.map((e) => e.id).toList()))
          throw const AiException('文档已变化，未删除。');
      }
      final results = await _dispatch(() {
        if (!_printCurrent()) throw _changed;
        return _printer.delete(ids, scans: scans);
      });
      return _printResults(
        [for (final doc in entry.files) doc.name],
        results,
        '已删除',
      );
    }
    return _saveScan(entry.name, ids);
  }

  Future<_Receipt> _saveScan(String name, List<String> ids) async {
    final folder = await _files.cloudPrintService!.pickFolder!(_printCurrent);
    if (folder == null) return _cancelled;
    try {
      await _check();
      if (!_printCurrent()) throw _changed;
      final saved = await folder.saveFrom(name, (path) {
        if (!_printCurrent()) throw _changed;
        return ids.length == 1
            ? _printer.scanToFile(ids.single, path)
            : _printer.scanPdfToFile(ids, path);
      }, _printCurrent);
      return _result('扫描件已保存。', '扫描件已保存为 $saved');
    } finally {
      await _release(folder.close);
    }
  }
}

AiBusinessFacts _printFacts(PrintDocumentEntry entry) => {
  _Field.name: entry.name,
  if (!entry.merged) _Field.number: entry.id,
};
