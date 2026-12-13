import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui show ImageByteFormat, instantiateImageCodec;

import 'package:flutter/material.dart';
import 'package:ubaa_domain/ubaa_domain.dart';

import '../coursework/spoc_classroom_access.dart' show SpocClassroomAccess;
import 'classroom_format.dart' show mediaClock;
import 'classroom_panels.dart' show ClassroomLoad;

part 'recording_note.dart';
part 'recording_ocr.dart';

typedef LearningChoice = ({RecordingPassage row, bool ask});

enum _Filter {
  all('全部'),
  transcript('逐字稿'),
  chapter('章节'),
  slide('PPT'),
  quiz('自测');

  const _Filter(this.label);
  final String label;

  bool accepts(RecordingPassage row) => switch (this) {
    _Filter.all => true,
    _Filter.transcript => row.source == RecordingSource.transcript,
    _Filter.chapter => row.source == RecordingSource.chapter,
    _Filter.slide => row.source == RecordingSource.slide,
    _Filter.quiz =>
      row.answer?.trim().isNotEmpty == true && row.text.trim().isNotEmpty,
  };
}

String _clock(int ms) => mediaClock(Duration(milliseconds: ms));
String _source(RecordingPassage row) => switch (row.source) {
  RecordingSource.transcript => '逐字稿',
  RecordingSource.chapter => '章节',
  RecordingSource.question => '课堂问答',
  RecordingSource.slide => 'PPT 第 ${row.page} 页',
};

/// 独立于临时问答。只在用户确认收藏时访问账号的个人记忆。
class RecordingLearningPage extends StatefulWidget {
  const RecordingLearningPage({
    super.key,
    required this.course,
    required this.term,
    required this.lesson,
    required this.transcript,
    required this.summary,
    required this.slides,
    required this.access,
    required this.recognized,
    required this.durationMs,
    required this.canSeek,
  });
  final String course, lesson;
  final String? term;
  final int? durationMs;
  final ClassroomLoad<ClassroomTranscript> transcript;
  final ClassroomLoad<ClassroomSummary> summary;
  final ClassroomLoad<ClassroomSlides> slides;
  final SpocClassroomAccess access;
  final Map<int, RecordingSlideText> recognized;
  RecordingStudyService? get service => access.study;
  final bool Function() canSeek;
  @override
  State<RecordingLearningPage> createState() => _RecordingLearningPageState();
}

