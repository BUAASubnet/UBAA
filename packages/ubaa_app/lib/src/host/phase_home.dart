import 'dart:async';

import 'package:clock/clock.dart';
import 'package:flutter/widgets.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/ui.dart';

enum _HostPhaseBucket { splash, login, signingOut, home }

/// 会话和助手绑定变化时重建外壳，业务槽位仍由各页面局部订阅。
class HostPhaseHome extends StatefulWidget {
  const HostPhaseHome({
    required this.session,
    required this.buildLogin,
    required this.buildShell,
    this.splashShownAt,
    this.minimumSplashDuration = Duration.zero,
    this.splashTransitionDuration = Duration.zero,
    super.key,
  });

  final AppSession session;
  final Widget Function() buildLogin;
  final Widget Function() buildShell;
  final DateTime? splashShownAt;
  final Duration minimumSplashDuration;
  final Duration splashTransitionDuration;

  @override
  State<HostPhaseHome> createState() => _HostPhaseHomeState();
}

class _HostPhaseHomeState extends State<HostPhaseHome>
    with SingleTickerProviderStateMixin {
  late _HostPhaseBucket _bucket;
  late DateTime _splashStartedAt;
  bool _holdingSplash = false;
  bool _fadingSplash = false;
  Timer? _splashHoldTimer;
  AnimationController? _splashFadeController;
  Animation<double>? _splashOpacity;

  static _HostPhaseBucket _bucketFor(AppPhase phase) => switch (phase) {
    AppPhase.splash || AppPhase.checkingSession => _HostPhaseBucket.splash,
    AppPhase.login || AppPhase.loggingIn => _HostPhaseBucket.login,
    AppPhase.signingOut => _HostPhaseBucket.signingOut,
    AppPhase.home => _HostPhaseBucket.home,
  };

  late Listenable _signals;

  void _listen(AppSession session) {
    _bucket = _bucketFor(session.phase.value);
    _signals = session.phase..addListener(_onSessionStateChanged);
  }

  @override
  void initState() {
    super.initState();
    _splashStartedAt = widget.splashShownAt ?? clock.now();
    _listen(widget.session);
  }

  @override
  void didUpdateWidget(covariant HostPhaseHome oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.session, widget.session)) {
      _signals.removeListener(_onSessionStateChanged);
      _cancelSplashTransition();
      _listen(widget.session);
    }
  }

  void _cancelSplashTransition() {
    _splashHoldTimer?.cancel();
    _splashHoldTimer = null;
    _holdingSplash = false;
    _fadingSplash = false;
    _splashFadeController?.stop();
  }

  void _beginSplashExit() {
    _splashHoldTimer?.cancel();
    _splashHoldTimer = null;
    final minDuration = widget.minimumSplashDuration;
    if (minDuration > Duration.zero) {
      final elapsed = clock.now().difference(_splashStartedAt);
      final remaining = minDuration - elapsed;
      if (remaining > Duration.zero) {
        _holdingSplash = true;
        _fadingSplash = false;
        _splashHoldTimer = Timer(remaining, _startSplashFade);
        return;
      }
    }
    _startSplashFade(fromTimer: false);
  }

  void _startSplashFade({bool fromTimer = true}) {
    _splashHoldTimer?.cancel();
    _splashHoldTimer = null;
    _holdingSplash = false;
    if (!mounted || _bucket == _HostPhaseBucket.splash) return;
    final duration = widget.splashTransitionDuration;
    final disableAnimations =
        MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    if (duration <= Duration.zero || disableAnimations) {
      _fadingSplash = false;
      if (fromTimer) setState(() {});
      return;
    }
    final controller = _splashFadeController ??=
        AnimationController(
          vsync: this,
          duration: duration,
        )..addStatusListener((status) {
          if (status == AnimationStatus.completed && mounted && _fadingSplash) {
            setState(() => _fadingSplash = false);
          }
        });
    controller.duration = duration;
    _splashOpacity ??= Tween<double>(
      begin: 1,
      end: 0,
    ).animate(CurvedAnimation(parent: controller, curve: Curves.easeOutCubic));
    _fadingSplash = true;
    unawaited(controller.forward(from: 0));
    if (fromTimer) setState(() {});
  }

  void _onSessionStateChanged() {
    if (!mounted) return;
    final next = _bucketFor(widget.session.phase.value);
    if (next == _bucket) return;
    final leavingSplash =
        _bucket == _HostPhaseBucket.splash && next != _HostPhaseBucket.splash;
    final enteringSplash = next == _HostPhaseBucket.splash;
    if (_bucket == _HostPhaseBucket.home && next != _HostPhaseBucket.home) {
      Navigator.maybeOf(context)?.popUntil((route) => route.isFirst);
    }
    _bucket = next;
    if (enteringSplash) {
      _splashStartedAt = clock.now();
      _cancelSplashTransition();
    } else if (leavingSplash) {
      _beginSplashExit();
    }
    setState(() {});
  }

  @override
  void dispose() {
    _splashHoldTimer?.cancel();
    _splashFadeController?.dispose();
    _signals.removeListener(_onSessionStateChanged);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final content = switch (_bucket) {
      _HostPhaseBucket.splash => const UbaaSplashView(),
      _HostPhaseBucket.login => widget.buildLogin(),
      _HostPhaseBucket.signingOut => const UbaaSigningOutView(),
      _HostPhaseBucket.home => widget.buildShell(),
    };
    if (_bucket == _HostPhaseBucket.splash ||
        (!_holdingSplash && !_fadingSplash)) {
      return content;
    }
    return Stack(
      fit: StackFit.expand,
      children: [
        IgnorePointer(ignoring: _holdingSplash, child: content),
        Positioned.fill(
          child: IgnorePointer(
            ignoring: !_holdingSplash,
            child: _fadingSplash && _splashOpacity != null
                ? FadeTransition(
                    opacity: _splashOpacity!,
                    child: const UbaaSplashView(),
                  )
                : const UbaaSplashView(),
          ),
        ),
      ],
    );
  }
}
