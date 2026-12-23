part of 'chat.dart';

extension on _AiChatPageState {
  VoidCallback? _localPage(String command) {
    if (command == 'policy') {
      return () =>
          _open<void>(const PrivacyPolicyPage(policy: bundledPrivacyPolicy));
    }
    if (command == 'history') return _history;
    if (command == 'models') return _settings;
    if (command == 'memories') return _memories;
    return null;
  }

  AssistantHostActions? _hostActions(
    AiChatTurn turn,
    AiService service,
    bool Function() active,
    AiEventSink event,
  ) {
    final shell = widget.device?.call();
    if (shell == null) return null;
    final revision = _scope.value;
    final route = ModalRoute.of(context);
    bool current() =>
        mounted &&
        active() &&
        _scope.value == revision &&
        route?.isCurrent == true &&
        shell.current();
    return AssistantActions(
      context,
      _scope,
      shell,
      () => _recipient(service, turn.profile, current),
      current,
      onInteraction: () => event(AiActivity.appAction, AiPhase.interaction),
      navigate: (link) => turn.destination = () {
        if (widget.onNavigateLink case final onNavigate?) {
          onNavigate(link);
        } else {
          Navigator.pop(context, link);
        }
      },
      localPage: (page) {
        final open = _localPage(page);
        return open == null ? null : () => turn.destination = open;
      },
    );
  }
}

Future<bool> _recipient(
  AiService service,
  AiModelProfile expected,
  bool Function() active,
) async {
  if (!active()) return false;
  final now = (await service.profiles()).firstOrNull;
  return active() &&
      now != null &&
      now.name == expected.name &&
      now.matchesTask(expected);
}

Future<void> _finishNavigation(
  BuildContext context,
  AiService service,
  AiModelProfile profile,
  bool Function() active,
  VoidCallback go,
) async {
  final route = ModalRoute.of(context);
  try {
    if (await _recipient(
      service,
      profile,
      () => active() && route?.isCurrent == true,
    )) {
      go();
    }
  } on AiException {
    return;
  }
}
