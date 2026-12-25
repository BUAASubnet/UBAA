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
    if (widget.visible &&
        _tickerEnabled &&
        widget.now == null &&
        (widget.signin.fetchQr != null || widget.signin.scan != null)) {
      _signinTick ??= Timer.periodic(
        const Duration(minutes: 1),
        (_) => update(() {}),
      );
    } else {
      _signinTick?.cancel();
      _signinTick = null;
    }
  }

  SigninPresentation? _onlineSignin(
    AgendaNavigation navigation,
    DateTime current,
  ) {
    final date = homeDateKey(current);
    if (navigation.date != date) return null;
    return freshSigninDetail(
          widget.signinSnapshot,
          courseId: navigation.courseId,
          date: date,
        )?.presentation
        as SigninPresentation?;
  }

  Widget? _signinAction(AgendaEntry entry) {
    final school = entry.school;
    if (school == null || school.navigation.feature != AgendaFeature.signin)
      return null;
    final current = now;
    final course =
        _onlineSignin(school.navigation, current) ??
        SigninPresentation(
          courseId: school.navigation.courseId ?? '',
          classBeginTime:
              agendaCachedStart(
                entry,
              )?.toIso8601String().replaceFirst('Z', '') ??
              '',
          classEndTime:
              agendaCachedEnd(entry)?.toIso8601String().replaceFirst('Z', '') ??
              '',
          signStatus: school.upstreamStatus.signStatus,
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
    return scan(course.actionTarget!.trim(), confirmMismatch);
  }

  Future<void> _openSigninQr(SchoolAgendaItem school) async {
    final current = now;
    final course = _onlineSignin(school.navigation, current);
    final fetch = widget.signin.fetchQr;
    if (!widget.visible || course == null || fetch == null) return;
    final phase = signinPhase(course, current);
    if (!phase.canOpenQr) return;
    final target = course.actionTarget!.trim();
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
