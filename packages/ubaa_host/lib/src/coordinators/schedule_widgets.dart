import 'dart:async';

import 'package:flutter/material.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_platform/ubaa_platform.dart';
import 'package:ubaa_ui/ubaa_ui.dart';

/// 宿主桌面小组件发布、撤销与点击跳转协调器。
final class ScheduleWidgetCoordinator {
  ScheduleWidgetCoordinator({
    required AppController controller,
    required ScheduleWidgetGateway? gateway,
    required WidgetLaunchChannel? launch,
    required GlobalKey<WidgetNavigationState> shellKey,
    required GlobalKey<ScaffoldMessengerState> messengerKey,
    required bool Function() isDisposed,
  }) : _controller = controller,
       _publisher = gateway != null ? ScheduleWidgetPublisher(gateway) : null,
       _launch = launch,
       _shellKey = shellKey,
       _messengerKey = messengerKey,
       _isDisposed = isDisposed {
    if (_publisher != null) {
      _controller.addListener(_sync);
    }
    _launch?.listen(_launchLink);
    if (_launch != null) _controller.addListener(_syncLaunchOwner);
  }

  final AppController _controller;
  final ScheduleWidgetPublisher? _publisher;
  final WidgetLaunchChannel? _launch;
  final GlobalKey<WidgetNavigationState> _shellKey;
  final GlobalKey<ScaffoldMessengerState> _messengerKey;
  final bool Function() _isDisposed;

  String? _coldOwner;
  String? _pendingLink;
  (String?, Object)? _stamp;

  String? get _homeOwner {
    final owner = _controller.scheduleWidgetOwner;
    return !_isDisposed() &&
            _controller.phase == AppPhase.home &&
            owner?.isNotEmpty == true
        ? owner
        : null;
  }

  bool get needsHomeFrame =>
      _pendingLink != null ||
      (_launch != null && _homeOwner != null && _coldOwner != _homeOwner);

  void onHomeFrame() {
    if (_pendingLink case final raw?) {
      _pendingLink = null;
      unawaited(_launchLink(raw));
    }
    unawaited(_takeLink(cold: true));
  }

  void onResumed() {
    if (_coldOwner != null) unawaited(_takeLink());
  }

  void _syncLaunchOwner() {
    if (_coldOwner != _homeOwner) _coldOwner = null;
  }

  Future<void> _takeLink({bool cold = false}) async {
    final owner = _homeOwner;
    final channel = _launch;
    if (channel == null || owner == null || (cold && owner == _coldOwner)) {
      return;
    }
    if (cold) _coldOwner = owner;
    final String? raw;
    try {
      raw = await channel.take();
    } on Object {
      return;
    }
    if (owner == _homeOwner && raw != null) await _launchLink(raw);
  }

  Future<void> _launchLink(String raw) async {
    if (_isDisposed()) return;
    final shell = _shellKey.currentState;
    if (shell == null) {
      _pendingLink = raw;
      return;
    }
    final owner = _homeOwner;
    final target = parseWidgetLaunch(raw, owner: owner);
    if (target == null) return;
    await shell.openWidget(
      target,
      _controller.widgetWeekOn,
      () => owner == _homeOwner,
    );
  }

  Future<void> revoke() async {
    await _publisher?.update(
      null,
      (_) => throw const BackendException(UbaaErrorCode.operationConflict),
    );
  }

  Future<CacheClearOutcome> clearCacheAndWidgets(String accountId) async {
    final result = _controller.clearBusinessCache(accountId: accountId);
    final values = await Future.wait<Object?>([result, revoke()]);
    return values.first! as CacheClearOutcome;
  }

  void _sync() => publish();

  void publish({bool immediate = false}) {
    final publisher = _publisher;
    if (_isDisposed() ||
        publisher == null ||
        _controller.phase == AppPhase.splash ||
        _controller.phase == AppPhase.checkingSession) {
      return;
    }
    final stamp = (
      _controller.scheduleWidgetOwner,
      _controller.scheduleWidgetRevision,
    );
    if (!immediate && stamp == _stamp) return;
    _stamp = stamp;
    unawaited(
      publisher
          .update(
            stamp.$1,
            _controller.readScheduleWidgets,
            immediate: immediate,
          )
          .catchError((Object error) {
            if (_isDisposed() ||
                stamp != _stamp ||
                error is BackendException &&
                    error.code == UbaaErrorCode.operationConflict) {
              return;
            }
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (!_isDisposed() && stamp == _stamp) {
                final messenger = _messengerKey.currentState;
                if (messenger != null) {
                  UbaaFeedback.showOn(
                    messenger,
                    '桌面小组件更新失败，请刷新课表后重试',
                    kind: UbaaFeedbackKind.warning,
                  );
                }
              }
            });
          }),
    );
  }

  void dispose() {
    _launch?.dispose();
    if (_publisher != null) {
      _controller.removeListener(_sync);
    }
    if (_launch != null) _controller.removeListener(_syncLaunchOwner);
    _publisher?.dispose();
  }
}
