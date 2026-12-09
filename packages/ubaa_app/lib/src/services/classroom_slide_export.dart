import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_platform/ubaa_platform.dart'
    show BhpanFileSaver, createClassroomSlideStagingDir;

import '../bridge/support/mapping.dart' show bridgeMapError;
import '../controller/error_mapper.dart' show UbaaErrorMapper;

typedef ClassroomSlideProgressCallback =
    void Function(ClassroomSlideExportProgress progress);

typedef ClassroomSlidePrepareCall =
    Future<BridgeClassroomSlideExportPlan> Function({
      required List<String> urls,
      required String workDir,
    });

typedef ClassroomSlidePrepareWithProgressCall =
    Future<BridgeClassroomSlideExportPlan> Function({
      required List<String> urls,
      required String workDir,
      ClassroomSlideProgressCallback? onProgress,
    });

typedef ClassroomSlideExportPdfCall =
    Future<BridgeClassroomSlidePdfReceipt> Function({
      required List<String> imagePaths,
      required String destPath,
    });

typedef ClassroomSlideExportPdfWithProgressCall =
    Future<BridgeClassroomSlidePdfReceipt> Function({
      required List<String> imagePaths,
      required String destPath,
      ClassroomSlideProgressCallback? onProgress,
    });

typedef ClassroomSlideExportProgressHooks = ({
  ClassroomSlidePrepareWithProgressCall? prepare,
  ClassroomSlideExportPdfWithProgressCall? exportPdf,
});

