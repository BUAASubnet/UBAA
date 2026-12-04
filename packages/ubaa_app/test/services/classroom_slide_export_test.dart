import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_platform/ubaa_platform.dart';

void main() {
  const slides = [
    ClassroomSlide(
      offsetMs: 0,
      imageUrl: 'https://resource.msa.buaa.edu.cn/a/0.jpg',
      thumbUrl: 'https://resource.msa.buaa.edu.cn/a/0.jpg',
    ),
    ClassroomSlide(
      offsetMs: 5000,
      imageUrl: 'https://resource.msa.buaa.edu.cn/a/5000.jpg',
      thumbUrl: 'https://resource.msa.buaa.edu.cn/a/5000.jpg',
    ),
  ];

  test('成功准备 PPT 会话、读取本地预览、导出 PDF 并在释放时清理临时目录', () async {
    final stagingDir = await Directory.systemTemp.createTemp(
      'ubaa-slide-export-ok-',
    );
    final file0 = File('${stagingDir.path}/0000.jpg')
      ..writeAsBytesSync(const [1, 2, 3, 4]);
    final saver = _MemorySaver('${stagingDir.path}/out.pdf');
    List<String>? exportedPaths;
    String? exportedDest;

    final session = await prepareClassroomSlideExport(
      slides: slides,
      saver: saver,
      createStagingDir: () async => stagingDir,
      prepare: ({required urls, required workDir}) async {
        expect(urls, [slides[0].imageUrl, slides[1].imageUrl]);
        expect(workDir, stagingDir.path);
        return BridgeClassroomSlideExportPlan(
          failedCount: 1,
          items: [
            BridgeClassroomSlideExportItem(
              index: 0,
              localPath: file0.path,
              width: 1280,
              height: 720,
              byteLen: BigInt.from(4),
              isIclassSignin: false,
              hasOtherQr: false,
              isDarkBlank: false,
              duplicateOfNext: false,
            ),
            BridgeClassroomSlideExportItem(
              index: 1,
              localPath: null,
              width: 0,
              height: 0,
              byteLen: BigInt.zero,
              isIclassSignin: false,
              hasOtherQr: false,
              isDarkBlank: false,
              duplicateOfNext: false,
            ),
          ],
        );
      },
      exportPdf: ({required imagePaths, required destPath}) async {
        exportedPaths = imagePaths;
        exportedDest = destPath;
        return BridgeClassroomSlidePdfReceipt(
          pageCount: 1,
          byteLen: BigInt.from(256),
        );
      },
    );

    expect(session.failedCount, 1);
    expect(session.items[0].isAvailable, isTrue);
    expect(session.items[1].isAvailable, isFalse);
    expect(await session.readPreviewBytes(0), const [1, 2, 3, 4]);
    expect(await session.readPreviewBytes(1), isNull);

    final receipt = await session.exportPdf(const [
      0,
      1,
    ], suggestedFileName: '编译/第1讲');
    expect(receipt?.pageCount, 1);
    expect(receipt?.byteLen, 256);
    expect(saver.selectedName, '编译_第1讲.pdf');
    expect(exportedPaths, [file0.path]);
    expect(exportedDest, '${stagingDir.path}/out.pdf');
    expect(saver.destination!.delivered, isTrue);
    expect(saver.destination!.discarded, isFalse);

    await session.dispose();
    expect(await stagingDir.exists(), isFalse);
  });

  test('取消保存返回 null，导出失败回滚目标句柄并保留原错误', () async {
    final stagingDir = await Directory.systemTemp.createTemp(
      'ubaa-slide-export-fail-',
    );
    final file0 = File('${stagingDir.path}/0000.jpg')
      ..writeAsBytesSync(const [9, 8]);
    final cancelSaver = _MemorySaver(null);

    final cancelled = await prepareClassroomSlideExport(
      slides: [slides.first],
      saver: cancelSaver,
      createStagingDir: () async => stagingDir,
      prepare: ({required urls, required workDir}) async =>
          BridgeClassroomSlideExportPlan(
            failedCount: 0,
            items: [
              BridgeClassroomSlideExportItem(
                index: 0,
                localPath: file0.path,
                width: 1280,
                height: 720,
                byteLen: BigInt.from(2),
                isIclassSignin: false,
                hasOtherQr: false,
                isDarkBlank: false,
                duplicateOfNext: false,
              ),
            ],
          ),
      exportPdf: ({required imagePaths, required destPath}) async =>
          BridgeClassroomSlidePdfReceipt(pageCount: 1, byteLen: BigInt.one),
    );
    expect(
      await cancelled.exportPdf(const [0], suggestedFileName: '课堂'),
      isNull,
    );
    await cancelled.dispose();
    expect(await stagingDir.exists(), isFalse);

    final failDir = await Directory.systemTemp.createTemp(
      'ubaa-slide-export-err-',
    );
    final failFile = File('${failDir.path}/0000.jpg')
      ..writeAsBytesSync(const [9, 8]);
    final failSaver = _MemorySaver('${failDir.path}/out.pdf');
    final session = await prepareClassroomSlideExport(
      slides: [slides.first],
      saver: failSaver,
      createStagingDir: () async => failDir,
      prepare: ({required urls, required workDir}) async =>
          BridgeClassroomSlideExportPlan(
            failedCount: 0,
            items: [
              BridgeClassroomSlideExportItem(
                index: 0,
                localPath: failFile.path,
                width: 1280,
                height: 720,
                byteLen: BigInt.from(2),
                isIclassSignin: false,
                hasOtherQr: false,
                isDarkBlank: false,
                duplicateOfNext: false,
              ),
            ],
          ),
      exportPdf: ({required imagePaths, required destPath}) async =>
          throw const UiError(
            code: UbaaErrorCode.invalidInput,
            title: '导出失败',
            message: '写入失败',
          ),
    );
    await expectLater(
      session.exportPdf(const [0], suggestedFileName: '讲义.pdf'),
      throwsA(
        isA<UiError>().having(
          (e) => e.code,
          'code',
          UbaaErrorCode.invalidInput,
        ),
      ),
    );
    expect(failSaver.destination!.discarded, isTrue);
    expect(failSaver.destination!.delivered, isFalse);
    await session.dispose();
  });

  test('准备与 PDF 导出阶段实时透传并去重进度且释放控制柄', () async {
    var current = const BridgeClassroomSlideExportProgress(
      phase: BridgeClassroomSlideExportPhase.preparing,
      completed: 0,
      total: 0,
    );
    var disposed = false;
    final tracked = <ClassroomSlideExportProgress>[];

    await trackClassroomSlideExportProgress<void>(
      onProgress: tracked.add,
      readProgress: () => current,
      disposeHandle: () => disposed = true,
      pollInterval: const Duration(milliseconds: 5),
      action: () async {
        current = const BridgeClassroomSlideExportProgress(
          phase: BridgeClassroomSlideExportPhase.downloading,
          completed: 1,
          total: 2,
        );
        await Future<void>.delayed(const Duration(milliseconds: 12));
        current = const BridgeClassroomSlideExportProgress(
          phase: BridgeClassroomSlideExportPhase.downloading,
          completed: 1,
          total: 2,
        );
        await Future<void>.delayed(const Duration(milliseconds: 12));
        current = const BridgeClassroomSlideExportProgress(
          phase: BridgeClassroomSlideExportPhase.completed,
          completed: 2,
          total: 2,
        );
      },
    );

    expect(disposed, isTrue);
    expect(tracked.first.phase, ClassroomSlideExportPhase.preparing);
    expect(
      tracked.last,
      const ClassroomSlideExportProgress(
        phase: ClassroomSlideExportPhase.completed,
        completed: 2,
        total: 2,
      ),
    );
    expect(
      tracked.where(
        (p) =>
            p.phase == ClassroomSlideExportPhase.downloading &&
            p.completed == 1,
      ),
      hasLength(1),
    );

    final stagingDir = await Directory.systemTemp.createTemp(
      'ubaa-slide-export-progress-',
    );
    final file0 = File('${stagingDir.path}/0000.jpg')
      ..writeAsBytesSync(const [1, 2, 3]);
    final saver = _MemorySaver('${stagingDir.path}/out.pdf');
    final prepareEvents = <ClassroomSlideExportProgress>[];
    final pdfEvents = <ClassroomSlideExportProgress>[];

    final session = await prepareClassroomSlideExport(
      slides: [slides.first],
      saver: saver,
      createStagingDir: () async => stagingDir,
      onProgress: prepareEvents.add,
      progressHooks: (
        prepare: ({required urls, required workDir, onProgress}) async {
          onProgress?.call(
            const ClassroomSlideExportProgress(
              phase: ClassroomSlideExportPhase.downloading,
              completed: 1,
              total: 1,
            ),
          );
          onProgress?.call(
            const ClassroomSlideExportProgress(
              phase: ClassroomSlideExportPhase.analyzing,
              completed: 1,
              total: 1,
            ),
          );
          return BridgeClassroomSlideExportPlan(
            failedCount: 0,
            items: [
              BridgeClassroomSlideExportItem(
                index: 0,
                localPath: file0.path,
                width: 1280,
                height: 720,
                byteLen: BigInt.from(3),
                isIclassSignin: false,
                hasOtherQr: false,
                isDarkBlank: false,
                duplicateOfNext: false,
              ),
            ],
          );
        },
        exportPdf:
            ({required imagePaths, required destPath, onProgress}) async {
              onProgress?.call(
                const ClassroomSlideExportProgress(
                  phase: ClassroomSlideExportPhase.generatingPdf,
                  completed: 1,
                  total: 1,
                ),
              );
              onProgress?.call(
                const ClassroomSlideExportProgress(
                  phase: ClassroomSlideExportPhase.writingPdf,
                  completed: 1,
                  total: 1,
                ),
              );
              return BridgeClassroomSlidePdfReceipt(
                pageCount: 1,
                byteLen: BigInt.from(64),
              );
            },
      ),
    );

    expect(prepareEvents.map((e) => e.phase), [
      ClassroomSlideExportPhase.downloading,
      ClassroomSlideExportPhase.analyzing,
    ]);

    await session.exportPdf(
      const [0],
      suggestedFileName: '进度测试',
      onProgress: pdfEvents.add,
    );
    expect(pdfEvents.map((e) => e.phase), [
      ClassroomSlideExportPhase.generatingPdf,
      ClassroomSlideExportPhase.writingPdf,
    ]);
    await session.dispose();
  });
}

final class _MemorySaver implements BhpanFileSaver {
  _MemorySaver(this.destPath);

  final String? destPath;
  String? selectedName;
  _MemoryDestination? destination;

  @override
  Future<BhpanDownloadDestination?> select(
    String name,
    bool Function() isCurrent,
  ) async {
    selectedName = name;
    final path = destPath;
    if (path == null) return null;
    final dest = _MemoryDestination(path);
    destination = dest;
    return dest;
  }
}

final class _MemoryDestination implements BhpanDownloadDestination {
  _MemoryDestination(this.path);

  @override
  final String path;
  var delivered = false, discarded = false;

  @override
  bool get overwrite => true;

  @override
  Future<void> deliver(bool Function() isCurrent) async => delivered = true;

  @override
  Future<void> discard() async => discarded = true;
}
