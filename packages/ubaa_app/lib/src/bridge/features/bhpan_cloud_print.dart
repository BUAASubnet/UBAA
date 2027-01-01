import 'dart:typed_data';

import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart'
    show PanicException;
import 'package:ubaa_bindings/ubaa_bindings.dart' hide PrintRecords;
import 'package:ubaa_app/domain.dart';

import '../../controller/error_mapper.dart' show UbaaErrorMapper;
import '../bridge_exceptions.dart';
import '../live_bridge_mappers.dart' show throwMappedBridgeError;
import '../support/mapping.dart' show bridgeMapError;

/// 北航云盘 Bridge 服务直连适配器（直接 `bhpanWrite` / `bhpanUpload`）。
final class LiveBhpanService implements BhpanService {
  const LiveBhpanService(this._client);

  final BridgeClient _client;

  Future<T> _run<T>(Future<T> Function() call) async {
    try {
      return await call();
    } on BridgeError catch (e, stack) {
      Error.throwWithStackTrace(
        UbaaErrorMapper.fromException(bridgeMapError(e)),
        stack,
      );
    } on PanicException catch (_, stack) {
      Error.throwWithStackTrace(
        UbaaErrorMapper.fromCode(UbaaErrorCode.internalError),
        stack,
      );
    }
  }

  @override
  BhpanTransferTask createTransfer() =>
      LiveBhpanTransferTask(_client, BridgeBhpanTransfer());

  @override
  Future<BhpanDownloadReceipt> download(
    List<String> handles,
    String name,
    String path,
    bool overwrite,
    BhpanTransferTask transfer,
  ) => _run(() async {
    if (transfer is! LiveBhpanTransferTask ||
        !identical(transfer.client, _client)) {
      throw const BackendException(UbaaErrorCode.invalidInput);
    }
    return _client.bhpanDownload(
      handles: handles,
      name: name,
      path: path,
      overwrite: overwrite,
      transfer: transfer.control,
    );
  });

  @override
  Future<BhpanDownloadPreparation> downloadPreparation(
    List<String> handles,
    String name,
  ) => _run(
    () => _client.bhpanDownloadPreparation(handles: handles, name: name),
  );

  @override
  Future<BhpanCapabilities> capabilities() => _run(_client.bhpanCapabilities);

  @override
  Future<void> login() => _run(_client.bhpanLogin);

  @override
  Future<void> recoverAuth() => _run(_client.bhpanRecoverAuth);

  @override
  Future<ReadResult<BhpanPage>> read(BhpanRead query) => _run(() async {
    final q = BridgeBhpanQuery(
      view: switch (query.view) {
        BhpanReadView.personalRoot => BridgeBhpanReadView.personalRoot,
        BhpanReadView.roots => BridgeBhpanReadView.roots,
        BhpanReadView.directory => BridgeBhpanReadView.completeList,
        BhpanReadView.recycle => BridgeBhpanReadView.recycle,
        BhpanReadView.receivedShare => BridgeBhpanReadView.openShare,
      },
      root: query.root,
      target: query.target,
      link: query.link,
      password: query.password,
    );
    final page = await _client.bhpanRead(query: q);
    return ReadResult(data: page, resolvedRoute: page.route);
  });

  @override
  Future<BhpanSize> size(String item) =>
      _run(() => _client.bhpanSize(item: item));

  @override
  Future<String> suggestName(String parent, String name) =>
      _run(() => _client.bhpanSuggestName(parent: parent, name: name));

  @override
  Future<List<BhpanShare>> shares({String? item}) => _run(
    () async => List.unmodifiable(await _client.bhpanShares(item: item)),
  );

  @override
  Future<BhpanShareDelivery> shareDelivery(String share) =>
      _run(() => _client.bhpanShareDelivery(share: share));

  @override
  Future<BhpanReceipt> execute(BhpanMutation request) => _run(() async {
    if (request.kind == BhpanMutationKind.uploadFast ||
        request.kind == BhpanMutationKind.upload) {
      final source = request.source;
      final transfer = request.transfer;
      if (source == null) {
        throw const BackendException(UbaaErrorCode.invalidInput);
      }
      final owned =
          transfer is LiveBhpanTransferTask &&
              identical(transfer.client, _client)
          ? transfer.control
          : BridgeBhpanTransfer();
      try {
        final uploadName = request.name?.trim().isNotEmpty == true
            ? request.name!.trim()
            : source.name;
        final receipt = await _client.bhpanUpload(
          parent: request.target,
          path: source.path,
          name: uploadName,
          transfer: owned,
        );
        return mapBhpanReceipt(receipt);
      } finally {
        if (!identical(
          transfer is LiveBhpanTransferTask ? transfer.control : null,
          owned,
        )) {
          owned.dispose();
        }
      }
    }
    final receipt = await _client.bhpanWrite(request: mapBhpanWrite(request));
    return mapBhpanReceipt(receipt);
  });

  @override
  Future<BhpanQuota> quota() => _run(_client.bhpanQuota);

