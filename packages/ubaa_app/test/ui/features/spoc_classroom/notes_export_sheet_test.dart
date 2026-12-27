import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/platform.dart';
import 'package:ubaa_app/src/ui/features/spoc_classroom/player_page.dart';
import 'package:ubaa_app/src/ui/features/spoc_classroom/slide_export_page.dart';

import 'fixture.dart';

final class _StubSlideSession implements ClassroomSlideExportSession {
  @override
  List<ClassroomSlideExportItem> get items => const [];
  @override
  int get failedCount => 0;
  @override
  Future<Uint8List?> readPreviewBytes(int index) async => null;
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
  testWidgets('回放页合并展示导出菜单，支持同时进入笔记导出和 PPT 导出，直播页不展示', (tester) async {
    final fixture = await ClassroomFixture.load();
    final capability = MemoryVideoPlaybackCapability();
    var transcriptCalls = 0;
    fixture.readTranscript = (subId, guid) {
      transcriptCalls++;
      return ClassroomFixture.demo.transcript(subId, guid);
    };

    ClassroomNotesMetadata? capturedMeta;
    ClassroomNotesExportOptions? capturedOptions;
    ClassroomSummary? capturedSummary;
    ClassroomTranscript? capturedTranscript;

    setViewport(tester, width: 420, height: 900);
    await pumpClassroom(
      tester,
      ClassroomPlayerPage(
        access: fixture.access(
          playback: capability,
          exportSlides: (_, {onProgress}) async => _StubSlideSession(),
          exportNotes:
              ({
                required metadata,
                summary,
                transcript,
                required options,
                required isCurrent,
              }) async {
                capturedMeta = metadata;
                capturedOptions = options;
                capturedSummary = summary;
                capturedTranscript = transcript;
                return const ClassroomNotesExportReceipt(
                  fileName: '高等数学_课堂笔记.md',
                  byteLen: 2048,
                  includedSummary: true,
                  includedChapters: true,
                  includedTranscript: true,
                );
              },
        ),
        courseId: fixture.data.courseId,
        courseTitle: fixture.data.title,
        session: fixture.period(ClassroomStatus.replay),
      ),
    );

    // 停留在默认“章节”页签时，逐字稿尚未触发懒加载。
    expect(transcriptCalls, 0);
    expect(find.byTooltip('导出'), findsOneWidget);

    await tapAndSettle(tester, find.byTooltip('导出'));
    expect(find.text('导出课堂笔记'), findsOneWidget);
    expect(find.text('导出 PPT'), findsOneWidget);

    // 打开课堂笔记导出弹窗，自动触发逐字稿预加载。
    await tapAndSettle(tester, find.text('导出课堂笔记'));
    expect(transcriptCalls, 1);
    expect(find.text('导出内容'), findsOneWidget);
    expect(find.text('保存文件'), findsOneWidget);

    await tapAndSettle(tester, find.text('保存文件'));
    expect(capturedMeta?.courseTitle, fixture.data.title);
    expect(capturedOptions?.format, ClassroomNotesFormat.markdown);
    expect(capturedOptions?.includeSummary, isTrue);
    expect(capturedOptions?.includeChapters, isTrue);
    expect(capturedOptions?.includeTranscript, isTrue);
    expect(capturedOptions?.includeTimestamps, isTrue);
    expect(capturedSummary, isNotNull);
    expect(capturedTranscript, isNotNull);
    expect(find.text('已保存 高等数学_课堂笔记.md（2.0 KB）'), findsOneWidget);

    // 从同一个导出菜单也可进入 PPT 导出页。
    await tapAndSettle(tester, find.byTooltip('导出'));
    await tapAndSettle(tester, find.text('导出 PPT'));
    expect(find.byType(ClassroomSlideExportPage), findsOneWidget);

    // 直播页不展示导出入口。
    await pumpClassroom(
      tester,
      ClassroomPlayerPage(
        key: const ValueKey('live'),
        access: fixture.access(
          playback: capability,
          exportSlides: (_, {onProgress}) async => _StubSlideSession(),
          exportNotes:
              ({
                required metadata,
                summary,
                transcript,
                required options,
                required isCurrent,
              }) async => null,
        ),
        courseId: fixture.data.courseId,
        courseTitle: fixture.data.title,
        session: fixture.period(ClassroomStatus.live),
      ),
    );
    expect(find.byTooltip('导出'), findsNothing);
    expect(find.byTooltip('导出课堂笔记'), findsNothing);
    expect(find.byTooltip('导出 PPT'), findsNothing);
  });

