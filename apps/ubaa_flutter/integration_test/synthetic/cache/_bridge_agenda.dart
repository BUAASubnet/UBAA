import 'dart:io';

import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_platform/shared_accounts.dart';

final _materials = <String, SecureMaterialStore>{};

/// 使用合成材料打开本地账号域。
Future<LocalAccountStateStore> openAccounts(Directory root) async {
  await root.create(recursive: true);
  final key = await root.resolveSymbolicLinks();
  final materials = _materials.putIfAbsent(
    key,
    () => SecureMaterialStore(
      transport: _MemoryTransport(),
      configDirectory: root.path,
    ),
  );
  await materials.probe();
  return LocalAccountStateStore(materials);
}

Future<BridgeClient> openFencedClient(
  Directory root,
  LocalAccountStateStore accounts,
) async {
  final binding = await accounts.bindSnapshot((await accounts.capture())!);
  final client = await BridgeClient.open(configDir: root.path);
  await accounts.materials.coordinate(() async {
    await binding.validate();
    client.bindAccountGeneration(
      generation: binding.generation,
      retainSession: binding.snapshot.state.canRestore,
      expectedDiagnosticsUsername: binding.account.username,
    );
    accounts.materials.revokeAuthorization = () async {
      client.revokeAccountGeneration();
    };
  });
  return client;
}

final class _MemoryTransport implements SecureMaterialTransport {
  final Map<String, String> _values = <String, String>{};

  @override
  Future<String?> read(String key) async => _values[key];

  @override
  Future<void> write(String key, String value) async {
    _values[key] = value;
  }

  @override
  Future<void> delete(String key) async {
    _values.remove(key);
  }
}

