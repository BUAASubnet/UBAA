part of 'chat.dart';

extension on _AiChatPageState {
  VoidCallback? _guidePage(AiGuideCommand command) {
    if (command == AiGuideCommand.policy) {
      return () =>
          _open<void>(const PrivacyPolicyPage(policy: bundledPrivacyPolicy));
    }
    if (command == AiGuideCommand.history) return _history;
    if (command == AiGuideCommand.models) return _settings;
    if (!_temporary &&
        (command == AiGuideCommand.memories ||
            command == AiGuideCommand.syncSettings)) {
      return () => _settings(command);
    }
    if (command == AiGuideCommand.files && widget.files != null) {
      return _openFiles;
    }
    return null;
  }

  AiAgendaTurn _agendaTurn(
    AiChatTurn turn,
    AiStudySelection? selection,
    bool Function() active,
  ) => AiAgendaTurn(
    session: _agendaSession,
    selection: selection,
    number: ++_number,
    confirm: (before, after) async {
      if (!active()) return false;
      final ok = await confirmAgenda(context, _scope, before, after);
      return ok && active();
    },
    reviewTask: (task, completed, school) async {
      if (!active()) return false;
      final ok = await confirmAgenda(
        context,
        _scope,
        task,
        null,
        mark: (completed: completed, school: school),
      );
      return ok && active();
    },
    reviewSeries: (review) async {
      if (!active()) return false;
      final ok = await confirmAgenda(
        context,
        _scope,
        review.before,
        review.after,
        series: review.summary,
        check: (conflicts: review.conflicts, incomplete: review.incomplete),
      );
      return ok && active();
    },
    review: (before, after, conflicts, incomplete) async {
      if (!active()) return false;
      final ok = await confirmAgenda(
        context,
        _scope,
        before,
        after,
        check: (conflicts: conflicts, incomplete: incomplete),
      );
      return ok && active();
    },
    onReceipt: (status, unsaved) {
      if (!mounted || _active != turn) return;
      turn.receipt = status;
      turn.historyUnsaved = unsaved;
    },
  );

  AiGuideRun _guideRun(
    AiChatTurn turn,
    AiService service,
    bool Function() active,
    AiEventSink event,
  ) =>
      (plan, valid) => guideInteraction(
        context,
        _scope,
        GuideSession(
          prompt: turn.prompt,
          shell: () => widget.device?.call(),
          full: turn.profile.fullAccess,
          onPhase: (phase) => event(AiActivity.guide, phase),
          readOnly: false,
          current: () => guideRecipient(service, turn.profile, active),
          navigate: (link) =>
              turn.destination = () => Navigator.pop(context, link),
          localPage: (command) {
            final page = _guidePage(command);
            return page == null ? null : () => turn.destination = page;
          },
        ),
      )(plan, valid);
}
