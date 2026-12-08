import 'dart:typed_data';

import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_domain/ubaa_domain.dart';

import '../../controller/error_mapper.dart' show UbaaErrorMapper;
import '../bhpan/projection.dart';
import '../bridge_exceptions.dart';
import '../support/mapping.dart' show bridgeMapError;

/// 北航云盘 Bridge 服务直连适配器（v105 直接 `bhpanWrite` / `bhpanUpload`）。
final class LiveBhpanService implements BhpanService {
  const LiveBhpanService(this._client);

  final BridgeClient _client;

  Future<T> _run<T>(Future<T> Function() call) async {
    try {
      return await call();
    } on BridgeError catch (e, stack) {
      final mapped = UbaaErrorMapper.fromException(bridgeMapError(e));
      Error.throwWithStackTrace(
        UiError(
          code: mapped.code,
          title: mapped.title,
          message: e.message,
          kind: mapped.kind,
          resolvedRoute: mapped.resolvedRoute,
          retryable: mapped.retryable,
          authStage: mapped.authStage,
          authReason: mapped.authReason,
          diagnostic: mapped.diagnostic,
        ),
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
    final receipt = await _client.bhpanDownload(
      handles: handles,
      name: name,
      path: path,
      overwrite: overwrite,
      transfer: transfer.control,
    );
    return BhpanDownloadReceipt(
      bytes: receipt.bytes.toInt(),
      batch: receipt.batch,
    );
  });

  @override
  Future<BhpanDownloadPreparation> downloadPreparation(
    List<String> handles,
    String name,
  ) => _run(() async {
    final p = await _client.bhpanDownloadPreparation(
      handles: handles,
      name: name,
    );
    return BhpanDownloadPreparation(
      host: p.host,
      port: p.port,
      method: p.method,
      headerNames: List.unmodifiable(p.headerNames),
      batch: p.batch,
      destinationVerified: p.destinationVerified,
    );
  });

  @override
  Future<BhpanCapabilities> capabilities() => _run(() async {
    final c = await _client.bhpanCapabilities();
    return BhpanCapabilities(
      directMetadata: _cap(c.directMetadata),
      fastUpload: _cap(c.fastUpload),
      webvpn: _cap(c.webvpn),
      objectTransfer: _cap(c.objectTransfer),
      conditionalReplace: _cap(c.conditionalReplace),
      limitations: List.unmodifiable(c.limitations),
    );
  });

  @override
  Future<void> login() => _run(_client.bhpanLogin);

  @override
  Future<BhpanPage> read(BhpanRead query) => _run(() async {
    final q = BridgeBhpanQuery(
      view: switch (query.view) {
        BhpanReadView.personalRoot => BridgeBhpanReadView.personalRoot,
        BhpanReadView.roots => BridgeBhpanReadView.roots,
        BhpanReadView.directory => BridgeBhpanReadView.list,
        BhpanReadView.recycle => BridgeBhpanReadView.recycle,
        BhpanReadView.receivedShare => BridgeBhpanReadView.openShare,
      },
      root: switch (query.root) {
        BhpanRootKind.all => BridgeBhpanRootKind.all,
        BhpanRootKind.personal => BridgeBhpanRootKind.personal,
        BhpanRootKind.shared => BridgeBhpanRootKind.shared,
        BhpanRootKind.department => BridgeBhpanRootKind.department,
        BhpanRootKind.group => BridgeBhpanRootKind.group,
      },
      target: query.target,
      link: query.link,
      password: query.password,
    );
    return bhpanPage(await _client.bhpanRead(query: q));
  });

  @override
  Future<BhpanSize> size(String item) => _run(() async {
    final s = await _client.bhpanSize(item: item);
    return BhpanSize(
      folders: s.folders.toInt(),
      files: s.files.toInt(),
      bytes: s.bytes.toInt(),
    );
  });

  @override
  Future<String> suggestName(String parent, String name) =>
      _run(() => _client.bhpanSuggestName(parent: parent, name: name));

  @override
  Future<List<BhpanShare>> shares({String? item}) => _run(
    () async => List.unmodifiable(
      (await _client.bhpanShares(item: item)).map(bhpanShare),
    ),
  );

  @override
  Future<String> shareLink(String share) =>
      _run(() => _client.bhpanShareLink(share: share));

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
        return _mapReceipt(receipt);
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
    return _mapReceipt(receipt);
  });
}

