import 'models.dart';

/// 页码沿用播放器缩略图的顺序。换页点之前的内容不属于第一页。
int? recordingPageAt(List<ClassroomSlide> slides, int ms) {
  final index = slides.lastIndexWhere((slide) => slide.offsetMs <= ms);
  return index < 0 ? null : index + 1;
}

typedef RecordingSlideText = ({int page, int beginMs, String text, bool local});

enum RecordingSource { transcript, chapter, question, slide }

/// 起点包含在区间内，终点属于下一个区间。课堂问答只有一个时间点。
final class RecordingPassage {
  const RecordingPassage(
    this.source,
    this.start,
    this.end,
    this.text, {
    this.answer,
    this.page,
    this.slideText,
  });
  final RecordingSource source;
  final int start;
  final int? end, page;
  final RecordingSlideText? slideText;
  final String text;
  final String? answer;

  bool contains(int ms) =>
      ms >= start &&
      (end == null
          ? source == RecordingSource.slide || ms == start
          : ms < end!);

  static final _time = RegExp(r'^(?:(\d{1,2}):)?(\d{1,3}):([0-5]\d)$');
  static final _page = RegExp(r'^第\s*(\d+)\s*页$');
  static final _space = RegExp(r'\s+');

  bool matches(String input) {
    final query = input.trim().toLowerCase();
    if (query.isEmpty) return true;
    final stamp = _time.firstMatch(query);
    if (stamp != null) {
      final seconds =
          int.parse(stamp[1] ?? '0') * 3600 +
          int.parse(stamp[2]!) * 60 +
          int.parse(stamp[3]!);
      final ms = seconds * 1000;
      return contains(ms) || start ~/ 1000 == seconds;
    }
    final number = _page.firstMatch(query);
    if (number != null) return page != null && page == int.tryParse(number[1]!);
    final body = [text, ?answer].join('\n').toLowerCase();
    return query.split(_space).every(body.contains);
  }
}

/// 只在本机将讲解关联到换页区间，不把讲解标成图片识别结果。
List<RecordingPassage> recordingTimeline({
  required ClassroomTranscript? transcript,
  required ClassroomSummary? summary,
  required List<ClassroomSlide> slides,
  required Map<int, RecordingSlideText> recognized,
  int? durationMs,
}) {
  final rows = <RecordingPassage>[
    for (final s
        in transcript?.segments ?? const <ClassroomTranscriptSegment>[])
      if (s.beginMs < s.endMs && s.text.trim().isNotEmpty)
        RecordingPassage(
          RecordingSource.transcript,
          s.beginMs,
          s.endMs,
          s.text,
          page: recordingPageAt(slides, s.beginMs),
        ),
    for (final c in summary?.chapters ?? const <ClassroomChapter>[])
      if (c.startMs < c.endMs)
        RecordingPassage(
          RecordingSource.chapter,
          c.startMs,
          c.endMs,
          c.headline,
          answer: c.summary,
        ),
    for (final q in summary?.qa ?? const <ClassroomQuestion>[])
      if (q.question.trim().isNotEmpty && q.answer.trim().isNotEmpty)
        RecordingPassage(
          RecordingSource.question,
          q.startMs,
          null,
          q.question,
          answer: q.answer,
          page: recordingPageAt(slides, q.startMs),
        ),
  ];
  final pages = <RecordingPassage>[];
  for (final (index, slide) in slides.indexed) {
    final start = slide.offsetMs;
    final end = index + 1 < slides.length
        ? slides[index + 1].offsetMs
        : durationMs;
    final result = recognized[index + 1];
    final ocr = result?.beginMs == start ? result : null;
    final content = <String>[
      if (ocr != null) 'PPT 识别（${ocr.local ? '本机' : '模型'}）：${ocr.text}',
      for (final row in rows)
        if (row.source == RecordingSource.chapter && row.contains(start))
          '所在章节：${row.text}',
      for (final row in rows)
        if (row.page == index + 1) '同期讲解：${row.text}${row.answer ?? ''}',
    ];
    pages.add(
      RecordingPassage(
        RecordingSource.slide,
        start,
        end,
        content.join('\n'),
        page: index + 1,
        slideText: ocr,
      ),
    );
  }
  return rows
    ..addAll(pages)
    ..sort((a, b) => a.start.compareTo(b.start));
}
