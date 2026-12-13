import 'package:flutter/widgets.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_ui/ubaa_ui.dart';

enum _HostPhaseBucket { splash, login, home }

/// 会话和助手绑定变化时重建外壳，业务槽位仍由各页面局部订阅。
class HostPhaseHome extends StatefulWidget {
  const HostPhaseHome({
    required this.session,
    required this.buildLogin,
    required this.buildShell,
    super.key,
  });

  final AppSession session;
  final Widget Function() buildLogin;
  final Widget Function() buildShell;

  @override
  State<HostPhaseHome> createState() => _HostPhaseHomeState();
}

class _HostPhaseHomeState extends State<HostPhaseHome> {
  late _HostPhaseBucket _bucket;

  static _HostPhaseBucket _bucketFor(
    AppPhase phase, {
    _HostPhaseBucket? current,
  }) => switch (phase) {
    AppPhase.splash || AppPhase.checkingSession => _HostPhaseBucket.splash,
    AppPhase.login => _HostPhaseBucket.login,
    AppPhase.loggingIn =>
      current == _HostPhaseBucket.home
          ? _HostPhaseBucket.home
          : _HostPhaseBucket.login,
    AppPhase.home => _HostPhaseBucket.home,
  };

  late Listenable _signals;

  void _listen(AppSession session) {
    _bucket = _bucketFor(session.phase.value);
    _signals = Listenable.merge([
      session.phase,
      session.needsInteraction,
      session.offline,
      session.user,
      session.mutationEpochListenable,
      session.assistantListenable,
    ])..addListener(_onSessionStateChanged);
  }

  @override
  void initState() {
    super.initState();
    _listen(widget.session);
  }

  @override
  void didUpdateWidget(covariant HostPhaseHome oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.session, widget.session)) {
      _signals.removeListener(_onSessionStateChanged);
      _listen(widget.session);
    }
  }

  void _onSessionStateChanged() {
    if (!mounted) return;
    final next = _bucketFor(widget.session.phase.value, current: _bucket);
    if (_bucket == _HostPhaseBucket.home && next != _HostPhaseBucket.home) {
      Navigator.maybeOf(context)?.popUntil((route) => route.isFirst);
    }
    setState(() => _bucket = next);
  }

  @override
  void dispose() {
    _signals.removeListener(_onSessionStateChanged);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => switch (_bucket) {
    _HostPhaseBucket.splash => const UbaaSplashView(),
    _HostPhaseBucket.login => widget.buildLogin(),
    _HostPhaseBucket.home => widget.buildShell(),
  };
}