/// 合成集成测试专用：将 `BridgeAgendaStore` 适配为领域 `AgendaBackend`。
final class BridgeAgendaBackend
    implements AgendaBackend, AgendaExportBackend, AgendaDraftBackend {
  BridgeAgendaBackend(this.configDir);

  final String configDir;
  BridgeAgendaStore? _store;
  BridgeClient? _client;
  BridgeClient? _fencedClient;

  BridgeAgendaStore get _requireStore {
    final store = _store;
    if (store == null) throw const AgendaException(AgendaFailure.inactive);
    return store;
  }

  void bindFencedClient(BridgeClient? client) {
    _fencedClient = client;
  }

  void bindClient(BridgeClient? client) {
    _client = client;
  }

  Future<T> _guard<T>(Future<T> Function() action) async {
    try {
      return await action();
    } on BridgeAgendaError catch (error) {
      throw AgendaException(AgendaFailure.values.byName(error.failure.name));
    }
  }

  @override
  Future<void> openAccount(String accountId) => _guard(() async {
    _store?.dispose();
    _store = null;
    final opened = await BridgeAgendaStore.open(
      configDir: configDir,
      accountId: accountId,
    );
    final fenced = _fencedClient;
    final BridgeAgendaStore store;
    if (fenced != null) {
      store = opened.bindClient(client: fenced);
      opened.dispose();
    } else {
      store = opened;
    }
    _store = store;
    await store.activate();
  });

  @override
  Future<void> deactivate() async {
    final store = _store;
    if (store == null) return;
    _store = null;
    try {
      await store.deactivate();
    } on BridgeAgendaError catch (error) {
      if (error.failure != BridgeAgendaFailure.superseded &&
          error.failure != BridgeAgendaFailure.inactive) {
        throw AgendaException(AgendaFailure.values.byName(error.failure.name));
      }
    } finally {
      store.dispose();
    }
  }

  @override
  Future<AgendaQueryResult> query(AgendaQuery query) => _guard(() async {
    final store = _requireStore;
    final client = _client;
    final result = client == null
        ? await store.queryLocal(query: _toBridgeQuery(query))
        : await store.queryWithClient(
            client: client,
            query: _toBridgeQuery(query),
          );
    return _fromQueryResult(result);
  });

  @override
  Future<AgendaItem> create(AgendaDraft draft, AgendaTime now) => _guard(
    () async => _fromItem(
      await _requireStore.create(draft: _toDraft(draft), now: _toTime(now)),
    ),
  );

  @override
  Future<AgendaItem?> get(String itemId) => _guard(() async {
    final item = await _requireStore.get_(itemId: itemId);
    return item == null ? null : _fromItem(item);
  });

  @override
  Future<String?> edit(
    String itemId,
    AgendaEditScope scope,
    AgendaTime? at,
    AgendaContent content,
    String? rrule,
    AgendaTime now,
  ) => _guard(
    () => _requireStore.edit(
      itemId: itemId,
      scope: _toEditScope(scope),
      at: at == null ? null : _toTime(at),
      content: _toContent(content),
      rrule: rrule,
      now: _toTime(now),
    ),
  );

  @override
  Future<String?> editDraft(
    String itemId,
    AgendaEditScope scope,
    AgendaTime? at,
    AgendaDraft draft,
    AgendaTime now,
  ) => _guard(
    () => _requireStore.editDraft(
      itemId: itemId,
      scope: _toEditScope(scope),
      at: at == null ? null : _toTime(at),
      draft: _toDraft(draft),
      now: _toTime(now),
    ),
  );

  @override
  Future<void> delete(
    String itemId,
    AgendaEditScope scope,
    AgendaTime? at,
    AgendaTime now,
  ) => _guard(
    () => _requireStore.delete(
      itemId: itemId,
      scope: _toEditScope(scope),
      at: at == null ? null : _toTime(at),
      now: _toTime(now),
    ),
  );

  @override
  Future<void> complete(
    String itemId,
    AgendaTime? at,
    bool completed,
    AgendaTime now,
  ) => _guard(
    () => _requireStore.complete(
      itemId: itemId,
      at: at == null ? null : _toTime(at),
      completed: completed,
      now: _toTime(now),
    ),
  );

  @override
  Future<void> setOverlay(AgendaOverlayDraft value, AgendaTime now) => _guard(
    () => _requireStore.setOverlay(
      overlay: BridgeAgendaOverlayDraft(
        key: BridgeSchoolAgendaKey(
          source: value.key.source,
          upstreamId: value.key.upstreamId,
        ),
        completedAt: value.completedAt == null
            ? null
            : _toTime(value.completedAt!),
        completionOverride: value.completionOverride,
        hidden: value.hidden,
        note: value.note,
      ),
      now: _toTime(now),
    ),
  );

  @override
  Future<AgendaOverlay?> overlay(SchoolAgendaKey key) => _guard(() async {
    final res = await _requireStore.overlay(
      key: BridgeSchoolAgendaKey(
        source: key.source,
        upstreamId: key.upstreamId,
      ),
    );
    if (res == null) return null;
    return AgendaOverlay(
      value: AgendaOverlayDraft(
        key: SchoolAgendaKey(
          source: res.value.key.source,
          upstreamId: res.value.key.upstreamId,
        ),
        completedAt: res.value.completedAt == null
            ? null
            : _fromTime(res.value.completedAt!),
        completionOverride: res.value.completionOverride,
        hidden: res.value.hidden,
        note: res.value.note,
      ),
      updatedAt: _fromTime(res.updatedAt),
      deletedAt: res.deletedAt == null ? null : _fromTime(res.deletedAt!),
      locallyModified: res.locallyModified,
    );
  });

  @override
  Future<void> clearOverlay(SchoolAgendaKey key, AgendaTime now) => _guard(
    () => _requireStore.clearOverlay(
      key: BridgeSchoolAgendaKey(
        source: key.source,
        upstreamId: key.upstreamId,
      ),
      now: _toTime(now),
    ),
  );

  @override
  Future<int> unsyncedCount() => _guard(() => _requireStore.unsyncedCount());

  @override
  Future<int> clearLocalData() => _guard(() => _requireStore.clearLocalData());

  @override
  Future<TeachingWeekRule> teachingWeekRule(TeachingWeekInput input) => _guard(
    () async {
      final rule = await agendaTeachingWeekRule(
        input: BridgeTeachingWeekInput(
          monday: input.monday,
          first: input.first,
          last: input.last,
          pattern: BridgeTeachingWeekPattern.values.byName(input.pattern.name),
          weekday: input.weekday,
          hour: input.hour,
          minute: input.minute,
          second: input.second,
          skips: input.skips,
        ),
      );
      return TeachingWeekRule(
        start: _fromTime(rule.start),
        rrule: rule.rrule,
        exdates: rule.exdates.map(_fromTime).toList(growable: false),
      );
    },
  );

  @override
  Future<AgendaExportResult> exportIcs(
    AgendaQuery query,
    bool includeCompleted,
  ) => _guard(() async {
    final res = await _requireStore.exportIcs(
      query: _toBridgeQuery(query),
      includeCompleted: includeCompleted,
    );
    return AgendaExportResult(
      ics: res.ics,
      exportedCount: res.exportedCount,
      skippedUnknownTimeCount: res.skippedUnknownTimeCount,
    );
  });

  Future<void> dispose() async {
    _store?.dispose();
    _store = null;
    _client = null;
  }
}

