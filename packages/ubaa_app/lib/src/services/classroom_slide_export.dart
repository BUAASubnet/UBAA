import 'dart:io';
import 'dart:typed_data';

import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_platform/ubaa_platform.dart'
    show BhpanFileSaver, createClassroomSlideStagingDir;

import '../bridge/support/mapping.dart' show bridgeMapError;

typedef ClassroomSlidePrepareCall =
    Future<BridgeClassroomSlideExportPlan> Function({
      required List<String> urls,
      required String workDir,
    });

typedef ClassroomSlideExportPdfCall =
    Future<BridgeClassroomSlidePdfReceipt> Function({
      required List<String> imagePaths,
      required String destPath,
    });

/// 并发拉取回放 PPT 原图并在本地完成清洗分析，返回可重复导出与自动清理的会话。
Future<ClassroomSlideExportSession> prepareClassroomSlideExport({
  required List<ClassroomSlide> slides,
  required BhpanFileSaver saver,
  ClassroomSlidePrepareCall? prepare,
  ClassroomSlideExportPdfCall? exportPdf,
  Future<Directory> Function()? createStagingDir,
}) async {
  if (slides.isEmpty) {
    throw const UiError(
      code: UbaaErrorCode.invalidInput,
      title: '没有可导出的 PPT',
      message: '本节回放没有可下载的幻灯片',
    );
  }
  final stagingDir =
      await (createStagingDir ?? createClassroomSlideStagingDir)();
  final prepareFn = prepare ?? BridgeClient.prepareClassroomSlideExport;
  final BridgeClassroomSlideExportPlan plan;
  try {
    plan = await prepareFn(
      urls: [for (final slide in slides) slide.imageUrl],
      workDir: stagingDir.path,
    );
  } on BridgeError catch (error, stack) {
    await _deleteDirSafely(stagingDir);
    Error.throwWithStackTrace(bridgeMapError(error), stack);
  } on Object {
    await _deleteDirSafely(stagingDir);
    rethrow;
  }

  final items = <ClassroomSlideExportItem>[];
  final localPaths = <int, String>{};
  for (var i = 0; i < slides.length; i++) {
    final slide = slides[i];
    final analyzed = i < plan.items.length ? plan.items[i] : null;
    final path = analyzed?.localPath;
    if (path != null) localPaths[i] = path;
    items.add(
      ClassroomSlideExportItem(
        index: i,
        offsetMs: slide.offsetMs,
        imageUrl: slide.imageUrl,
        thumbUrl: slide.thumbUrl,
        isAvailable: path != null,
        width: analyzed?.width ?? 0,
        height: analyzed?.height ?? 0,
        byteLen: analyzed?.byteLen.toInt() ?? 0,
        isIclassSignin: analyzed?.isIclassSignin ?? false,
        hasOtherQr: analyzed?.hasOtherQr ?? false,
        isDarkBlank: analyzed?.isDarkBlank ?? false,
        duplicateOfNext: analyzed?.duplicateOfNext ?? false,
      ),
    );
  }
  return _BridgeClassroomSlideExportSession(
    stagingDir: stagingDir,
    items: List.unmodifiable(items),
    failedCount: plan.failedCount,
    localPaths: localPaths,
    saver: saver,
    exportPdfFn: exportPdf ?? BridgeClient.exportClassroomSlidesPdf,
  );
}

final class _BridgeClassroomSlideExportSession
    implements ClassroomSlideExportSession {
  _BridgeClassroomSlideExportSession({
    required this.stagingDir,
    required this.items,
    required this.failedCount,
    required this.localPaths,
    required this.saver,
    required this.exportPdfFn,
  });

  final Directory stagingDir;
  @override
  final List<ClassroomSlideExportItem> items;
  @override
  final int failedCount;
  final Map<int, String> localPaths;
  final BhpanFileSaver saver;
  final ClassroomSlideExportPdfCall exportPdfFn;
  bool _disposed = false;

  @override
  Future<Uint8List?> readPreviewBytes(int index) async {
    if (_disposed) return null;
    final path = localPaths[index];
    if (path == null) return null;
    final file = File(path);
    if (!await file.exists()) return null;
    return file.readAsBytes();
  }

  @override
  Future<ClassroomSlidePdfReceipt?> exportPdf(
    List<int> selectedIndices, {
    required String suggestedFileName,
  }) async {
    if (_disposed) return null;
    final imagePaths = <String>[
      for (final index in selectedIndices) ?localPaths[index],
    ];
    if (imagePaths.isEmpty) {
      throw const UiError(
        code: UbaaErrorCode.invalidInput,
        title: '无法导出 PDF',
        message: '请至少保留一张可用的 PPT 页面',
      );
    }

    final fileName = _sanitizePdfName(suggestedFileName);
    final destination = await saver.select(fileName, () => !_disposed);
    if (destination == null) return null;

    try {
      final receipt = await exportPdfFn(
        imagePaths: imagePaths,
        destPath: destination.path,
      );
      await destination.deliver(() => !_disposed);
      return ClassroomSlidePdfReceipt(
        pageCount: receipt.pageCount,
        byteLen: receipt.byteLen.toInt(),
      );
    } on BridgeError catch (error, stack) {
      await destination.discard();
      Error.throwWithStackTrace(bridgeMapError(error), stack);
    } on Object {
      await destination.discard();
      rethrow;
    }
  }

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    await _deleteDirSafely(stagingDir);
  }
}

String _sanitizePdfName(String raw) {
  final cleaned = raw
      .replaceAll(RegExp(r'[\\/\r\n:<>\"|?*]'), '_')
      .trim()
      .replaceAll(RegExp(r'^\.+'), '');
  final base = cleaned.isEmpty ? '课堂PPT' : cleaned;
  return base.toLowerCase().endsWith('.pdf') ? base : '$base.pdf';
}

Future<void> _deleteDirSafely(Directory directory) async {
  try {
    if (await directory.exists()) await directory.delete(recursive: true);
  } on Object {
    // 临时目录清理失败不覆盖主流程异常。
  }
}
