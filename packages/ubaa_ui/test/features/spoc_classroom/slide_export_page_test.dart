import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_platform/ubaa_platform.dart';
import 'package:ubaa_ui/src/features/spoc_classroom/player_page.dart';
import 'package:ubaa_ui/src/features/spoc_classroom/slide_export_page.dart';

import 'fixture.dart';

final _samplePng = Uint8List.fromList([
  0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, // PNG
  0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52, // IHDR
  0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
  0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4,
  0x89, 0x00, 0x00, 0x00, 0x0A, 0x49, 0x44, 0x41,
  0x54, 0x78, 0x9C, 0x63, 0x00, 0x01, 0x00, 0x00,
  0x05, 0x00, 0x01, 0x0D, 0x0A, 0x2D, 0xB4, 0x00,
  0x00, 0x00, 0x00, 0x49, 0x45, 0x4E, 0x44, 0xAE,
  0x42, 0x60, 0x82,
]);

ClassroomSlideExportItem _item(
  int index, {
  bool isAvailable = true,
  bool isIclassSignin = false,
  bool hasOtherQr = false,
  bool isDarkBlank = false,
  bool duplicateOfNext = false,
}) => ClassroomSlideExportItem(
  index: index,
  offsetMs: index * 5000,
  imageUrl: 'https://example.invalid/$index.jpg',
  thumbUrl: 'https://example.invalid/$index.jpg',
  isAvailable: isAvailable,
  width: isAvailable ? 1280 : 0,
  height: isAvailable ? 720 : 0,
  byteLen: isAvailable ? 100 : 0,
  isIclassSignin: isIclassSignin,
  hasOtherQr: hasOtherQr,
  isDarkBlank: isDarkBlank,
  duplicateOfNext: duplicateOfNext,
);

final class _FakeExportSession implements ClassroomSlideExportSession {
  _FakeExportSession(this.items, {this.failedCount = 0});

  @override
  final List<ClassroomSlideExportItem> items;
  @override
  final int failedCount;

  List<int>? lastExportedIndices;
  String? lastSuggestedFileName;
  ClassroomSlidePdfReceipt? nextReceipt = const ClassroomSlidePdfReceipt(
    pageCount: 2,
    byteLen: 4096,
  );
  Object? nextExportError;
  var disposed = false;

  @override
  Future<Uint8List?> readPreviewBytes(int index) async =>
      items[index].isAvailable ? _samplePng : null;

  @override
  Future<ClassroomSlidePdfReceipt?> exportPdf(
    List<int> selectedIndices, {
    required String suggestedFileName,
  }) async {
    lastExportedIndices = selectedIndices;
    lastSuggestedFileName = suggestedFileName;
    if (nextExportError case final error?) throw error;
    return nextReceipt;
  }

  @override
  Future<void> dispose() async => disposed = true;
}

