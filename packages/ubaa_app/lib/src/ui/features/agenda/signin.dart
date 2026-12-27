part of 'view.dart';

extension AgendaSignin on AgendaViewState {
  DateTime get now {
    final value = widget.now ?? campusDate((widget.agendaClock ?? clock).now());
    return DateTime.utc(
      value.year,
      value.month,
      value.day,
      value.hour,
      value.minute,
      value.second,
      value.millisecond,
      value.microsecond,
    );
  }

  void _updateSigninTick() {
    if (widget.visible && _tickerEnabled && widget.now == null) {
      _signinTick ??= Timer.periodic(const Duration(minutes: 1), (_) {
        if (!mounted) return;
        update(() {});
        if (_needsTimeRefresh(now)) unawaited(load(silent: true));
      });
    } else {
      _signinTick?.cancel();
      _signinTick = null;
    }
  }

  SigninClass? _onlineSignin(AgendaNavigation navigation, DateTime current) {
    final date = homeDateKey(current);
    if (navigation.date != date) return null;
    return freshSigninClass(
      widget.signinState,
      courseId: navigation.courseId,
      date: date,
    );
  }

  Widget? _signinAction(AgendaEntry entry) {
    final school = entry.school;
    if (school == null || school.navigation.feature != AgendaFeature.signin)
      return null;
    final current = now;
    final course =
        _onlineSignin(school.navigation, current) ??
        SigninClass(
          courseId: school.navigation.courseId ?? '',
          courseName: school.title,
          classBeginTime:
              agendaCachedStart(
                entry,
              )?.toIso8601String().replaceFirst('Z', '') ??
              '',
          classEndTime:
              agendaCachedEnd(entry)?.toIso8601String().replaceFirst('Z', '') ??
              '',
          signStatus: school.upstreamStatus.signStatus,
          signinEligibility: ActionEligibility.unknown,
        );
    return switch (signinPhase(course, current)) {
      SigninPhase.ended => const UiTag('未签到'),
      final phase => SigninQrButton(
        key: ValueKey(school.key),
        phase: phase,
        onScan: widget.signin.scan == null
            ? null
            : (confirmMismatch) => _scanSignin(school, confirmMismatch),
        onOpen: widget.signin.fetchQr == null
            ? null
            : () => _openSigninQr(school),
      ),
    };
  }

  Future<ActionResult?> _scanSignin(
    SchoolAgendaItem school,
    Future<bool> Function() confirmMismatch,
  ) async {
    final current = now;
    final course = _onlineSignin(school.navigation, current);
    final scan = widget.signin.scan;
    if (!widget.visible ||
        course == null ||
        scan == null ||
        signinPhase(course, current) != SigninPhase.open) {
      return null;
    }
    return scan(course.normalizedSigninTarget!, confirmMismatch);
  }

  Future<void> _openSigninQr(SchoolAgendaItem school) async {
    final current = now;
    final course = _onlineSignin(school.navigation, current);
    final fetch = widget.signin.fetchQr;
    if (!widget.visible || course == null || fetch == null) return;
    final phase = signinPhase(course, current);
    if (!phase.canOpenQr) return;
    final target = course.normalizedSigninTarget!;
    final check = phase.isCompleted ? null : widget.signin.checkStatus;
    await showSigninQrSheet(
      context,
      courseTitle: school.title,
      fetch: (offset) => fetch(target, offset),
      save: widget.signin.saveQr,
      closeWhenSigned: check == null ? null : () => check(target),
    );
  }
}
