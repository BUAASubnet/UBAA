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