void main() {
  testWidgets('回放页展示导出 PPT 入口并可打开导出页，直播页不展示', (tester) async {
    final fixture = await ClassroomFixture.load();
    final capability = MemoryVideoPlaybackCapability();
    final session = _FakeExportSession([_item(0), _item(1)]);
    List<ClassroomSlide>? requestedSlides;

    setViewport(tester, width: 420, height: 900);
    await pumpClassroom(
      tester,
      ClassroomPlayerPage(
        access: fixture.access(
          playback: capability,
          exportSlides: (slides) async {
            requestedSlides = slides;
            return session;
          },
        ),
        courseId: fixture.data.courseId,
        courseTitle: fixture.data.title,
        session: fixture.period(ClassroomStatus.replay),
      ),
    );
    expect(find.byTooltip('导出 PPT'), findsOneWidget);

    await tapAndSettle(tester, find.byTooltip('导出 PPT'));
    expect(find.byType(ClassroomSlideExportPage), findsOneWidget);
    expect(requestedSlides, isNotEmpty);

    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(session.disposed, isTrue);

    await pumpClassroom(
      tester,
      ClassroomPlayerPage(
        key: const ValueKey('live'),
        access: fixture.access(
          playback: capability,
          exportSlides: (_) async => _FakeExportSession(const []),
        ),
        courseId: fixture.data.courseId,
        courseTitle: fixture.data.title,
        session: fixture.period(ClassroomStatus.live),
      ),
    );
    expect(find.byTooltip('导出 PPT'), findsNothing);
  });

  testWidgets('默认排除签到、黑屏与连续重复页，支持单页微调、范围排除与导出 PDF', (tester) async {
    final session = _FakeExportSession([
      _item(0, isIclassSignin: true),
      _item(1, duplicateOfNext: true),
      _item(2),
      _item(3, hasOtherQr: true),
      _item(4, isDarkBlank: true),
      _item(5, isAvailable: false),
    ], failedCount: 1);

    await tester.pumpWidget(
      MaterialApp(
        home: ClassroomSlideExportPage(
          courseTitle: '编译技术',
          sessionTitle: '第1讲',
          slides: const [
            ClassroomSlide(
              offsetMs: 0,
              imageUrl: 'https://example.invalid/0.jpg',
              thumbUrl: 'https://example.invalid/0.jpg',
            ),
          ],
          prepareExport: (_) async => session,
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 可用 5 页；默认保留 #3(index=2) 与 #4(index=3，含其他二维码但默认开关关闭)
    expect(find.text('已选 2 / 5 页'), findsOneWidget);
    expect(find.textContaining('有 1 张 PPT 原图下载失败'), findsOneWidget);
    expect(find.text('排除签到页 (1)'), findsOneWidget);
    expect(find.text('折叠连续重复 (1)'), findsOneWidget);
    expect(find.text('排除黑屏/无信号 (1)'), findsOneWidget);
    expect(find.text('排除其他二维码 (1)'), findsOneWidget);

    // 开启“排除其他二维码” -> 仅剩 #3(index=2)
    await tapAndSettle(tester, find.text('排除其他二维码 (1)'));
    expect(find.text('已选 1 / 5 页'), findsOneWidget);

    // 手动救回第 #1 页（签到页）
    await tapAndSettle(tester, find.text('#1 · 00:00'));
    expect(find.text('已选 2 / 5 页'), findsOneWidget);

    // 导出 PDF：携带精确索引 [0, 2]
    await tapAndSettle(tester, find.text('导出 PDF'));
    expect(session.lastExportedIndices, [0, 2]);
    expect(session.lastSuggestedFileName, '编译技术_第1讲_PPT');
    expect(find.text('已导出 2 页 PDF'), findsOneWidget);

    // 全选可用页 -> 5 / 5
    await tapAndSettle(tester, find.text('全选'));
    expect(find.text('已选 5 / 5 页'), findsOneWidget);

    // 对第 #3 页执行“排除此页及之前” -> 排除 #1/#2/#3，剩 #4/#5（2页）
    await tapAndSettle(tester, find.byTooltip('页面操作').at(2));
    await tapAndSettle(tester, find.text('排除此页及之前'));
    expect(find.text('已选 2 / 5 页'), findsOneWidget);

    // 恢复智能筛选 -> 回到默认 2 / 5
    await tapAndSettle(tester, find.text('恢复智能筛选'));
    expect(find.text('已选 2 / 5 页'), findsOneWidget);

    // 取消保存提示
    session.nextReceipt = null;
    await tapAndSettle(tester, find.text('导出 PDF'));
    expect(find.text('已取消导出'), findsOneWidget);
  });

  testWidgets('加载失败时支持重试恢复', (tester) async {
    var attempts = 0;
    final session = _FakeExportSession([_item(0)]);
    await tester.pumpWidget(
      MaterialApp(
        home: ClassroomSlideExportPage(
          courseTitle: '测试课',
          sessionTitle: '第2讲',
          slides: const [
            ClassroomSlide(
              offsetMs: 0,
              imageUrl: 'https://example.invalid/0.jpg',
              thumbUrl: 'https://example.invalid/0.jpg',
            ),
          ],
          prepareExport: (_) async {
            attempts++;
            if (attempts == 1) {
              throw const UiError(
                code: UbaaErrorCode.networkError,
                title: '下载失败',
                message: '网络中断',
              );
            }
            return session;
          },
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('网络中断'), findsOneWidget);

    await tapAndSettle(tester, find.text('重试'));
    expect(attempts, 2);
    expect(find.text('已选 1 / 1 页'), findsOneWidget);
  });
}
