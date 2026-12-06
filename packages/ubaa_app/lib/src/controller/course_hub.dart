import 'dart:async';
import 'package:clock/clock.dart';
import 'package:flutter/foundation.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import '../contracts/course_hub.dart';
import '../presentation/course_hub.dart';
import 'app_controller.dart';
import 'error_mapper.dart';
import 'state/types.dart';

final class CourseHubController extends ValueNotifier<CourseHubSnapshot> {
  CourseHubController(this.app) : super(const CourseHubSnapshot()) {
    app.addListener(_sync);
    _sync();
  }
  final AppController app;
  Timer? _timer;
  Object? _owner,
      _identityOwner,
      _localKey,
      _agendaKey,
      _scheduleScope,
      _revision;
  CourseHubBackend? _backend;
  bool _needed = false, _closed = false;
  bool? _graduate;
  int _catalogTicket = 0,
      _localTicket = 0,
      _agendaTicket = 0,
      _identityTicket = 0;
  bool _identityTriedCached = false, _identityTriedOnline = false;
  Future<void>? _identityWork;
  List<SpocCourse> _catalog = const [];
  List<CourseHubWeek> _weeks = const [];
  List<AgendaEntry> _localTodos = const [];
  Set<String> _overrides = const {};
  static const _idle = CourseHubSourceStatus(CourseHubSourceState.notLoaded);
  static const _loading = CourseHubSourceStatus(CourseHubSourceState.loading);
  static const _ready = CourseHubSourceStatus(CourseHubSourceState.ready);
  CourseHubSourceStatus _catalogStatus = _idle, _scheduleStatus = _idle;
  Future<void>? _catalogWork;
  Future<void>? _localWork;
  Future<void>? _agendaWork;
  Future<void> _writes = Future.value();
  int _linkVersion = 0;
  bool _linksAvailable = false;
  String? get _term =>
      app.currentAgendaTerm.isEmpty ? null : app.currentAgendaTerm;
  ConnectionMode? get _spocRoute => switch (app.loginForm.routePolicy) {
    RoutePolicy.direct => ConnectionMode.direct,
    RoutePolicy.webvpn => ConnectionMode.webvpn,
    RoutePolicy.auto => null,
  };
  bool get _online =>
      app.networkOnline &&
      app.internalAppForeground &&
      !app.internalReadTransitionBlocked &&
      (!app.usesLocalRecovery ||
          app.sessionRecoveryStatus == SessionRecoveryStatus.ready);

  void ensureLoaded() {
    if (_closed) return;
    _needed = true;
    _sync();
  }

  void leave() {
    _needed = false;
    _timer?.cancel();
    _timer = null;
  }

  void _sync({bool refreshLocal = false}) {
    if (_closed) return;
    final identityOwner =
        app.phase == AppPhase.home && !app.internalIsSigningOut
        ? (app.cacheAccountId, app.user?.username)
        : null;
    if (_identityOwner != identityOwner) {
      _identityOwner = identityOwner;
      _graduate = null;
      _identityTicket++;
      _identityWork = null;
      _identityTriedCached = false;
      _identityTriedOnline = false;
    }
    final owner =
        app.phase != AppPhase.home ||
            app.internalIsSigningOut ||
            app.internalClearingBusinessCache
        ? null
        : (
            app.internalBackend,
            app.cacheAccountId,
            app.user?.username,
            app.internalLifecycleEpoch,
            app.internalRoutePolicyGeneration,
            app.businessCacheEpoch,
          );
    if (owner != _owner) {
      _owner = owner;
      _backend?.onAcademicIdentity = null;
      final backend = app.internalBackend;
      _backend = owner != null && backend is CourseHubBackend
          ? backend as CourseHubBackend
          : null;
      _backend?.onAcademicIdentity = (value) {
        if (!_closed &&
            _owner == owner &&
            value != null &&
            _graduate != value) {
          _graduate = value;
          _sync();
        }
      };
      _catalogTicket++;
      _catalogWork = null;
      _catalog = const [];
      _catalogStatus = _idle;
      _localKey = null;
      _agendaKey = null;
      _scheduleScope = null;
      _localTicket++;
      _agendaTicket++;
      _localWork = null;
      _agendaWork = null;
      _writes = Future.value();
      _weeks = const [];
      _localTodos = const [];
      _linksAvailable = false;
      _overrides = const {};
      _scheduleStatus = _idle;
      _revision = null;
      if (owner == null || !_needed) {
        if (identityOwner == null) _needed = false;
        value = const CourseHubSnapshot();
      }
    }
    if (!_needed || owner == null || !app.internalAppForeground) {
      _timer?.cancel();
      _timer = null;
      return;
    }
    final resumed = _timer == null;
    _timer ??= Timer.periodic(const Duration(minutes: 1), (_) => _publish());
    if (_online && _catalogStatus == _idle && app.spocFilesService != null)
      unawaited(_loadCatalog());
    if (identityOwner != null) _ensureAcademicIdentity(identityOwner);
    _syncSchedule(refreshLocal: refreshLocal);
    _syncLocalTodos(refreshLocal: refreshLocal);
    final defaults = app.internalHomeDefaults;
    final revision = (
      defaults[FeatureId.spoc],
      defaults[FeatureId.judge],
      defaults[FeatureId.exam],
      app.internalSnapshots[FeatureId.grades],
      _catalogStatus,
      _scheduleStatus,
      _localKey,
      _agendaKey,
      _graduate,
    );
    if (resumed || revision != _revision) {
      _revision = revision;
      _publish();
    }
  }