BridgeAgendaTime _toTime(AgendaTime t) =>
    BridgeAgendaTime(rfc3339: t.rfc3339, timezone: t.timezone);

AgendaTime _fromTime(BridgeAgendaTime t) =>
    AgendaTime(rfc3339: t.rfc3339, timezone: t.timezone);

BridgeAgendaEditScope _toEditScope(AgendaEditScope s) => switch (s) {
  AgendaEditScope.thisOccurrence => BridgeAgendaEditScope.this_,
  AgendaEditScope.thisAndFuture => BridgeAgendaEditScope.thisAndFuture,
  AgendaEditScope.all => BridgeAgendaEditScope.all,
};

BridgeAgendaContent _toContent(AgendaContent c) => BridgeAgendaContent(
  kind: BridgeAgendaKind.values.byName(c.kind.name),
  title: c.title,
  location: c.location,
  notes: c.notes,
  color: c.color,
  start: c.start == null ? null : _toTime(c.start!),
  end: c.end == null ? null : _toTime(c.end!),
  allDay: c.allDay,
  due: c.due == null ? null : _toTime(c.due!),
  courseKey: c.courseKey,
  courseName: c.courseName,
);

AgendaContent _fromContent(BridgeAgendaContent c) => AgendaContent(
  kind: AgendaKind.values.byName(c.kind.name),
  title: c.title,
  location: c.location,
  notes: c.notes,
  color: c.color,
  start: c.start == null ? null : _fromTime(c.start!),
  end: c.end == null ? null : _fromTime(c.end!),
  allDay: c.allDay,
  due: c.due == null ? null : _fromTime(c.due!),
  courseKey: c.courseKey,
  courseName: c.courseName,
);

BridgeAgendaDraft _toDraft(AgendaDraft d) => BridgeAgendaDraft(
  content: _toContent(d.content),
  rrule: d.rrule,
  exdates: d.exdates.map(_toTime).toList(growable: false),
);

AgendaItem _fromItem(BridgeAgendaItem item) => AgendaItem(
  id: item.id,
  content: _fromContent(item.content),
  rrule: item.rrule,
  exdates: item.exdates.map(_fromTime).toList(growable: false),
  overrides: item.overrides
      .map(
        (o) => AgendaOverride(
          recurrenceId: o.recurrenceId,
          content: _fromContent(o.content),
        ),
      )
      .toList(growable: false),
  completions: item.completions
      .map(
        (c) => AgendaCompletion(
          recurrenceId: c.recurrenceId,
          completedAt: c.completedAt == null ? null : _fromTime(c.completedAt!),
        ),
      )
      .toList(growable: false),
  createdAt: _fromTime(item.createdAt),
  updatedAt: _fromTime(item.updatedAt),
  deletedAt: item.deletedAt == null ? null : _fromTime(item.deletedAt!),
  locallyModified: item.locallyModified,
);

BridgeAgendaQuery _toBridgeQuery(AgendaQuery q) => BridgeAgendaQuery(
  route: q.route == ConnectionMode.direct
      ? BridgeConnectionMode.direct
      : BridgeConnectionMode.webVpn,
  term: q.term,
  from: q.from,
  to: q.to,
  now: _toTime(q.now),
  includeHidden: q.includeHidden,
  ygdkEnabled: q.ygdkEnabled,
  ygdkWeekDone: q.ygdkWeekDone,
  ygdkTermDone: q.ygdkTermDone,
);

AgendaQueryResult _fromQueryResult(BridgeAgendaQueryResult res) =>
    AgendaQueryResult(
      entries: res.entries.map(_fromEntry).toList(growable: false),
      sources: res.sources.map(_fromSource).toList(growable: false),
      schoolCacheFailure: res.schoolCacheFailure == null
          ? null
          : CacheMaintenanceFailure.values.byName(res.schoolCacheFailure!.name),
    );

AgendaTiming _fromTiming(BridgeAgendaTiming t) => AgendaTiming(
  kind: AgendaTimingKind.values.byName(t.kind.name),
  start: t.start == null ? null : _fromTime(t.start!),
  end: t.end == null ? null : _fromTime(t.end!),
  due: t.due == null ? null : _fromTime(t.due!),
  from: t.from,
  to: t.to,
);

