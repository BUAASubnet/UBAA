import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_bindings/ubaa_bindings.dart' as rust;

void main() {
  const metadata = ClassroomNotesMetadata(
    courseTitle: '数学分析',
    sessionTitle: '第3周 第1,2节',
    startSecs: 1795672800,
    endSecs: 1795678800,
    room: '沙河教3-201',
    lecturer: '张老师',
  );
  const summary = ClassroomSummary(
    summary: '导数定义与求导法则',
    keywords: ['导数'],
    qa: [ClassroomQuestion(question: '何时可导', answer: '看极限', startMs: 65000)],
    chapters: [
      ClassroomChapter(
        startMs: 0,
        endMs: 60000,
        headline: '导数定义',
        summary: '瞬时变化率',
      ),
    ],
  );
  const transcript = ClassroomTranscript(
    segments: [
      ClassroomTranscriptSegment(beginMs: 2000, endMs: 5000, text: '大家好。'),
    ],
  );
  const options = ClassroomNotesExportOptions(
    format: ClassroomNotesFormat.markdown,
    includeSummary: true,
    includeChapters: true,
    includeTranscript: true,
    includeTimestamps: true,
  );

  test('格式化内容并写入 UTF-8 文件后交付保存回执', () async {
    final dir = await Directory.systemTemp.createTemp('ubaa-notes-export-ok-');
    addTearDown(() async {
      if (await dir.exists()) await dir.delete(recursive: true);
    });
    final targetPath = '${dir.path}/notes.md';
    final saver = _MemorySaver(targetPath);

    rust.ClassSummary? receivedSummary;
    rust.Transcript? receivedTranscript;
    final receipt = await exportClassroomNotes(
      metadata: metadata,
      summary: summary,
      transcript: transcript,
      options: options,
      saver: saver,
      isCurrent: () => true,
      format: ({required metadata, summary, transcript, required options}) {
        receivedSummary = summary;
        receivedTranscript = transcript;
        return const rust.FormattedClassroomNotes(
          content: '# 数学分析\n\n大家好。\n',
          suggestedFilename: '数学分析_第3周 第1,2节_课堂笔记.md',
          includedSummary: true,
          includedChapters: true,
          includedTranscript: true,
          chapterCount: 1,
          qaCount: 1,
          transcriptSegments: 1,
        );
      },
    );

    expect(receivedSummary?.summary, '导数定义与求导法则');
    expect(receivedTranscript?.segments.single.text, '大家好。');
    expect(saver.selectedName, '数学分析_第3周 第1,2节_课堂笔记.md');
    expect(saver.destination!.delivered, isTrue);
    expect(saver.destination!.discarded, isFalse);
    expect(await File(targetPath).readAsString(), '# 数学分析\n\n大家好。\n');
    expect(receipt?.fileName, '数学分析_第3周 第1,2节_课堂笔记.md');
    expect(receipt?.byteLen, utf8.encode('# 数学分析\n\n大家好。\n').length);
    expect(receipt?.includedSummary, isTrue);
    expect(receipt?.includedChapters, isTrue);
    expect(receipt?.includedTranscript, isTrue);
  });

  test('取消保存返回 null，交付失败时回收目标并抛出原错误', () async {
    final cancelled = await exportClassroomNotes(
      metadata: metadata,
      summary: summary,
      transcript: transcript,
      options: options,
      saver: _MemorySaver(null),
      isCurrent: () => true,
      format: ({required metadata, summary, transcript, required options}) =>
          const rust.FormattedClassroomNotes(
            content: 'ok',
            suggestedFilename: '笔记.md',
            includedSummary: true,
            includedChapters: false,
            includedTranscript: false,
            chapterCount: 0,
            qaCount: 0,
            transcriptSegments: 0,
          ),
    );
    expect(cancelled, isNull);

    final dir = await Directory.systemTemp.createTemp('ubaa-notes-export-err-');
    addTearDown(() async {
      if (await dir.exists()) await dir.delete(recursive: true);
    });
    final failSaver = _MemorySaver(
      '${dir.path}/notes.md',
      deliverError: const UiError(
        code: UbaaErrorCode.invalidInput,
        title: '保存失败',
        message: '磁盘空间不足',
      ),
    );
    await expectLater(
      exportClassroomNotes(
        metadata: metadata,
        summary: summary,
        transcript: transcript,
        options: options,
        saver: failSaver,
        isCurrent: () => true,
        format: ({required metadata, summary, transcript, required options}) =>
            const rust.FormattedClassroomNotes(
              content: 'ok',
              suggestedFilename: '笔记.md',
              includedSummary: true,
              includedChapters: false,
              includedTranscript: false,
              chapterCount: 0,
              qaCount: 0,
              transcriptSegments: 0,
            ),
      ),
      throwsA(
        isA<UiError>().having((error) => error.message, 'message', '磁盘空间不足'),
      ),
    );
    expect(failSaver.destination!.discarded, isTrue);
  });

  test('格式化抛 BridgeError 时映射为 UiError 且不打开保存面板', () async {
    final saver = _MemorySaver('unused.md');
    await expectLater(
      exportClassroomNotes(
        metadata: metadata,
        options: options,
        saver: saver,
        isCurrent: () => true,
        format: ({required metadata, summary, transcript, required options}) =>
            throw const rust.BridgeError(
              code: rust.BridgeErrorCode.invalidInput,
              kind: rust.BridgeErrorKind.input,
              retryable: false,
              message: '所选内容在本节暂无可用数据',
            ),
      ),
      throwsA(
        isA<UiError>().having(
          (error) => error.code,
          'code',
          UbaaErrorCode.invalidInput,
        ),
      ),
    );
    expect(saver.selectedName, isNull);
  });
}

final class _MemorySaver implements BhpanFileSaver {
  _MemorySaver(this.path, {this.deliverError});

  final String? path;
  final Object? deliverError;
  String? selectedName;
  _MemoryDestination? destination;

  @override
  Future<BhpanDownloadDestination?> select(
    String name,
    bool Function() isCurrent,
  ) async {
    selectedName = name;
    final target = path;
    if (target == null) return null;
    return destination = _MemoryDestination(target, deliverError: deliverError);
  }
}

final class _MemoryDestination implements BhpanDownloadDestination {
  _MemoryDestination(this.path, {this.deliverError});

  @override
  final String path;
  final Object? deliverError;
  var delivered = false;
  var discarded = false;

  @override
  bool get overwrite => true;

  @override
  Future<void> deliver(bool Function() isCurrent) async {
    if (deliverError case final error?) throw error;
    delivered = true;
  }

  @override
  Future<void> discard() async => discarded = true;
}
