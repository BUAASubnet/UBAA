import 'package:flutter/material.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_ui/ubaa_ui.dart';

enum _HostPhaseBucket { splash, login, home }

/// 只监听 [AppSession.phase]、[AppSession.needsInteraction] 与 [AppSession.offline]；
/// 业务槽位数据由各页面内部通过局部 [ValueListenableBuilder] 订阅，避免整棵树重建。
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

  @override
  void initState() {
    super.initState();
    _bucket = _bucketFor(widget.session.phase.value);
    widget.session.phase.addListener(_onSessionStateChanged);
    widget.session.needsInteraction.addListener(_onSessionStateChanged);
    widget.session.offline.addListener(_onSessionStateChanged);
    widget.session.user.addListener(_onSessionStateChanged);
    widget.session.mutationEpochListenable.addListener(_onSessionStateChanged);
  }

  @override
  void didUpdateWidget(covariant HostPhaseHome oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.session, widget.session)) {
      oldWidget.session.phase.removeListener(_onSessionStateChanged);
      oldWidget.session.needsInteraction.removeListener(_onSessionStateChanged);
      oldWidget.session.offline.removeListener(_onSessionStateChanged);
      oldWidget.session.user.removeListener(_onSessionStateChanged);
      oldWidget.session.mutationEpochListenable.removeListener(
        _onSessionStateChanged,
      );
      _bucket = _bucketFor(widget.session.phase.value);
      widget.session.phase.addListener(_onSessionStateChanged);
      widget.session.needsInteraction.addListener(_onSessionStateChanged);
      widget.session.offline.addListener(_onSessionStateChanged);
      widget.session.user.addListener(_onSessionStateChanged);
      widget.session.mutationEpochListenable.addListener(
        _onSessionStateChanged,
      );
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
    widget.session.phase.removeListener(_onSessionStateChanged);
    widget.session.needsInteraction.removeListener(_onSessionStateChanged);
    widget.session.offline.removeListener(_onSessionStateChanged);
    widget.session.user.removeListener(_onSessionStateChanged);
    widget.session.mutationEpochListenable.removeListener(
      _onSessionStateChanged,
    );
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => switch (_bucket) {
    _HostPhaseBucket.splash => const UbaaSplashView(),
    _HostPhaseBucket.login => widget.buildLogin(),
    _HostPhaseBucket.home => widget.buildShell(),
  };
}
