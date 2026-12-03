import 'package:flutter/material.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_ui/ubaa_ui.dart';

enum _HostPhaseBucket { splash, login, home }

class HostPhaseHome extends StatefulWidget {
  const HostPhaseHome({
    required this.controller,
    required this.gradeWatch,
    required this.buildLogin,
    required this.buildShell,
    super.key,
  });

  final AppController controller;
  final GradeScoreWatch gradeWatch;
  final Widget Function() buildLogin;
  final Widget Function() buildShell;

  @override
  State<HostPhaseHome> createState() => _HostPhaseHomeState();
}

class _HostPhaseHomeState extends State<HostPhaseHome> {
  late _HostPhaseBucket _bucket;
  GradeScoreNotice? _lastNotice;
  ConnectionMode? _lastCheckedRoute;

  static _HostPhaseBucket _bucketFor(AppPhase phase) => switch (phase) {
    AppPhase.splash || AppPhase.checkingSession => _HostPhaseBucket.splash,
    AppPhase.login || AppPhase.loggingIn => _HostPhaseBucket.login,
    AppPhase.home => _HostPhaseBucket.home,
  };

  @override
  void initState() {
    super.initState();
    _bucket = _bucketFor(widget.controller.phase);
    _lastNotice = widget.gradeWatch.notice;
    _lastCheckedRoute = widget.gradeWatch.checkedRoute;
    widget.controller.addListener(_onControllerChanged);
    widget.gradeWatch.addListener(_onGradeWatchChanged);
  }

  @override
  void didUpdateWidget(covariant HostPhaseHome oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.controller, widget.controller)) {
      oldWidget.controller.removeListener(_onControllerChanged);
      widget.controller.addListener(_onControllerChanged);
      _bucket = _bucketFor(widget.controller.phase);
    }
    if (!identical(oldWidget.gradeWatch, widget.gradeWatch)) {
      oldWidget.gradeWatch.removeListener(_onGradeWatchChanged);
      widget.gradeWatch.addListener(_onGradeWatchChanged);
      _lastNotice = widget.gradeWatch.notice;
      _lastCheckedRoute = widget.gradeWatch.checkedRoute;
    }
  }

  void _onControllerChanged() {
    if (!mounted) return;
    final next = _bucketFor(widget.controller.phase);
    if (next == _HostPhaseBucket.splash && _bucket == _HostPhaseBucket.splash) {
      return;
    }
    if (_bucket == _HostPhaseBucket.home && next != _HostPhaseBucket.home) {
      Navigator.maybeOf(context)?.popUntil((route) => route.isFirst);
    }
    setState(() => _bucket = next);
  }

  void _onGradeWatchChanged() {
    if (!mounted) return;
    final notice = widget.gradeWatch.notice;
    final route = widget.gradeWatch.checkedRoute;
    if (notice == _lastNotice && route == _lastCheckedRoute) return;
    _lastNotice = notice;
    _lastCheckedRoute = route;
    if (_bucket == _HostPhaseBucket.home) {
      setState(() {});
    }
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onControllerChanged);
    widget.gradeWatch.removeListener(_onGradeWatchChanged);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => switch (_bucket) {
    _HostPhaseBucket.splash => const UbaaSplashView(),
    _HostPhaseBucket.login => widget.buildLogin(),
    _HostPhaseBucket.home => widget.buildShell(),
  };
}
