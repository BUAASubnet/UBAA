import 'dart:async';

import 'package:flutter/foundation.dart' show ValueListenable;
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
    required Listenable agendaRevision,
    required ValueListenable<({String? owner, YgdkReminderSettings settings})>
    reminder,
    required bool Function() isDisposed,
  }) : _session = session,
       _gateway = gateway,
       _launch = launch,
       _shellKey = shellKey,
       _reminder = reminder,
       _publishSources = Listenable.merge([
         agendaRevision,
         reminder,
         session.phase,
         session.user,
         session.accountScope,
         session.store.scheduleTerms,
         session.store.scheduleToday,
         session.store.scheduleWeeks,
         session.store.scheduleWeek,
         session.store.importedSchedule,
         session.store.homeTodos,
         session.store.ygdk,
       ]),
       _isDisposed = isDisposed {
    if (_gateway != null) _publishSources.addListener(_sync);
    _launch?.listen(_launchLink);
    if (_launch != null) _session.phase.addListener(_syncLaunchOwner);
  }

  final AppSession _session;
  final ScheduleWidgetGateway? _gateway;
  final WidgetLaunchChannel? _launch;
  final GlobalKey<WidgetNavigationState> _shellKey;
  final bool Function() _isDisposed;
  final ValueListenable<({String? owner, YgdkReminderSettings settings})>
  _reminder;
  final Listenable _publishSources;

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
    final generation = _session.accountGeneration;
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
    if (owner == _homeOwner &&
        generation == _session.accountGeneration &&
        raw != null) {
      await _launchLink(raw);
    }
  }

  Future<void> _launchLink(String raw) async {
    if (_isDisposed()) return;
    final shell = _shellKey.currentState;
    if (shell == null) {
      _pendingLink = raw;
      return;
    }
    final owner = _homeOwner;
    final generation = _session.accountGeneration;
    final legacyOwner = _session.user.value?.username;
    final target =
        parseWidgetLaunch(raw, owner: owner) ??
        (legacyOwner != null && legacyOwner.isNotEmpty
            ? parseWidgetLaunch(raw, owner: legacyOwner)
            : null);
    if (target == null) return;
    bool current() =>
        owner == _homeOwner && generation == _session.accountGeneration;
    await shell.openWidget(
      target,
      (day) => _resolveWeek(day, current),
      current,
    );
  }

  Future<WeekPresentation?> _resolveWeek(
    DateTime day,
    bool Function() current,
  ) async {
    final store = _session.store;
    final slot = store.scheduleWeeks;
    WeekPresentation? matchingWeek() => homeWeekOn(
      slot.value.data?.details
              .map((detail) => detail.presentation)
              .whereType<WeekPresentation>() ??
          const [],
      day,
    );

    final existing = matchingWeek();
    if (existing != null) return existing;
    if (store.activeBridgeClient case final client? when !slot.value.hasData) {
      await store.reloadLocalCoreSlot(
        client,
        CoreSlotId.scheduleWeeks,
        store.sessionGeneration,
      );
      if (!current()) return null;
    }
    final cached = matchingWeek();
    if (cached != null || _session.offline.value) return cached;
    await store.refreshCoreSlot(
      CoreSlotId.scheduleWeeks,
      userInitiated: false,
      forceRefresh: false,
    );
    return current() ? matchingWeek() : null;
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
    if (previous != null && owner != previous) unawaited(revoke());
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
          try {
            await _publishOnce(gateway, activeOwner);
          } on Object {
            // 单次读取或发布失败后继续处理已经到达的变更。
          }
        } while (_pendingPublish && !_isDisposed());
      } finally {
        _publishing = false;
      }
    }());
  }

  Future<void> _publishOnce(ScheduleWidgetGateway gateway, String owner) async {
    final generation = _session.accountGeneration;
    bool current() =>
        _homeOwner == owner && _session.accountGeneration == generation;
    final scope = await gateway.begin(owner);
    if (!current()) return;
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
                final reminder = _reminder.value;
                final settings = reminder.owner == owner
                    ? reminder.settings
                    : const YgdkReminderSettings(enabled: false);
                final overview = _session.store.ygdk.value.data?.overview;
                final progress = overview is YgdkOverview ? overview : null;
                final week = homeWeekOn(weeks, day);
                final ygdkEnabled =
                    settings.enabled &&
                    featureAudience(
                      FeatureId.ygdk,
                    ).matches(_session.accountScope.value);
                final query = AgendaQuery(
                  route: route ?? ConnectionMode.direct,
                  term: agendaTerm,
                  from: homeDateKey(day),
                  to: homeDateKey(endDay),
                  now: agendaTime(at),
                  includeHidden: false,
                  ygdkEnabled: ygdkEnabled,
                  ygdkWeekDone:
                      (progress?.weekCount ?? 0) >= 4 ||
                      (week != null &&
                          settings.weekDoneKey ==
                              '${week.responseTerm}:${week.number}'),
                  ygdkTermDone:
                      (progress?.termCount ?? 0) >= 16 ||
                      (agendaTerm.isNotEmpty &&
                          settings.termDoneKey == agendaTerm),
                );
                return await agenda.query(query);
              } on Object {
                return null;
              }
            },
      readCache: (query) async {
        final store = _session.store;
        FeatureResult? res;
        if (query.view == FeatureQueryView.scheduleTerms) {
          res = store.scheduleTerms.value.data;
        } else if (query.view == FeatureQueryView.scheduleWeeks) {
          res = query.term != null && query.term != agendaTerm
              ? await client?.readLocalDynamicSlot(
                      ScheduleWeeksKey(query.term!),
                    )
                    as FeatureResult?
              : store.scheduleWeeks.value.data;
        } else if (query.view == FeatureQueryView.scheduleWeek) {
          res = query.term != null && query.week != null
              ? await client?.readLocalDynamicSlot(
                      ScheduleWeekKey(term: query.term!, week: query.week!),
                    )
                    as FeatureResult?
              : store.scheduleWeek.value.data;
        } else {
          res = store.scheduleToday.value.data;
        }
        if (res == null) return null;
        return CachedFeatureProjection(
          accountId: owner,
          feature: FeatureId.schedule,
          route: res.resolvedRoute ?? ConnectionMode.direct,
          query: query,
          complete: res.evidence?.complete ?? true,
          details: res.details,
          overview: res.overview,
          fetchedAt: res.evidence?.fetchedAt ?? DateTime.now(),
        );
      },
      owner: owner,
      isCurrent: current,
    );
    if (!current()) return;
    await gateway.publish(scope, snapshot);
  }

  void dispose() {
    _launch?.dispose();
    if (_gateway != null) _publishSources.removeListener(_sync);
    if (_launch != null) _session.phase.removeListener(_syncLaunchOwner);
  }
}