  testWidgets('格式切换支持 SRT 字幕仅导逐字稿，切回 Markdown 保留原有勾选与时间戳开关', (tester) async {
    final fixture = await ClassroomFixture.load();
    final capability = MemoryVideoPlaybackCapability();
    final exportedOptions = <ClassroomNotesExportOptions>[];

    setViewport(tester, width: 420, height: 900);
    await pumpClassroom(
      tester,
      ClassroomPlayerPage(
        access: fixture.access(
          playback: capability,
          exportNotes:
              ({
                required metadata,
                summary,
                transcript,
                required options,
                required isCurrent,
              }) async {
                exportedOptions.add(options);
                return const ClassroomNotesExportReceipt(
                  fileName: '课节_逐字稿.srt',
                  byteLen: 512,
                  includedSummary: false,
                  includedChapters: false,
                  includedTranscript: true,
                );
              },
        ),
        courseId: fixture.data.courseId,
        courseTitle: fixture.data.title,
        session: fixture.period(ClassroomStatus.replay),
      ),
    );

    // 仅有笔记导出能力时，点击顶部按钮直达笔记导出弹窗。
    expect(find.byTooltip('导出课堂笔记'), findsOneWidget);
    await tapAndSettle(tester, find.byTooltip('导出课堂笔记'));

    // 取消勾选“摘要”，关闭时间戳。
    await tapAndSettle(tester, find.widgetWithText(FilterChip, '摘要'));
    await tapAndSettle(tester, find.text('包含时间戳'));

    // 切到 SRT 字幕：只导出逐字稿并自动启用时间轴；再切回 Markdown 时应保留先前的选择。
    await tapAndSettle(tester, find.text('SRT 字幕'));
    expect(find.textContaining('SRT 字幕仅导出逐字稿'), findsOneWidget);

    await tapAndSettle(tester, find.text('Markdown'));
    expect(
      tester.widget<FilterChip>(find.widgetWithText(FilterChip, '摘要')).selected,
      isFalse,
    );
    expect(
      tester.widget<SwitchListTile>(find.byType(SwitchListTile)).value,
      isFalse,
    );

    // 切回 SRT 字幕并保存文件。
    await tapAndSettle(tester, find.text('SRT 字幕'));
    await tapAndSettle(tester, find.text('保存文件'));
    expect(exportedOptions, hasLength(1));
    expect(
      exportedOptions.single,
      const ClassroomNotesExportOptions(
        format: ClassroomNotesFormat.srt,
        includeSummary: false,
        includeChapters: false,
        includeTranscript: true,
        includeTimestamps: true,
      ),
    );

    // 再次打开导出纯文本并关闭时间戳。
    await tapAndSettle(tester, find.byTooltip('导出课堂笔记'));
    await tapAndSettle(tester, find.text('纯文本'));
    await tapAndSettle(tester, find.text('包含时间戳'));
    await tapAndSettle(tester, find.text('保存文件'));
    expect(exportedOptions.last.format, ClassroomNotesFormat.text);
    expect(exportedOptions.last.includeTimestamps, isFalse);
  });

  testWidgets('逐字稿懒加载失败时在面板内支持重试并完成导出', (tester) async {
    final fixture = await ClassroomFixture.load();
    final capability = MemoryVideoPlaybackCapability();
    var attempts = 0;
    fixture.readTranscript = (subId, guid) async {
      attempts++;
      if (attempts == 1) {
        throw const UiError(
          code: UbaaErrorCode.networkError,
          title: '读取失败',
          message: '网络中断',
        );
      }
      return ClassroomFixture.demo.transcript(subId, guid);
    };

    ClassroomNotesExportOptions? captured;
    setViewport(tester, width: 720, height: 900);
    await pumpClassroom(
      tester,
      ClassroomPlayerPage(
        access: fixture.access(
          playback: capability,
          exportNotes:
              ({
                required metadata,
                summary,
                transcript,
                required options,
                required isCurrent,
              }) async {
                captured = options;
                return const ClassroomNotesExportReceipt(
                  fileName: '课节_笔记.md',
                  byteLen: 1024,
                  includedSummary: true,
                  includedChapters: true,
                  includedTranscript: true,
                );
              },
        ),
        courseId: fixture.data.courseId,
        courseTitle: fixture.data.title,
        session: fixture.period(ClassroomStatus.replay),
      ),
    );

    await tapAndSettle(tester, find.byTooltip('导出课堂笔记'));
    expect(find.text('逐字稿读取失败'), findsOneWidget);
    expect(find.text('重试'), findsOneWidget);

    await tapAndSettle(tester, find.text('重试'));
    expect(attempts, 2);
    expect(find.text('逐字稿读取失败'), findsNothing);

    await tapAndSettle(tester, find.text('保存文件'));
    expect(captured?.includeTranscript, isTrue);
  });

  testWidgets('笔记导出失败且携带 issueId 时在弹窗内展示错误详情入口', (tester) async {
    final fixture = await ClassroomFixture.load();
    final capability = MemoryVideoPlaybackCapability();

    setViewport(tester, width: 420, height: 900);
    await pumpClassroom(
      tester,
      ClassroomPlayerPage(
        access: fixture.access(
          playback: capability,
          exportNotes:
              ({
                required metadata,
                summary,
                transcript,
                required options,
                required isCurrent,
              }) async => throw const UiError(
                code: UbaaErrorCode.internalError,
                title: '导出失败',
                message: '无法写入目标文件',
                issueId: 'UBAA-notes-1',
              ),
        ),
        courseId: fixture.data.courseId,
        courseTitle: fixture.data.title,
        session: fixture.period(ClassroomStatus.replay),
      ),
    );

    await tapAndSettle(tester, find.byTooltip('导出课堂笔记'));
    await tapAndSettle(tester, find.text('保存文件'));

    expect(find.text('无法写入目标文件'), findsOneWidget);
    expect(find.text('错误详情'), findsOneWidget);
  });
}