  @override
  Future<BhpanQuota> docLibQuota(String rootHandle) =>
      _run(() => _client.bhpanDocLibQuota(rootHandle: rootHandle));

  @override
  Future<BhpanRecycleRetention> recycleRetention() =>
      _run(_client.bhpanRecycleRetention);

  @override
  Future<BhpanRecycleListPage> recycleListPage(int start, int limit) =>
      _run(() => _client.bhpanRecycleListPage(start: start, limit: limit));

  @override
  Future<BhpanSearchResult> search(
    String keyword, {
    String? scopeFolder,
    int start = 0,
    int rows = 50,
  }) => _run(
    () => _client.bhpanSearch(
      keyword: keyword,
      scopeFolder: scopeFolder,
      start: start,
      rows: rows,
    ),
  );

  @override
  Future<List<BhpanFileRevision>> fileRevisions(String fileHandle) => _run(
    () async => List.unmodifiable(
      await _client.bhpanFileRevisions(fileHandle: fileHandle),
    ),
  );

  @override
  Future<BhpanDownloadReceipt> downloadRevision({
    required String fileHandle,
    required String rev,
    required String destPath,
    required bool overwrite,
    required BhpanTransferTask transfer,
  }) => _run(() async {
    if (transfer is! LiveBhpanTransferTask ||
        !identical(transfer.client, _client)) {
      throw const BackendException(UbaaErrorCode.invalidInput);
    }
    return _client.bhpanDownloadRevision(
      fileHandle: fileHandle,
      rev: rev,
      destPath: destPath,
      overwrite: overwrite,
      transfer: transfer.control,
    );
  });

  @override
  Future<BhpanReceipt> uploadWithPolicy({
    required String parent,
    required String path,
    required String name,
    required BhpanDupPolicy policy,
    BhpanTransferTask? transfer,
  }) => _run(() async {
    final owned =
        transfer is LiveBhpanTransferTask && identical(transfer.client, _client)
        ? transfer.control
        : BridgeBhpanTransfer();
    try {
      final receipt = await _client.bhpanUploadWithPolicy(
        parent: parent,
        path: path,
        name: name,
        policy: policy,
        transfer: owned,
      );
      return mapBhpanReceipt(receipt);
    } finally {
      if (!identical(
        transfer is LiveBhpanTransferTask ? transfer.control : null,
        owned,
      )) {
        owned.dispose();
      }
    }
  });

  @override
  Future<BhpanReceipt> restoreWithPolicy(String item, BhpanDupPolicy policy) =>
      _run(() async {
        final receipt = await _client.bhpanWrite(
          request: BridgeBhpanWrite(
            kind: BridgeBhpanMutationKind.restoreWithPolicy,
            target: item,
            policy: policy,
          ),
        );
        return mapBhpanReceipt(receipt);
      });

  @override
  Future<BhpanReceipt> restoreRevision(String item, String rev) =>
      _run(() async {
        final receipt = await _client.bhpanWrite(
          request: BridgeBhpanWrite(
            kind: BridgeBhpanMutationKind.restoreRevision,
            target: item,
            rev: rev,
          ),
        );
        return mapBhpanReceipt(receipt);
      });
}

BridgeBhpanWrite mapBhpanWrite(BhpanMutation request) => BridgeBhpanWrite(
  kind: switch (request.kind) {
    BhpanMutationKind.createFolder => BridgeBhpanMutationKind.createFolder,
    BhpanMutationKind.rename => BridgeBhpanMutationKind.rename,
    BhpanMutationKind.move => BridgeBhpanMutationKind.move,
    BhpanMutationKind.copy => BridgeBhpanMutationKind.copy,
    BhpanMutationKind.recycle => BridgeBhpanMutationKind.recycle,
    BhpanMutationKind.restore => BridgeBhpanMutationKind.restore,
    BhpanMutationKind.deleteForever => BridgeBhpanMutationKind.deleteForever,
    BhpanMutationKind.createShare => BridgeBhpanMutationKind.createShare,
    BhpanMutationKind.updateShare => BridgeBhpanMutationKind.updateShare,
    BhpanMutationKind.cancelShare => BridgeBhpanMutationKind.cancelShare,
    BhpanMutationKind.uploadFast || BhpanMutationKind.upload =>
      throw const BackendException(UbaaErrorCode.invalidInput),
  },
  target: request.target,
  name: request.name,
  destination: request.destination,
  settings: request.settings == null
      ? null
      : BridgeBhpanShareSettings(
          title: request.settings!.title,
          expiresAt: request.settings!.expiresAt,
          password: request.settings!.password,
          keepPassword: request.settings!.keepPassword,
          limitedTimes: request.settings!.limitedTimes,
          permissions: request.settings!.permissions,
        ),
);

BhpanReceipt mapBhpanReceipt(BhpanWriteReceipt receipt) =>
    BhpanReceipt(item: receipt.item, share: receipt.share);

