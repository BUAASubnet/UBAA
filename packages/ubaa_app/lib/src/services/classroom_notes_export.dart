import 'dart:convert';
import 'dart:io';

import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart'
    show PanicException;
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/platform.dart' show BhpanFileSaver;
import 'package:ubaa_bindings/ubaa_bindings.dart'
    as rust
    show
        BridgeClient,
        BridgeError,
        ClassChapter,
        ClassQuestion,
        ClassSummary,
        ClassroomNotesExportOptions,
        ClassroomNotesMetadata,
        FormattedClassroomNotes,
        Transcript,
        TranscriptSegment;

import '../bridge/support/mapping.dart' show bridgeMapError;
import '../controller/error_mapper.dart' show UbaaErrorMapper;

typedef ClassroomNotesFormatter =
    rust.FormattedClassroomNotes Function({
      required rust.ClassroomNotesMetadata metadata,
      rust.ClassSummary? summary,
      rust.Transcript? transcript,
      required rust.ClassroomNotesExportOptions options,
    });

/// 使用 Core 单一格式化实现生成课堂摘要/章节/逐字稿文本，并通过跨平台保存器写入本地文件。
Future<ClassroomNotesExportReceipt?> exportClassroomNotes({
  required ClassroomNotesMetadata metadata,
  ClassroomSummary? summary,
  ClassroomTranscript? transcript,
  required ClassroomNotesExportOptions options,
  required BhpanFileSaver saver,
  required bool Function() isCurrent,
  ClassroomNotesFormatter? format,
}) async {
  final rust.FormattedClassroomNotes formatted;
  try {
    formatted = (format ?? rust.BridgeClient.formatClassroomNotes)(
      metadata: metadata,
      summary: summary == null ? null : _toRustSummary(summary),
      transcript: transcript == null ? null : _toRustTranscript(transcript),
      options: options,
    );
  } on rust.BridgeError catch (error, stack) {
    Error.throwWithStackTrace(
      UbaaErrorMapper.fromObject(bridgeMapError(error)),
      stack,
    );
  } on PanicException catch (_, stack) {
    Error.throwWithStackTrace(
      UbaaErrorMapper.fromCode(UbaaErrorCode.internalError),
      stack,
    );
  }

  if (!isCurrent()) return null;
  final destination = await saver.select(
    formatted.suggestedFilename,
    isCurrent,
  );
  if (destination == null) return null;

  final bytes = utf8.encode(formatted.content);
  try {
    await File(destination.path).writeAsBytes(bytes, flush: true);
    await destination.deliver(isCurrent);
    return ClassroomNotesExportReceipt(
      fileName: formatted.suggestedFilename,
      byteLen: bytes.length,
      includedSummary: formatted.includedSummary,
      includedChapters: formatted.includedChapters,
      includedTranscript: formatted.includedTranscript,
    );
  } on Object {
    await destination.discard();
    rethrow;
  }
}

rust.ClassSummary _toRustSummary(ClassroomSummary summary) => rust.ClassSummary(
  summary: summary.summary,
  keywords: summary.keywords,
  qa: [
    for (final item in summary.qa)
      rust.ClassQuestion(
        question: item.question,
        answer: item.answer,
        startMs: item.startMs,
      ),
  ],
  chapters: [
    for (final chapter in summary.chapters)
      rust.ClassChapter(
        startMs: chapter.startMs,
        endMs: chapter.endMs,
        headline: chapter.headline,
        summary: chapter.summary,
      ),
  ],
);

rust.Transcript _toRustTranscript(ClassroomTranscript transcript) =>
    rust.Transcript(
      segments: [
        for (final segment in transcript.segments)
          rust.TranscriptSegment(
            beginMs: segment.beginMs,
            endMs: segment.endMs,
            text: segment.text,
          ),
      ],
    );