AgendaEntry _fromEntry(BridgeAgendaEntry e) => AgendaEntry(
  local: e.local == null
      ? null
      : AgendaOccurrence(
          itemId: e.local!.itemId,
          recurrenceId: e.local!.recurrenceId,
          content: _fromContent(e.local!.content),
          completedAt: e.local!.completedAt == null
              ? null
              : _fromTime(e.local!.completedAt!),
          overridden: e.local!.overridden,
        ),
  school: e.school == null
      ? null
      : SchoolAgendaItem(
          key: SchoolAgendaKey(
            source: e.school!.key.source,
            upstreamId: e.school!.key.upstreamId,
          ),
          timing: _fromTiming(e.school!.timing),
          sortTime: e.school!.sortTime == null
              ? null
              : _fromTime(e.school!.sortTime!),
          title: e.school!.title,
          subtitle: e.school!.subtitle,
          location: e.school!.location,
          statusLabel: e.school!.statusLabel,
          upstreamStatus: AgendaUpstreamStatus(
            feature: AgendaFeature.values.byName(
              e.school!.upstreamStatus.feature.name,
            ),
            completed: e.school!.upstreamStatus.completed,
            beginTime: e.school!.upstreamStatus.beginTime,
            endTime: e.school!.upstreamStatus.endTime,
            examStatus: e.school!.upstreamStatus.examStatus,
            checkin: e.school!.upstreamStatus.checkin,
            pass: e.school!.upstreamStatus.pass,
            submission: e.school!.upstreamStatus.submission == null
                ? null
                : AgendaSubmission.values.byName(
                    e.school!.upstreamStatus.submission!.name,
                  ),
            text: e.school!.upstreamStatus.text,
            orderStatus: e.school!.upstreamStatus.orderStatus,
            checkStatus: e.school!.upstreamStatus.checkStatus,
            signStatus: e.school!.upstreamStatus.signStatus,
            weekCount: e.school!.upstreamStatus.weekCount,
            termCount: e.school!.upstreamStatus.termCount,
          ),
          navigation: AgendaNavigation(
            feature: AgendaFeature.values.byName(
              e.school!.navigation.feature.name,
            ),
            term: e.school!.navigation.term,
            week: e.school!.navigation.week,
            courseCode: e.school!.navigation.courseCode,
            serial: e.school!.navigation.serial,
            day: e.school!.navigation.day,
            section: e.school!.navigation.section,
            courseId: e.school!.navigation.courseId,
            bykcCourseId: e.school!.navigation.bykcCourseId?.toInt(),
            assignmentId: e.school!.navigation.assignmentId,
            orderId: e.school!.navigation.orderId,
            taskId: e.school!.navigation.taskId,
            courseNo: e.school!.navigation.courseNo,
            courseName: e.school!.navigation.courseName,
            date: e.school!.navigation.date,
            startTime: e.school!.navigation.startTime,
          ),
          homeTodo: e.school!.homeTodo,
        ),
  timing: _fromTiming(e.timing),
  sortTime: e.sortTime == null ? null : _fromTime(e.sortTime!),
  soon: e.soon,
  completed: e.completed,
  hidden: e.hidden,
  note: e.note,
);

AgendaCacheScope _fromScope(BridgeAgendaCacheScope s) => AgendaCacheScope(
  route: s.route == BridgeConnectionMode.direct
      ? ConnectionMode.direct
      : ConnectionMode.webvpn,
  kind: AgendaCacheKind.values.byName(s.kind.name),
  term: s.term,
  week: s.week,
  date: s.date,
  page: s.page,
  size: s.size,
  includeExpired: s.includeExpired,
  classifyId: s.classifyId,
  termId: s.termId,
  weekStart: s.weekStart,
);

AgendaSource _fromSource(BridgeAgendaSource s) => AgendaSource(
  feature: AgendaFeature.values.byName(s.feature.name),
  observations: s.observations
      .map(
        (o) => AgendaObservation(
          scope: _fromScope(o.scope),
          fetchedAt: o.fetchedAt.toInt(),
          lastVerifiedAt: o.lastVerifiedAt.toInt(),
          lastAttemptAt: o.lastAttemptAt.toInt(),
          lastAttemptSucceeded: o.lastAttemptSucceeded,
          completeness: AgendaCompleteness.values.byName(o.completeness.name),
        ),
      )
      .toList(growable: false),
  missingScopes: s.missingScopes.map(_fromScope).toList(growable: false),
  semesterImported: s.semesterImported,
  unprojectableCount: s.unprojectableCount,
);
