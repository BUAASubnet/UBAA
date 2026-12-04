import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_ui/src/features/spoc_classroom/slide_export_page.dart';

final _samplePng = Uint8List.fromList([
  0x89,
  0x50,
  0x4E,
  0x47,
  0x0D,
  0x0A,
  0x1A,
  0x0A,
  0x00,
  0x00,
  0x00,
  0x0D,
  0x49,
  0x48,
  0x44,
  0x52,
  0x00,
  0x00,
  0x00,
  0x01,
  0x00,
  0x00,
  0x00,
  0x01,
  0x08,
  0x06,
  0x00,
  0x00,
  0x00,
  0x1F,
  0x15,
  0xC4,
  0x89,
  0x00,
  0x00,
  0x00,
  0x0A,
  0x49,
  0x44,
  0x41,
  0x54,
  0x78,
  0x9C,
  0x63,
  0x00,
  0x01,
  0x00,
  0x00,
  0x05,
  0x00,
  0x01,
  0x0D,
  0x0A,
  0x2D,
  0xB4,
  0x00,
  0x00,
  0x00,
  0x00,
  0x49,
  0x45,
  0x4E,
  0x44,
  0xAE,
  0x42,
  0x60,
  0x82,
]);

final class _PendingPreviewSession implements ClassroomSlideExportSession {
  _PendingPreviewSession(this.items);

  @override
  final List<ClassroomSlideExportItem> items;

  final Map<int, Completer<Uint8List?>> completers = {};

  @override
  int get failedCount => 0;

  @override
  Future<Uint8List?> readPreviewBytes(int index) =>
      (completers[index] ??= Completer<Uint8List?>()).future;

  @override
  Future<ClassroomSlidePdfReceipt?> exportPdf(
    List<int> selectedIndices, {
    required String suggestedFileName,
    void Function(ClassroomSlideExportProgress progress)? onProgress,
  }) async => null;

  @override
  Future<void> dispose() async {}
}

void main() {
  testWidgets('本地预览字节仍在读取时不回落 Image.network，且未选卡片不使用 Opacity 或双重裁剪', (
    tester,
  ) async {
    final session = _PendingPreviewSession(const [
      ClassroomSlideExportItem(
        index: 0,
        offsetMs: 0,
        imageUrl: 'https://example.invalid/0.jpg',
        thumbUrl: 'https://example.invalid/0.jpg',
        isAvailable: true,
        width: 1280,
        height: 720,
        byteLen: 100,
        isIclassSignin: false,
        hasOtherQr: false,
        isDarkBlank: false,
        duplicateOfNext: false,
      ),
      ClassroomSlideExportItem(
        index: 1,
        offsetMs: 5000,
        imageUrl: 'https://example.invalid/1.jpg',
        thumbUrl: 'https://example.invalid/1.jpg',
        isAvailable: true,
        width: 1280,
        height: 720,
        byteLen: 100,
        isIclassSignin: false,
        hasOtherQr: false,
        isDarkBlank: true,
        duplicateOfNext: false,
      ),
    ]);

    await tester.pumpWidget(
      MaterialApp(
        home: ClassroomSlideExportPage(
          courseTitle: '测试课',
          sessionTitle: '第1讲',
          slides: const [
            ClassroomSlide(
              offsetMs: 0,
              imageUrl: 'https://example.invalid/0.jpg',
              thumbUrl: 'https://example.invalid/0.jpg',
            ),
            ClassroomSlide(
              offsetMs: 5000,
              imageUrl: 'https://example.invalid/1.jpg',
              thumbUrl: 'https://example.invalid/1.jpg',
            ),
          ],
          prepareExport: (_, {onProgress}) async => session,
        ),
      ),
    );
    await tester.pump();
    await tester.pump();

    // 预览字节尚处于 waiting 状态，不能提前构造 Image.network 触发网络请求。
    expect(find.byType(Image), findsNothing);

    // 完成读取后显示本地内存图。
    session.completers[0]!.complete(_samplePng);
    session.completers[1]!.complete(_samplePng);
    await tester.pumpAndSettle();
    expect(find.byType(Image), findsNWidgets(2));

    // 未选卡片不得使用高开销的 Opacity(saveLayer)，外层 Material 不再双重裁剪。
    final unselectedCard = find
        .ancestor(of: find.text('#2 · 00:05'), matching: find.byType(Material))
        .first;
    expect(
      find.ancestor(of: unselectedCard, matching: find.byType(Opacity)),
      findsNothing,
    );
    expect(tester.widget<Material>(unselectedCard).clipBehavior, Clip.none);
  });
}