  void _syncSchedule({required bool refreshLocal}) {
    final term = _term,
        route = app.currentAgendaRoute,
        backend = _backend,
        account = app.cacheAccountId;
    final saved = app.internalScheduleImports[term];
    final identityLoading = _graduate == null && _identityWork != null;
    final resolvingTerm =
        _graduate == false &&
        (term == null || route == null) &&
        (app.homeState.busy ||
            app.homeState.schedule.snapshot.status ==
                FeatureLoadStatus.loading);
    final scheduleScope = (account, route, term, _graduate);
    final localKey = (
      account,
      route,
      term,
      _graduate,
      identityLoading,
      resolvingTerm,
      saved?.status == ScheduleImportStatus.saved ? saved : null,
    );
    if (localKey == _localKey && !refreshLocal) return;
    if (scheduleScope != _scheduleScope) {
      _weeks = const [];
      _overrides = const {};
      _linksAvailable = false;
    }
    _scheduleScope = scheduleScope;
    _localKey = localKey;
    final ticket = ++_localTicket;
    _localWork = null;
    _scheduleStatus = _graduate == false
        ? (resolvingTerm ? _loading : _idle)
        : identityLoading
        ? _loading
        : const CourseHubSourceStatus(CourseHubSourceState.notApplicable);
    if (term != null &&
        route != null &&
        account != null &&
        backend != null &&
        _graduate == false) {
      _scheduleStatus = _loading;
      _localWork = _loadLocal(ticket, backend, account, route, term);
    }
  }

  void _syncLocalTodos({required bool refreshLocal}) {
    final service = app.agenda;
    final account = app.cacheAccountId;
    final agendaKey = service == null
        ? null
        : (account, service, app.agendaProjectionEpoch);
    if (agendaKey == _agendaKey && !refreshLocal) return;
    _agendaKey = agendaKey;
    final ticket = ++_agendaTicket;
    _agendaWork = null;
    if (service == null) {
      _localTodos = const [];
      return;
    }
    _agendaWork = _loadLocalTodos(ticket, service);
  }

  Future<void> _loadLocalTodos(int ticket, AgendaService service) async {
    try {
      final today = campusDate(clock.now());
      final from = today.subtract(const Duration(days: 180));
      final to = today.add(const Duration(days: 365));
      final result = await service.queryLocal(
        AgendaQuery(
          route: ConnectionMode.direct,
          term: '',
          from: agendaDate(from),
          to: agendaDate(to),
          now: agendaTime(today),
          includeHidden: false,
          ygdkEnabled: false,
          ygdkWeekDone: false,
          ygdkTermDone: false,
        ),
      );
      if (ticket != _agendaTicket) return;
      _localTodos = List.unmodifiable([
        for (final entry in result.entries)
          if (entry.local?.content.kind == AgendaKind.task &&
              !entry.hidden &&
              (entry.local!.content.courseKey?.trim().isNotEmpty ?? false))
            entry,
      ]);
      _publish();
    } on AgendaException {
      if (ticket != _agendaTicket) return;
    }
  }

