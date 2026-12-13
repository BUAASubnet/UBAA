part of 'player_page.dart';

extension _PlayerLearning on _ClassroomPlayerPageState {
  List<Widget> _learningActions() => [
    IconButton(
      tooltip: '本机学习',
      onPressed: _learn,
      icon: const Icon(Icons.manage_search),
    ),
    if (widget.access.study case final study?)
      IconButton(
        tooltip: '课堂问答',
        onPressed: () => _study(study),
        icon: const Icon(Icons.auto_awesome_outlined),
      ),
  ];

  Future<void> _learn() async {
    final session = _session;
    if (session == null || session.status != ClassroomStatus.replay) return;
    _transcript!.ensure();
    _summary!.ensure();
    final duration = _ClassroomPlayerPageState._teacherSource(
      session,
    )?.durationSecs;
    final day = sessionStart(widget.session);
    final result = await Navigator.of(context).push<LearningChoice>(
      MaterialPageRoute(
        builder: (_) => RecordingLearningPage(
          course: widget.courseTitle,
          term: widget.term,
          lesson:
              '${day.year}/${day.month}/${day.day} ${sessionPeriodLabel(widget.session)}',
          transcript: _transcript!,
          summary: _summary!,
          slides: _slides!,
          durationMs: duration == null ? null : duration * 1000,
          access: widget.access,
          recognized: _recognized,
          canSeek: () => mounted && _playback != null,
        ),
      ),
    );
    if (!mounted || !identical(_session, session) || result == null) return;
    final study = widget.access.study;
    if (result.ask && study != null) {
      await _study(study, scope: result.row);
    } else if (!result.ask) {
      await _locateLearning(
        session,
        result.row.source,
        Duration(milliseconds: result.row.start),
      );
    }
  }

  Future<void> _locateLearning(
    ClassroomSession session,
    RecordingSource? source,
    Duration position,
  ) async {
    final slides = session.sources
        .where((s) => s.kind == ClassroomPlaybackKind.slides)
        .firstOrNull;
    if (source != RecordingSource.slide ||
        slides == null ||
        slides == _source) {
      _seekTeacher(position);
      return;
    }
    await _open(slides, startAt: position, play: true);
    if (mounted && _source == slides && _playback != null) _onPlaybackState();
  }

  Future<void> _study(
    RecordingStudyService study, {
    RecordingPassage? scope,
  }) async {
    final session = _session;
    if (session == null || session.status != ClassroomStatus.replay) return;
    final guid = _ClassroomPlayerPageState._teacherSource(
      session,
    )?.resourceGuid;
    if (guid == null || guid.isEmpty) return;
    _transcript!.ensure();
    _summary!.ensure();
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      builder: (_) => RecordingStudySheet(
        service: study,
        scope: scope,
        slides: _slides!,
        courseId: widget.courseId,
        subId: widget.session.subId,
        resourceGuid: guid,
        title: '${widget.courseTitle} · ${_subtitle()}',
        transcript: _transcript!,
        summary: _summary!,
        canSeek: () =>
            mounted && identical(_session, session) && _playback != null,
        seek: (position) {
          if (mounted && identical(_session, session)) {
            _locateLearning(session, scope?.source, position);
          }
        },
      ),
    );
  }
}