final class LiveBhpanTransferTask implements BhpanTransferTask {
  LiveBhpanTransferTask(this.client, this.control);

  final BridgeClient client;
  final BridgeBhpanTransfer control;
  bool _disposed = false;

  @override
  void cancel() {
    if (_disposed) return;
    control.cancel();
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    control.dispose();
  }

  @override
  Future<BhpanTransferProgress> progress() async {
    if (_disposed) {
      return const BhpanTransferProgress(
        phase: BhpanTransferPhase.cancelled,
        bytes: 0,
        total: 0,
      );
    }
    try {
      return control.progress();
    } on Object catch (error, stack) {
      throwMappedBridgeError(error, stack);
    }
  }
}

/// 云打印 Bridge 服务直连适配器。
final class LiveCloudPrintService implements CloudPrintService {
  const LiveCloudPrintService(this._client, {bool Function()? isCurrent})
    : _isCurrent = isCurrent;

  final BridgeClient _client;
  final bool Function()? _isCurrent;

  @override
  bool get isCurrent => _isCurrent?.call() ?? true;

  UiError _error(BridgeError error) =>
      UbaaErrorMapper.fromException(bridgeMapError(error));

  Future<T> _run<T>(Future<T> Function() run) async {
    try {
      return await run();
    } on BridgeError catch (error, stack) {
      Error.throwWithStackTrace(_error(error), stack);
    } on PanicException catch (_, stack) {
      Error.throwWithStackTrace(
        UbaaErrorMapper.fromCode(UbaaErrorCode.internalError),
        stack,
      );
    }
  }

  @override
  Future<List<PrintDocument>> documents({required bool scans}) =>
      _run(() => _client.cloudPrintDocuments(scans: scans));

  @override
  Future<Uint8List> preview(String id, int page) =>
      _run(() => _client.cloudPrintPreview(id: id, page: page));

  @override
  Future<Uint8List> scan(String id) => _run(() async {
    final bytes = await _client.cloudPrintExportScan(ids: [id], asPdf: false);
    if (bytes == null)
      throw const BackendException(UbaaErrorCode.internalError);
    return bytes;
  });

  @override
  Future<void> scanToFile(String id, String outputPath) => _run(
    () => _client.cloudPrintExportScan(
      ids: [id],
      asPdf: false,
      outputPath: outputPath,
    ),
  );

  @override
  Future<Uint8List> scanPdf(List<String> ids) => _run(() async {
    final bytes = await _client.cloudPrintExportScan(ids: ids, asPdf: true);
    if (bytes == null)
      throw const BackendException(UbaaErrorCode.internalError);
    return bytes;
  });

  @override
  Future<void> scanPdfToFile(List<String> ids, String outputPath) => _run(
    () => _client.cloudPrintExportScan(
      ids: ids,
      asPdf: true,
      outputPath: outputPath,
    ),
  );

  @override
  Future<List<UiError?>> upload(
    List<PrintSource> sources,
    PrintOptions options,
  ) => _run(
    () async => [
      for (final err in await _client.cloudPrintUpload(
        files: [
          for (final source in sources)
            BridgePrintFile(path: source.path, name: source.name),
        ],
        options: BridgePrintOptions(
          color: options.color,
          paper: switch (options.paper) {
            PrintPaper.original => BridgePrintPaper.original,
            PrintPaper.a4 => BridgePrintPaper.a4,
            PrintPaper.a3 => BridgePrintPaper.a3,
          },
          duplex: switch (options.duplex) {
            PrintDuplex.single => BridgePrintDuplex.single,
            PrintDuplex.longEdge => BridgePrintDuplex.longEdge,
            PrintDuplex.shortEdge => BridgePrintDuplex.shortEdge,
          },
          copies: options.copies,
          fromPage: options.from,
          toPage: options.to,
        ),
      ))
        if (err == null) null else _error(err),
    ],
  );

  @override
  Future<List<UiError?>> delete(List<String> ids, {required bool scans}) =>
      _run(
        () async => [
          for (final err in await _client.cloudPrintDelete(
            scans: scans,
            ids: ids,
          ))
            if (err == null) null else _error(err),
        ],
      );

  @override
  Future<List<PrintStation>> stations() => _run(_client.cloudPrintStations);

  @override
  Future<PrintRecords> records(
    DateTime begin,
    DateTime end,
    PrintRecordKind kind,
    int page,
  ) => _run(() async {
    final result = await _client.cloudPrintRecords(
      begin: _date(begin),
      end: _date(end),
      kind: switch (kind) {
        PrintRecordKind.print => BridgePrintRecordKind.print,
        PrintRecordKind.copy => BridgePrintRecordKind.copy,
        PrintRecordKind.scan => BridgePrintRecordKind.scan,
      },
      page: page,
    );
    return (totalPages: result.totalPages, items: result.items);
  });

  String _date(DateTime date) =>
      '${date.year.toString().padLeft(4, '0')}'
      '${date.month.toString().padLeft(2, '0')}'
      '${date.day.toString().padLeft(2, '0')}';
}