  Future<void> _loadCatalog() {
    final service = app.spocFilesService;
    if (service == null || !_online) return Future.value();
    if (_catalogWork case final pending?) return pending;
    final ticket = ++_catalogTicket, route = _spocRoute;
    _catalogStatus = _loading;
    return _catalogWork = Future.sync(service.courses)
        .then((read) {
          if (ticket != _catalogTicket) return;
          if (route != null && route != read.route) {
            _catalog = const [];
            throw UbaaErrorMapper.fromCode(UbaaErrorCode.operationConflict);
          }
          _catalog = read.data;
          _catalogStatus = _ready;
        })
        .catchError((Object error) {
          if (ticket == _catalogTicket)
            _catalogStatus = CourseHubSourceStatus(
              CourseHubSourceState.failed,
              error is UiError ? error : UbaaErrorMapper.fromObject(error),
            );
        })
        .whenComplete(() {
          if (ticket == _catalogTicket) {
            _catalogWork = null;
            _publish();
          }
        });
  }

  Future<void> _loadLocal(
    int ticket,
    CourseHubBackend backend,
    String account,
    ConnectionMode route,
    String term,
  ) async {
    try {
      await app.internalOfflineOpenFuture;
      if (ticket != _localTicket) return;
      final weeks = await backend.courseHubWeeks(account, route, term);
      if (ticket != _localTicket) return;
      if (!_linksAvailable) _weeks = weeks;
      final linkVersion = _linkVersion;
      final overrides = (await backend.courseHubOverrides(
        account,
        term,
      )).toSet();
      if (ticket != _localTicket) return;
      _weeks = weeks;
      if (linkVersion == _linkVersion) _overrides = overrides;
      _linksAvailable = true;
      _scheduleStatus = weeks.isEmpty ? _idle : _ready;
    } on Object catch (error) {
      if (ticket != _localTicket) return;
      _scheduleStatus = CourseHubSourceStatus(
        _linksAvailable || _weeks.isNotEmpty
            ? CourseHubSourceState.partial
            : CourseHubSourceState.failed,
        UbaaErrorMapper.fromObject(error),
      );
    }
    _publish();
  }

  Future<void> refresh() async {
    ensureLoaded();
    if (_owner == null) return;
    _sync(refreshLocal: true);
    await Future.wait([
      if (_identityWork case final work?) work,
      if (_localWork case final work?) work,
      if (_agendaWork case final work?) work,
      if (_online) ...[
        _loadCatalog(),
        app.refreshHome(
          only: [FeatureId.spoc, FeatureId.judge],
          judgeFirstBatch: true,
        ),
      ],
    ]);
  }

  void _ensureAcademicIdentity(Object identityOwner) {
    if (_graduate != null || _identityWork != null) return;
    final needOnline = _online && !_identityTriedOnline;
    if (_identityTriedCached && !needOnline) return;
    final service = app.campusAccountService;
    if (service == null) return;
    _identityWork = _resolveIdentity(++_identityTicket, identityOwner, service);
  }

  Future<void> _resolveIdentity(
    int ticket,
    Object identityOwner,
    CampusAccountService service,
  ) async {
    bool? mapGraduate(String? raw) => switch (raw) {
      '本科生' => false,
      '研究生' || '硕士研究生' || '博士研究生' => true,
      _ => null,
    };
    bool active() =>
        !_closed &&
        ticket == _identityTicket &&
        _identityOwner == identityOwner;
    bool? resolved;
    try {
      if (!_identityTriedCached) {
        _identityTriedCached = true;
        try {
          final snap = await service.cached();
          if (!active()) return;
          resolved = mapGraduate(snap.identity?.identity);
        } on Object {
          if (!active()) return;
        }
      }
      if (resolved == null && _online && !_identityTriedOnline) {
        _identityTriedOnline = true;
        try {
          final live = await service.identity();
          if (!active()) return;
          resolved = mapGraduate(live.identity);
        } on Object {
          if (!active()) return;
        }
      }
    } finally {
      if (active()) {
        _identityWork = null;
        if (resolved != null) _graduate = resolved;
        _sync();
      }
    }
  }

