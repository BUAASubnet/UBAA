import 'package:flutter/foundation.dart';
import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_app/domain.dart';

import 'package:ubaa_app/platform.dart'
    show LocalDiagnostics, DiagnosticOperation;
import '../controller/diagnostic_calls.dart';
import '../bridge/bridge_adapter.dart';
import '../bridge/bridge_exceptions.dart';

/// 交互式图片验证码登录状态机（仅存于内存，取消或完成时释放像素帧）。
final class InteractiveLoginFlow {
  InteractiveLoginFlow(this.diagnostics);
  final LocalDiagnostics diagnostics;
  final ValueNotifier<LoginVerificationState?> verification =
      ValueNotifier<LoginVerificationState?>(null);

  InteractiveLoginSessionClient? _client;
  InteractiveLoginAttempt? _attempt;
  LoginInput? _input;
  bool _inPlace = false;
  bool _triggerStartupRevalidation = true;
  bool _disposed = false;

  ConnectionMode? selectedRoute;

  Future<BridgeLoginOutcome> complete(
    InteractiveLoginSessionClient client,
    InteractiveLoginAttempt attempt,
  ) {
    selectedRoute = attempt.readyRoute;
    return client.completeInteractiveLogin(attempt);
  }

  bool get hasPending => _attempt != null;
  bool get isInPlace => _inPlace;
  LoginInput? get pendingInput => _input;
  bool get triggerStartupRevalidation => _triggerStartupRevalidation;

  void attachPending({
    required InteractiveLoginSessionClient client,
    required InteractiveLoginAttempt attempt,
    required LoginInput input,
    required bool inPlace,
    required bool triggerStartupRevalidation,
  }) {
    _replaceAttempt(attempt);
    _client = client;
    _input = input;
    _inPlace = inPlace;
    _triggerStartupRevalidation = triggerStartupRevalidation;
  }

  Future<BridgeLoginOutcome?> startInPlace({
    required BridgeSessionClient client,
    required LoginInput input,
    required bool Function() isCurrent,
    required UiError Function(Iterable<UiError>) failure,
  }) async {
    if (client is! InteractiveLoginSessionClient) {
      return client.login(input.username, input.password);
    }
    final interactive = client as InteractiveLoginSessionClient;
    _client = interactive;
    var awaitingCaptcha = false;
    try {
      final attempt = await interactive.startInteractiveLogin(
        input.username,
        input.password,
      );
      if (!isCurrent()) {
        attempt.verification.releaseFrames();
        return null;
      }
      if (attempt.needsCaptcha) {
        awaitingCaptcha = true;
        attachPending(
          client: interactive,
          attempt: attempt,
          input: input,
          inPlace: true,
          triggerStartupRevalidation: false,
        );
        return null;
      }
      _attempt = attempt;
      if (attempt.isReady) {
        return await complete(interactive, attempt);
      }
      throw BackendException.fromUi(
        failure(
          attempt.verification.routes.map((r) => r.error).whereType<UiError>(),
        ),
      );
    } finally {
      if (isCurrent() && !awaitingCaptcha) clear(cancelRemote: false);
    }
  }

  void setAnswer(ConnectionMode route, String answer) {
    final current = verification.value;
    if (_disposed || current == null) return;
    verification.value = LoginVerificationState(
      routes: [
        for (final item in current.routes)
          item.route == route ? item.withAnswer(answer) : item,
      ],
      profile: current.profile,
      requiredRoute: current.requiredRoute,
    );
  }

  Future<void> refresh(ConnectionMode route) async {
    final client = _client;
    final attempt = _attempt;
    final current = verification.value;
    if (_disposed || client == null || attempt == null || current == null) {
      return;
    }
    verification.value = LoginVerificationState(
      routes: [
        for (final item in current.routes)
          item.route == route ? item.cleared(refreshing: true) : item,
      ],
      profile: current.profile,
      requiredRoute: current.requiredRoute,
    );
    final watch = Stopwatch()..start();
    try {
      final next = await client.refreshInteractiveCaptcha(attempt, route);
      if (_disposed || !identical(_attempt, attempt)) {
        next.verification.releaseFrames();
        return;
      }
      _replaceAttempt(next);
    } on Object catch (error, stack) {
      if (_disposed || !identical(_attempt, attempt)) return;
      final latest = verification.value;
      if (latest == null) return;
      verification.value = LoginVerificationState(
        routes: [
          for (final item in latest.routes)
            item.route == route
                ? item.cleared(
                    error: diagnostics.capture(
                      _inPlace
                          ? DiagnosticOperation.reauthentication
                          : DiagnosticOperation.login,
                      error,
                      stack,
                      elapsed: watch.elapsed,
                    ),
                  )
                : item,
        ],
        profile: latest.profile,
        requiredRoute: latest.requiredRoute,
      );
    }
  }

  Future<({BridgeLoginOutcome? outcome, InteractiveLoginAttempt? next})>
  submit() async {
    final client = _client;
    final attempt = _attempt;
    final input = _input;
    final current = verification.value;
    if (_disposed ||
        client == null ||
        attempt == null ||
        input == null ||
        current == null) {
      return (outcome: null, next: null);
    }
    final answers = <ConnectionMode, String>{
      for (final item in current.routes)
        if (item.status == LoginRouteVerificationStatus.captchaRequired &&
            item.answer.trim().isNotEmpty)
          item.route: item.answer.trim(),
    };
    final next = await client.submitInteractiveCaptcha(
      attempt,
      username: input.username,
      password: input.password,
      answers: answers,
    );
    if (_disposed || !identical(_attempt, attempt)) {
      next.verification.releaseFrames();
      return (outcome: null, next: null);
    }
    if (next.needsCaptcha) {
      _replaceAttempt(next);
      return (outcome: null, next: next);
    }
    if (next.isReady) {
      _attempt = next;
      try {
        final outcome = await complete(client, next);
        return (
          outcome: identical(_attempt, next) ? outcome : null,
          next: null,
        );
      } finally {
        if (identical(_attempt, next)) clear(cancelRemote: false);
      }
    }
    clear(cancelRemote: false);
    return (outcome: null, next: next);
  }

  void clear({bool cancelRemote = true}) {
    final client = _client;
    final attempt = _attempt;
    _client = null;
    _attempt = null;
    _input = null;
    _inPlace = false;
    final old = verification.value;
    if (!_disposed) verification.value = null;
    old?.releaseFrames();
    if (cancelRemote && client != null) {
      client.cancelInteractiveLogin(attempt);
    } else {
      attempt?.verification.releaseFrames();
    }
  }

  void _replaceAttempt(InteractiveLoginAttempt next) {
    final previous = verification.value;
    _attempt = next;
    if (!_disposed) {
      verification.value = next.verification;
    } else {
      next.verification.releaseFrames();
    }
    previous?.releaseFrames();
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    clear(cancelRemote: true);
    verification.dispose();
  }
}
