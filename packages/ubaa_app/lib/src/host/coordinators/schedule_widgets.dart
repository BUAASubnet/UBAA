import 'dart:async';

import 'package:clock/clock.dart';
import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/platform.dart';
import 'package:ubaa_app/ui.dart';

/// 宿主桌面小组件发布、撤销与点击跳转协调器。
final class ScheduleWidgetCoordinator {
  ScheduleWidgetCoordinator({
    required AppSession session,
    required ScheduleWidgetGateway? gateway,
    required AppLaunchChannel? launch,
    String? pendingLink,
    required GlobalKey<WidgetNavigationState> shellKey,
    required Listenable agendaRevision,
    required ValueListenable<({String? owner, YgdkReminderSettings settings})>
    reminder,
    required bool Function() isDisposed,
  }) : _session = session,
       _auth = session.current,
       _gateway = gateway,
       _launch = launch,
       _pendingLink = pendingLink,
       _shellKey = shellKey,
       _reminder = reminder,
       _publishSources = Listenable.merge([
         agendaRevision,
         reminder,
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
    publish();
  }

  final AppSession _session;
  final AuthenticatedSession _auth;
  final ScheduleWidgetGateway? _gateway;
  final AppLaunchChannel? _launch;
  final GlobalKey<WidgetNavigationState> _shellKey;
  final bool Function() _isDisposed;
  final ValueListenable<({String? owner, YgdkReminderSettings settings})>
  _reminder;
  final Listenable _publishSources;

  bool _tookColdLink = false;
  String? _pendingLink;
  int _lastLocalLaunchGeneration = -1;
  int _lastBackgroundLaunchGeneration = -1;
  int? _minSessionGeneration;
  String? _lastLaunchRaw;
  DateTime? _lastLaunchAt;
  bool _publishing = false;
  bool _pendingPublish = false;

  static const _duplicateTapWindow = Duration(seconds: 2);

  Future<int> _readMinSessionGeneration() async {
    final cached = _minSessionGeneration;
    if (cached != null) return cached;
    if (_auth.accounts.ephemeral) {
      return _minSessionGeneration = 1;
    }
    try {
      final loaded = await _auth.accounts.readNotificationGeneration();
      return _minSessionGeneration = loaded;
    } on Object {
      return 1;
    }
  }

  bool get _active => !_isDisposed() && _auth.isActive;
  bool get needsHomeFrame =>
      _pendingLink != null || (_launch != null && !_tookColdLink);

  void onHomeFrame() {
    if (_pendingLink case final raw?) {
      _pendingLink = null;
      unawaited(_launchLink(raw));
    }
    unawaited(_takeLink(cold: true));
  }

  void onResumed() {
    if (_tookColdLink) unawaited(_takeLink());
  }

  Future<void> _takeLink({bool cold = false}) async {
    final channel = _launch;
    if (channel == null || !_active || (cold && _tookColdLink)) return;
    if (cold) _tookColdLink = true;
    final String? raw;
    try {
      raw = await channel.take();
    } on Object {
      return;
    }
    if (_active && raw != null) {
      await _launchLink(raw);
    }
  }

  Future<void> _launchLink(String raw) async {
    if (!_active) return;
    final shell = _shellKey.currentState;
    if (shell == null) {
      _pendingLink = raw;
      return;
    }
    final owner = _auth.account.id;
    final target = parseAppLaunch(raw, owner: owner);
    if (target == null) return;
    if (target.generation case final gen?) {
      final minSessionGen = await _readMinSessionGeneration();
      if (!_active) return;
      final lastGen = target.forceRefresh
          ? _lastBackgroundLaunchGeneration
          : _lastLocalLaunchGeneration;
      // 拒绝退登前旧会话代次或同通道内严格落后的代次；
      // 后台授权代次（forceRefresh=true）与本地提醒会话代次独立演进，互不误伤同会话提醒。
      if (gen < minSessionGen || gen < lastGen) return;
      final now = clock.now();
      if (gen == lastGen &&
          raw == _lastLaunchRaw &&
          _lastLaunchAt != null &&
          now.difference(_lastLaunchAt!) < _duplicateTapWindow) {
        return;
      }
      if (target.forceRefresh) {
        _lastBackgroundLaunchGeneration = gen;
      } else {
        _lastLocalLaunchGeneration = gen;
      }
      _lastLaunchRaw = raw;
      _lastLaunchAt = now;
    }
    _auth.store.telemetry?.opened(
      target.isWidgetLink ? 'widget' : 'notification',
    );
    bool current() => _active;
    await shell.openLaunch(
      target,
      (day) => _resolveWeek(day, current),
      current,
    );
  }

  Future<Week?> _resolveWeek(DateTime day, bool Function() current) async {
    final store = _auth.store;
    final slot = store.scheduleWeeks;
    Week? matchingWeek() => homeWeekOn(slot.value.data?.data ?? const [], day);

    final existing = matchingWeek();
    if (existing != null) return existing;
    if (store.activeBridgeClient case final client?) {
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
    } on Exception catch (error) {
      debugPrint('schedule widget revoke failed: ${error.runtimeType}');
    }
  }

  void _sync() => publish();

  void publish({bool immediate = false}) {
    final gateway = _gateway;
    if (!_active || gateway == null) return;
    if (_publishing) {
      _pendingPublish = true;
      return;
    }
    _publishing = true;
    unawaited(() async {
      try {
        do {
          _pendingPublish = false;
          if (!_active) return;
          final watch = Stopwatch()..start();
          try {
            final published = await _publishOnce(gateway, _auth.account.id);
            if (_active && published) {
              _auth.store.telemetry?.read('widget', watch.elapsed, data: true);
            }
          } on Object catch (error, stack) {
            if (_active) {
              _auth.store.telemetry?.read(
                'widget',
                watch.elapsed,
                error: UbaaErrorMapper.fromObject(error),
                cause: error,
                stack: stack,
              );
            }
            // 单次读取或发布失败后继续处理已经到达的变更。
          }
        } while (_pendingPublish && !_isDisposed());
      } finally {
        _publishing = false;
      }
    }());
  }

  Future<bool> _publishOnce(ScheduleWidgetGateway gateway, String owner) async {
    bool current() => _active;
    final scope = await gateway.begin(owner);
    if (!current()) return false;
    final client = _auth.client;
    final agendaTerm = _auth.store.activeTermCode ?? '';
    final agenda = _auth.agendaBackend;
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
                final progress = _auth.store.ygdk.value.data?.data.summary;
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
                              '${week.term}:${week.serialNumber}'),
                  ygdkTermDone:
                      (progress?.observedTermCount ?? 0) >= 16 ||
                      (agendaTerm.isNotEmpty &&
                          settings.termDoneKey == agendaTerm),
                );
                return await agenda.query(query);
              } on Object {
                return null;
              }
            },
      cache: (
        readTerms: () async =>
            _withOwner(_auth.store.scheduleTerms.value.data, owner),
        readWeeks: (term) async {
          final res = term != agendaTerm
              ? await client.readLocalDynamicSlot(ScheduleWeeksKey(term))
                    as ReadResult<List<Week>>?
              : _auth.store.scheduleWeeks.value.data;
          return _withOwner(res, owner);
        },
        readWeek: (term, week) async {
          final res =
              await client.readLocalDynamicSlot(
                    ScheduleWeekKey(term: term, week: week),
                  )
                  as ReadResult<WeeklySchedule>?;
          return _withOwner(res, owner);
        },
      ),
      owner: owner,
      isCurrent: current,
    );
    if (!current()) return false;
    await gateway.publish(scope, snapshot);
    return current();
  }

  ReadResult<T>? _withOwner<T>(ReadResult<T>? res, String owner) {
    if (res == null) return null;
    final ev = res.evidence;
    if (ev != null && ev.accountId.isNotEmpty) return res;
    return ReadResult<T>(
      data: res.data,
      resolvedRoute: res.resolvedRoute ?? ConnectionMode.direct,
      evidence: DataEvidence(
        accountId: owner,
        origin: ev?.origin ?? DataOrigin.persisted,
        fetchedAt: ev?.fetchedAt ?? DateTime.now(),
        complete: ev?.complete ?? true,
        savedForOffline: ev?.savedForOffline ?? true,
        scopeDate: ev?.scopeDate,
        scopeTerm: ev?.scopeTerm,
        cacheFailure: ev?.cacheFailure,
      ),
      pagination: res.pagination,
      partialError: res.partialError,
    );
  }

  void dispose() {
    _pendingLink = null;
    if (_gateway != null) _publishSources.removeListener(_sync);
  }
}