  Future<void> setJudgeLink(
    String courseKey,
    String judgeCourseId,
    bool linked,
  ) async {
    final term = _term,
        account = app.cacheAccountId,
        backend = _backend,
        owner = _owner,
        localKey = _localKey;
    final link = value.courses
        .where((c) => c.key == courseKey)
        .expand((c) => c.judgeLinks)
        .where((l) => l.judgeCourseId == judgeCourseId)
        .singleOrNull;
    if (link == null || term == null || account == null || backend == null)
      throw UbaaErrorMapper.fromCode(UbaaErrorCode.operationConflict);
    bool current() => !_closed && owner == _owner && localKey == _localKey;
    final write = _writes.then((_) async {
      if (!current())
        throw UbaaErrorMapper.fromCode(UbaaErrorCode.operationConflict);
      await backend.saveCourseHubLink(account, term, judgeCourseId, linked);
      if (!current()) return;
      _linkVersion++;
      _overrides = {..._overrides};
      if (linked) {
        _overrides.remove(judgeCourseId);
      } else {
        _overrides.add(judgeCourseId);
      }
      _publish();
    });
    _writes = write.catchError((Object _) {});
    await write;
  }

  void _publish() {
    if (_closed || _owner == null || !_needed || !app.internalAppForeground)
      return;
    final defaults = app.internalHomeDefaults;
    final sources = {
      CourseHubSource.schedule: _scheduleStatus,
      CourseHubSource.spocCourses: _catalogStatus,
    };
    List<FeatureDetail> details(FeatureId feature, CourseHubSource source) {
      final snap = feature == FeatureId.grades
          ? app.internalSnapshots[feature]!
          : defaults[feature]!;
      final policy = app.loginForm.routePolicy;
      if (feature == FeatureId.grades) {
        final term = _term,
            query = snap.readContext?.query,
            overview = snap.overview;
        if (term == null ||
            query?.view == FeatureQueryView.gradesTerms ||
            (query?.term != null && query!.term != term) ||
            (overview is GradesTermOverview
                ? overview.requestTerm != term || overview.termCode != term
                : query?.term != term))
          return const [];
      }
      if ((snap.evidence != null &&
              snap.evidence!.accountId != app.cacheAccountId) ||
          (snap.resolvedRoute != null &&
              policy != RoutePolicy.auto &&
              policy.name != snap.resolvedRoute!.name))
        return const [];
      sources[source] = CourseHubSourceStatus(switch (snap.status) {
        FeatureLoadStatus.idle => CourseHubSourceState.notLoaded,
        FeatureLoadStatus.loading =>
          source == CourseHubSource.judgeAssignments || snap.details.isEmpty
              ? CourseHubSourceState.loading
              : CourseHubSourceState.partial,
        FeatureLoadStatus.failure => CourseHubSourceState.failed,
        FeatureLoadStatus.stale => CourseHubSourceState.partial,
        FeatureLoadStatus.success || FeatureLoadStatus.empty =>
          snap.evidence?.complete == false || snap.pagination?.hasMore == true
              ? CourseHubSourceState.partial
              : CourseHubSourceState.ready,
      }, snap.error);
      return snap.details;
    }

    final termInfo = defaults[FeatureId.spoc]?.overview;
    final next = buildCourseHub(
      termCode: _term,
      termName: termInfo is SpocTermOverview && termInfo.termCode == _term
          ? termInfo.termName
          : null,
      graduate: _graduate,
      now: clock.now(),
      schedule: CourseHubScheduleData(
        weeks: _weeks,
        overrides: _overrides,
        judgeLinksAvailable: _linksAvailable,
      ),
      data: CourseHubSourceData(
        spocCourses: _catalog,
        spocAssignments: details(
          FeatureId.spoc,
          CourseHubSource.spocAssignments,
        ),
        judgeAssignments: details(
          FeatureId.judge,
          CourseHubSource.judgeAssignments,
        ),
        exams: details(FeatureId.exam, CourseHubSource.exams),
        grades: details(FeatureId.grades, CourseHubSource.grades),
        statuses: sources,
        localTodos: _localTodos,
      ),
    );
    if (!courseHubSameContent(value, next)) value = next;
  }

  @override
  void dispose() {
    _closed = true;
    _identityTicket++;
    _localTicket++;
    _agendaTicket++;
    _catalogTicket++;
    _timer?.cancel();
    _backend?.onAcademicIdentity = null;
    app.removeListener(_sync);
    super.dispose();
  }
}
