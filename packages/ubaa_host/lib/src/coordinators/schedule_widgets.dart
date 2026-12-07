import 'dart:async';

import 'package:flutter/material.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_platform/ubaa_platform.dart';
import 'package:ubaa_ui/ubaa_ui.dart';

/// 宿主桌面小组件发布、撤销与点击跳转协调器。
final class ScheduleWidgetCoordinator {
  ScheduleWidgetCoordinator({
    required AppSession session,
    required ScheduleWidgetGateway? gateway,
    required WidgetLaunchChannel? launch,
    required GlobalKey<WidgetNavigationState> shellKey,
    required bool Function() isDisposed,
  }) : _session = session,
       _gateway = gateway,
       _launch = launch,
       _shellKey = shellKey,
       _isDisposed = isDisposed {
    if (_gateway != null) {
      _session.phase.addListener(_sync);
      _session.store.scheduleTerms.addListener(_sync);
      _session.store.scheduleToday.addListener(_sync);
      _session.store.scheduleWeeks.addListener(_sync);
      _session.store.scheduleWeek.addListener(_sync);
      _session.store.importedSchedule.addListener(_sync);
    }
    _launch?.listen(_launchLink);
    if (_launch != null) _session.phase.addListener(_syncLaunchOwner);
  }

  final AppSession _session;
  final ScheduleWidgetGateway? _gateway;
  final WidgetLaunchChannel? _launch;
  final GlobalKey<WidgetNavigationState> _shellKey;
  final bool Function() _isDisposed;

  String? _coldOwner;
  String? _lastHomeOwner;
  String? _pendingLink;
  bool _publishing = false;
  bool _pendingPublish = false;

  String? get _homeOwner {
    final owner = _session.localAccountId;
    return !_isDisposed() &&
            _session.phase.value == AppPhase.home &&
            owner != null &&
            owner.isNotEmpty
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
    final legacyOwner = _session.user.value?.username;
    final target =
        parseWidgetLaunch(raw, owner: owner) ??
        (legacyOwner != null && legacyOwner.isNotEmpty
            ? parseWidgetLaunch(raw, owner: legacyOwner)
            : null);
    if (target == null) return;
    await shell.openWidget(target, (day) async {
      final weeks = _session.store.scheduleWeeks.value.data?.details
          .map((d) => d.presentation)
          .whereType<WeekPresentation>();
      return homeWeekOn(weeks ?? const [], day);
    }, () => owner == _homeOwner);
  }

  Future<void> revoke() async {
    final gateway = _gateway;
    if (gateway == null) return;
    try {
      await gateway.begin(null);
    } on Object {}
  }

  void _sync() {
    final owner = _homeOwner;
    final previous = _lastHomeOwner;
    _lastHomeOwner = owner;
    if (previous != null && owner == null) unawaited(revoke());
    publish();
  }

  void publish({bool immediate = false}) {
    final gateway = _gateway;
    final owner = _homeOwner;
    if (_isDisposed() || gateway == null || owner == null) return;
    if (_publishing) {
      _pendingPublish = true;
      return;
    }
    _publishing = true;
    unawaited(() async {
      try {
        do {
          _pendingPublish = false;
          final activeOwner = _homeOwner;
          if (_isDisposed() || activeOwner == null) return;
          await _publishOnce(gateway, activeOwner);
        } while (_pendingPublish && !_isDisposed());
      } on Object {
      } finally {
        _publishing = false;
      }
    }());
  }

  Future<void> _publishOnce(ScheduleWidgetGateway gateway, String owner) async {
    final scope = await gateway.begin(owner);
    if (_isDisposed() || _homeOwner != owner) return;
    final client = _session.activeClient;
    final agendaTerm = _session.store.activeTermCode ?? '';
    final agenda = _session.agendaBackend;
    final snapshot = await readScheduleWidgetSnapshot(
      agendaTerm: agendaTerm,
      queryAgenda: agenda == null
          ? null
          : (weeks, route, day, at) async {
              try {
                final endDay = day.add(const Duration(days: 28));
                final ygdkEnabled = featureAudience(
                  FeatureId.ygdk,
                ).matches(_session.accountScope.value);
                final query = AgendaQuery(
                  route: route ?? ConnectionMode.direct,
                  term: agendaTerm,
                  from: homeDateKey(day),
                  to: homeDateKey(endDay),
                  now: agendaTime(campusDate(at)),
                  includeHidden: false,
                  ygdkEnabled: ygdkEnabled,
                  ygdkWeekDone: false,
                  ygdkTermDone: false,
                );
                return await agenda.query(query);
              } on Object {
                return null;
              }
            },
      readCache: (query) async {
        FeatureResult? res;
        if (query.view == FeatureQueryView.scheduleTerms) {
          res = _session.store.scheduleTerms.value.data;
        } else if (query.view == FeatureQueryView.scheduleWeeks) {
          res = _session.store.scheduleWeeks.value.data;
        } else if (query.view == FeatureQueryView.scheduleWeek) {
          if (query.term != null && query.week != null && client != null) {
            final local = await client.readLocalDynamicSlot(
              ScheduleWeekKey(term: query.term!, week: query.week!),
            );
            if (local is FeatureResult) {
              res = local;
            }
          } else {
            res = _session.store.scheduleWeek.value.data;
          }
        } else {
          res = _session.store.scheduleToday.value.data;
        }
        if (res == null) return null;
        return CachedFeatureProjection(
          accountId: owner,
          feature: FeatureId.schedule,
          route: ConnectionMode.direct,
          query: query,
          complete: true,
          details: res.details,
          overview: res.overview,
          fetchedAt: res.evidence?.fetchedAt ?? DateTime.now(),
        );
      },
      owner: owner,
      isCurrent: () => !_isDisposed() && _homeOwner == owner,
    );
    if (_isDisposed() || _homeOwner != owner) return;
    await gateway.publish(scope, snapshot);
  }

  void dispose() {
    _launch?.dispose();
    if (_gateway != null) {
      _session.phase.removeListener(_sync);
      _session.store.scheduleTerms.removeListener(_sync);
      _session.store.scheduleToday.removeListener(_sync);
      _session.store.scheduleWeeks.removeListener(_sync);
      _session.store.scheduleWeek.removeListener(_sync);
      _session.store.importedSchedule.removeListener(_sync);
    }
    if (_launch != null) _session.phase.removeListener(_syncLaunchOwner);
  }
}