BhpanCapability _cap(BridgeBhpanCapability v) => switch (v) {
  BridgeBhpanCapability.available => BhpanCapability.available,
  BridgeBhpanCapability.unverified => BhpanCapability.unverified,
  BridgeBhpanCapability.unavailable => BhpanCapability.unavailable,
};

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
          permissions: [
            for (final p in request.settings!.permissions)
              BridgeBhpanPermission.values[p.index],
          ],
        ),
);

BhpanReceipt _mapReceipt(BridgeBhpanReceipt receipt) => BhpanReceipt(
  item: receipt.item == null ? null : bhpanItem(receipt.item!),
  share: receipt.share == null ? null : bhpanShare(receipt.share!),
);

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
    final p = control.progress();
    return BhpanTransferProgress(
      phase: switch (p.phase) {
        BridgeBhpanTransferPhase.queued => BhpanTransferPhase.queued,
        BridgeBhpanTransferPhase.hashingMini => BhpanTransferPhase.hashingMini,
        BridgeBhpanTransferPhase.hashingFull => BhpanTransferPhase.hashingFull,
        BridgeBhpanTransferPhase.checking => BhpanTransferPhase.checking,
        BridgeBhpanTransferPhase.awaitingConfirmation =>
          BhpanTransferPhase.awaitingConfirmation,
        BridgeBhpanTransferPhase.submitting => BhpanTransferPhase.submitting,
        BridgeBhpanTransferPhase.completed => BhpanTransferPhase.completed,
        BridgeBhpanTransferPhase.cancelled => BhpanTransferPhase.cancelled,
        BridgeBhpanTransferPhase.failed => BhpanTransferPhase.failed,
        BridgeBhpanTransferPhase.blocked => BhpanTransferPhase.blocked,
        BridgeBhpanTransferPhase.uploading => BhpanTransferPhase.uploading,
        BridgeBhpanTransferPhase.downloading => BhpanTransferPhase.downloading,
        BridgeBhpanTransferPhase.finalizing => BhpanTransferPhase.finalizing,
      },
      bytes: p.bytes.toInt(),
      total: p.total.toInt(),
    );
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

  UiError _error(BridgeError error) {
    final mapped = UbaaErrorMapper.fromException(bridgeMapError(error));
    return UiError(
      code: mapped.code,
      kind: mapped.kind,
      title: mapped.title,
      message: error.message,
      resolvedRoute: mapped.resolvedRoute,
      retryable: mapped.retryable,
      authStage: mapped.authStage,
      authReason: mapped.authReason,
      diagnostic: mapped.diagnostic,
    );
  }

  Future<T> _run<T>(Future<T> Function() run) async {
    try {
      return await run();
    } on BridgeError catch (error, stack) {
      Error.throwWithStackTrace(_error(error), stack);
    }
  }

  @override
  Future<List<PrintDocument>> documents({required bool scans}) => _run(
    () async => [
      for (final row in await _client.cloudPrintDocuments(scans: scans))
        PrintDocument(
          id: row.id,
          name: row.name,
          date: row.date,
          time: row.time,
          expired: row.expired,
          bytes: row.bytes?.toInt(),
          pages: row.pages,
          copies: row.copies?.toInt(),
        ),
    ],
  );

  @override
  Future<Uint8List> preview(String id, int page) =>
      _run(() => _client.cloudPrintPreview(id: id, page: page));

  @override
  Future<Uint8List> scan(String id) =>
      _run(() => _client.cloudPrintScan(id: id));

  @override
  Future<void> scanToFile(String id, String outputPath) =>
      _run(() => _client.cloudPrintScanToFile(id: id, outputPath: outputPath));

  @override
  Future<Uint8List> scanPdf(List<String> ids) =>
      _run(() => _client.cloudPrintScanPdf(ids: ids));

  @override
  Future<void> scanPdfToFile(List<String> ids, String outputPath) => _run(
    () => _client.cloudPrintScanPdfToFile(ids: ids, outputPath: outputPath),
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
  Future<List<PrintStation>> stations() => _run(
    () async => [
      for (final row in await _client.cloudPrintStations())
        PrintStation(
          row.name,
          row.group,
          row.state,
          row.papers,
          row.capabilities,
        ),
    ],
  );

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
    return (
      totalPages: result.totalPages,
      items: [
        for (final row in result.items)
          PrintRecord(
            row.date,
            row.time,
            row.pages.toInt(),
            row.paper,
            row.freeCents.toInt(),
            row.cardCents.toInt(),
            row.otherCents.toInt(),
          ),
      ],
    );
  });

  String _date(DateTime date) =>
      '${date.year.toString().padLeft(4, '0')}'
      '${date.month.toString().padLeft(2, '0')}'
      '${date.day.toString().padLeft(2, '0')}';
}