class _RecordingLearningPageState extends State<RecordingLearningPage>
    with _SlideRecognition {
  StreamSubscription<void>? _changes;
  final _query = TextEditingController();
  final _scroll = ScrollController();
  final _revealed = <RecordingPassage>{};
  final _checks = <RecordingPassage, bool>{};
  late final _loads = Listenable.merge([
    widget.transcript.state,
    widget.summary.state,
    widget.slides.state,
  ]);
  var _filter = _Filter.all;
  var _rows = <RecordingPassage>[];
  RecordingPassage? _editing;

  bool get _quiz => _filter == _Filter.quiz;

  @override
  void initState() {
    super.initState();
    widget.access.studyBinding?.addListener(_bindStudy);
    _listenStudy();
    _loads.addListener(_refresh);
    _refresh();
  }

  void _listenStudy() {
    _changes = widget.service?.recordingInvalidated.listen(
      (_) => _invalidateStudy(),
    );
  }

  void _bindStudy() {
    unawaited(_changes?.cancel());
    _listenStudy();
    _invalidateStudy();
  }

  void _invalidateStudy() {
    if (!mounted || _invalid) return;
    _editing = null;
    _cancelVision();
    widget.recognized.removeWhere((_, value) => !value.local);
    _refresh();
  }

  @override
  void dispose() {
    widget.access.studyBinding?.removeListener(_bindStudy);
    _invalid = true;
    unawaited(_vision?.cancel());
    _loads.removeListener(_refresh);
    unawaited(_changes?.cancel());
    _scroll.dispose();
    _query.dispose();
    super.dispose();
  }

  @override
  void _refresh() {
    final previous = _rows;
    final rows = recordingTimeline(
      transcript: widget.transcript.state.value.data,
      summary: widget.summary.state.value.data,
      slides: widget.slides.state.value.data?.slides ?? const [],
      recognized: widget.recognized,
      durationMs: widget.durationMs,
    );
    // 识别结果或 PPT 稍后到达时，保留已经核对过的题目。
    final questions = {
      for (final row in previous.where(_Filter.quiz.accepts))
        (row.source, row.start, row.text, row.answer): row,
    };
    setState(() {
      _rows = [
        for (final row in rows)
          questions[(row.source, row.start, row.text, row.answer)] ?? row,
      ];
    });
  }

  Widget _editor(RecordingPassage editing) => _RecordingNote(
    row: editing,
    course: widget.course,
    lesson: widget.lesson,
    term: widget.term,
    memories: (widget.service as AiService).memories,
    onClose: (saved) {
      setState(() => _editing = null);
      if (saved) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('已收藏到个人记忆的学习经历')));
      }
    },
  );

  @override
  Widget build(BuildContext context) {
    if (_preview case final preview?) return _confirmImage(preview);
    if (_editing case final row?) return _editor(row);
    final results = _rows
        .where((row) => _filter.accepts(row) && row.matches(_query.text))
        .toList();
    final loads = [
      widget.transcript.state.value,
      widget.summary.state.value,
      widget.slides.state.value,
    ];
    final loading = loads.any((s) => s.connectionState != ConnectionState.done);
    return Scaffold(
      appBar: AppBar(title: const Text('本机学习')),
      body: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: TextField(
                controller: _query,
                onChanged: (_) {
                  if (_scroll.hasClients) _scroll.jumpTo(0);
                  setState(() {});
                },
                decoration: const InputDecoration(
                  prefixIcon: Icon(Icons.search),
                  hintText: '关键词、03:20 或第 2 页',
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: Wrap(
                spacing: 6,
                children: [
                  for (final filter in _Filter.values)
                    ChoiceChip(
                      label: Text(filter.label),
                      selected: filter == _filter,
                      showCheckmark: false,
                      onSelected: (_) {
                        if (_scroll.hasClients) _scroll.jumpTo(0);
                        setState(() {
                          _filter = filter;
                          _query.clear();
                        });
                      },
                    ),
                ],
              ),
            ),
            if (loading) const LinearProgressIndicator(),
            if (loads.any((s) => s.hasError)) const Text('部分资料读取失败，仅检索已加载的内容。'),
            Expanded(
              child: ListView.builder(
                controller: _scroll,
                keyboardDismissBehavior:
                    ScrollViewKeyboardDismissBehavior.onDrag,
                padding: const EdgeInsets.all(12),
                itemCount: results.length + 1,
                itemBuilder: (context, i) {
                  if (i == 0) {
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (_quiz) _analysis(),
                        if (_filter == _Filter.slide) _recognitionControls(),
                        if (!loading && results.isEmpty)
                          Text(_quiz ? '没有匹配的课堂问答或章节自测题。' : '没有找到匹配的课堂资料。'),
                      ],
                    );
                  }
                  return _card(results[i - 1]);
                },
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _analysis() {
    final weak = _checks.keys.where((q) => !_checks[q]!);
    final byChapter = <String, int>{};
    final chapters = _rows.where((r) => r.source == RecordingSource.chapter);
    for (final q in weak) {
      final chapter = chapters.where((c) => c.contains(q.start)).firstOrNull;
      final key = chapter?.text ?? '未分章';
      byChapter[key] = (byChapter[key] ?? 0) + 1;
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text('先尝试作答或复述章节，再对照课堂原文自评。结果只保留到离开本机学习。'),
        Text(
          '本次自测 ${_checks.length} 项 · 需复习 ${weak.length} 项',
          style: Theme.of(context).textTheme.titleMedium,
        ),
        for (final entry in byChapter.entries)
          Text('${entry.key}：${entry.value} 项没答对'),
        for (final row in weak)
          TextButton.icon(
            onPressed: widget.canSeek() ? () => _return(row) : null,
            icon: const Icon(Icons.replay),
            label: Text('回看 ${_clock(row.start)} · ${row.text}'),
          ),
      ],
    );
  }

  void _return(RecordingPassage row, {bool ask = false}) {
    _invalid = true;
    Navigator.pop<LearningChoice>(context, (row: row, ask: ask));
  }

  Widget _card(RecordingPassage row) {
    final slide = row.source == RecordingSource.slide;
    final revealed = !_quiz || _revealed.contains(row);
    final text = [
      if (row.text.isNotEmpty) row.text,
      if (revealed) ?row.answer,
    ].join('\n');
    final title = '${_source(row)} · ${_clock(row.start)}';
    return Card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ListTile(
            title: Text(title),
            subtitle: Text(text.isEmpty ? '暂无同期文字' : text),
            onTap: widget.canSeek() ? () => _return(row) : null,
            trailing: widget.service is AiService
                ? IconButton(
                    tooltip: '收藏知识点',
                    icon: const Icon(Icons.bookmark_add_outlined),
                    onPressed: () => setState(() => _editing = row),
                  )
                : null,
          ),
          if (_quiz)
            Wrap(
              children: [
                if (!revealed)
                  TextButton(
                    onPressed: () => setState(() => _revealed.add(row)),
                    child: const Text('对照答案'),
                  )
                else
                  for (final correct in [false, true])
                    ChoiceChip(
                      label: Text(correct ? '答对了' : '没答对'),
                      selected: _checks[row] == correct,
                      onSelected: (_) => setState(() => _checks[row] = correct),
                    ),
              ],
            ),
          if (slide ||
              (!_quiz &&
                  row.source == RecordingSource.chapter &&
                  widget.service != null))
            Wrap(
              children: [
                if (slide && _filter == _Filter.slide)
                  _recognizeAction(row.page!),
                if (widget.service != null)
                  TextButton(
                    onPressed: () => _return(row, ask: true),
                    child: Text(slide ? '问这一页' : '问这一章'),
                  ),
              ],
            ),
        ],
      ),
    );
  }
}