/// 并发拉取回放 PPT 原图并在本地完成清洗分析，返回可重复导出与自动清理的会话。
Future<ClassroomSlideExportSession> prepareClassroomSlideExport({
  required List<ClassroomSlide> slides,
  required BhpanFileSaver saver,
  ClassroomSlideProgressCallback? onProgress,
  ClassroomSlidePrepareCall? prepare,
  ClassroomSlideExportPdfCall? exportPdf,
  Future<Directory> Function()? createStagingDir,
  @visibleForTesting ClassroomSlideExportProgressHooks? progressHooks,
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
  final urls = [for (final slide in slides) slide.imageUrl];
  final prepareWithProgress = progressHooks?.prepare;
  final BridgeClassroomSlideExportPlan plan;
  try {
    if (prepareWithProgress != null) {
      plan = await prepareWithProgress(
        urls: urls,
        workDir: stagingDir.path,
        onProgress: onProgress,
      );
    } else if (prepare != null) {
      plan = await prepare(urls: urls, workDir: stagingDir.path);
    } else {
      plan = await _runBridgeWithProgress(
        onProgress: onProgress,
        action: (handle) =>
            BridgeClient.prepareClassroomSlideExportWithProgress(
              urls: urls,
              workDir: stagingDir.path,
              progress: handle,
            ),
      );
    }
  } on BridgeError catch (error, stack) {
    await _deleteDirSafely(stagingDir);
    Error.throwWithStackTrace(
      UbaaErrorMapper.fromObject(bridgeMapError(error)),
      stack,
    );
  } on Object {
    await _deleteDirSafely(stagingDir);
    rethrow;
  }

  final items = _buildExportItems(slides, plan);
  final localPaths = <int, String>{
    for (final item in items)
      if (item.isAvailable) item.index: plan.items[item.index].localPath!,
  };
  return _BridgeClassroomSlideExportSession(
    stagingDir: stagingDir,
    items: List.unmodifiable(items),
    failedCount: plan.failedCount,
    localPaths: localPaths,
    saver: saver,
    exportPdfFn: exportPdf,
    exportPdfWithProgressFn: progressHooks?.exportPdf,
  );
}

List<ClassroomSlideExportItem> _buildExportItems(
  List<ClassroomSlide> slides,
  BridgeClassroomSlideExportPlan plan,
) {
  final items = <ClassroomSlideExportItem>[];
  for (var i = 0; i < slides.length; i++) {
    final slide = slides[i];
    final analyzed = i < plan.items.length ? plan.items[i] : null;
    final path = analyzed?.localPath;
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
  return items;
}

Future<T> _runBridgeWithProgress<T>({
  required ClassroomSlideProgressCallback? onProgress,
  required Future<T> Function(BridgeClassroomSlideExportProgressHandle handle)
  action,
}) {
  final handle = BridgeClassroomSlideExportProgressHandle();
  if (onProgress == null) {
    return action(handle).whenComplete(handle.dispose);
  }
  return trackClassroomSlideExportProgress(
    onProgress: onProgress,
    readProgress: handle.progress,
    disposeHandle: handle.dispose,
    action: () => action(handle),
  );
}

/// 周期读取底层同步进度并去重上报，结束后补发最终状态并释放控制柄。
@visibleForTesting
Future<T> trackClassroomSlideExportProgress<T>({
  required ClassroomSlideProgressCallback onProgress,
  required BridgeClassroomSlideExportProgress Function() readProgress,
  required void Function() disposeHandle,
  required Future<T> Function() action,
  Duration pollInterval = const Duration(milliseconds: 80),
}) async {
  ClassroomSlideExportProgress? last;
  void emit() {
    final mapped = _mapProgress(readProgress());
    if (mapped == last) return;
    last = mapped;
    onProgress(mapped);
  }

  emit();
  final timer = Timer.periodic(pollInterval, (_) => emit());
  try {
    return await action();
  } finally {
    timer.cancel();
    emit();
    disposeHandle();
  }
}

ClassroomSlideExportProgress _mapProgress(
  BridgeClassroomSlideExportProgress raw,
) => ClassroomSlideExportProgress(
  phase: switch (raw.phase) {
    BridgeClassroomSlideExportPhase.preparing =>
      ClassroomSlideExportPhase.preparing,
    BridgeClassroomSlideExportPhase.downloading =>
      ClassroomSlideExportPhase.downloading,
    BridgeClassroomSlideExportPhase.analyzing =>
      ClassroomSlideExportPhase.analyzing,
    BridgeClassroomSlideExportPhase.generatingPdf =>
      ClassroomSlideExportPhase.generatingPdf,
    BridgeClassroomSlideExportPhase.writingPdf =>
      ClassroomSlideExportPhase.writingPdf,
    BridgeClassroomSlideExportPhase.completed =>
      ClassroomSlideExportPhase.completed,
    BridgeClassroomSlideExportPhase.failed => ClassroomSlideExportPhase.failed,
  },
  completed: raw.completed,
  total: raw.total,
);

final class _BridgeClassroomSlideExportSession
    implements ClassroomSlideExportSession {
  _BridgeClassroomSlideExportSession({
    required this.stagingDir,
    required this.items,
    required this.failedCount,
    required this.localPaths,
    required this.saver,
    required this.exportPdfFn,
    required this.exportPdfWithProgressFn,
  });

  final Directory stagingDir;
  @override
  final List<ClassroomSlideExportItem> items;
  @override
  final int failedCount;
  final Map<int, String> localPaths;
  final BhpanFileSaver saver;
  final ClassroomSlideExportPdfCall? exportPdfFn;
  final ClassroomSlideExportPdfWithProgressCall? exportPdfWithProgressFn;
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
    ClassroomSlideProgressCallback? onProgress,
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
      final BridgeClassroomSlidePdfReceipt receipt;
      if (exportPdfWithProgressFn != null) {
        receipt = await exportPdfWithProgressFn!(
          imagePaths: imagePaths,
          destPath: destination.path,
          onProgress: onProgress,
        );
      } else if (exportPdfFn != null) {
        receipt = await exportPdfFn!(
          imagePaths: imagePaths,
          destPath: destination.path,
        );
      } else {
        receipt = await _runBridgeWithProgress(
          onProgress: onProgress,
          action: (handle) => BridgeClient.exportClassroomSlidesPdfWithProgress(
            imagePaths: imagePaths,
            destPath: destination.path,
            progress: handle,
          ),
        );
      }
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
