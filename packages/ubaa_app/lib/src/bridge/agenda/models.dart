import 'package:ubaa_bindings/ubaa_bindings.dart'
    as rust
    show AgendaEditScope, AgendaKind, SchoolAgendaKey, TeachingWeekPattern;
import 'package:ubaa_bindings/ubaa_bindings.dart'
    hide AgendaEditScope, AgendaKind, SchoolAgendaKey, TeachingWeekPattern;
import 'package:ubaa_app/domain.dart';

AgendaTime fromAgendaTime(BridgeAgendaTime v) =>
    AgendaTime(rfc3339: v.rfc3339, timezone: v.timezone);
BridgeAgendaTime toAgendaTime(AgendaTime v) =>
    BridgeAgendaTime(rfc3339: v.rfc3339, timezone: v.timezone);
AgendaKind fromAgendaKind(rust.AgendaKind v) => switch (v) {
  rust.AgendaKind.event => AgendaKind.event,
  rust.AgendaKind.task => AgendaKind.task,
};
rust.AgendaKind toAgendaKind(AgendaKind v) => switch (v) {
  AgendaKind.event => rust.AgendaKind.event,
  AgendaKind.task => rust.AgendaKind.task,
};
AgendaContent fromAgendaContent(BridgeAgendaContent v) => AgendaContent(
  kind: fromAgendaKind(v.kind),
  title: v.title,
  location: v.location,
  notes: v.notes,
  color: v.color,
  courseKey: v.courseKey,
  courseName: v.courseName,
  start: v.start == null ? null : fromAgendaTime(v.start!),
  end: v.end == null ? null : fromAgendaTime(v.end!),
  allDay: v.allDay,
  due: v.due == null ? null : fromAgendaTime(v.due!),
);
BridgeAgendaContent toAgendaContent(AgendaContent v) => BridgeAgendaContent(
  kind: toAgendaKind(v.kind),
  title: v.title,
  location: v.location,
  notes: v.notes,
  color: v.color,
  courseKey: v.courseKey,
  courseName: v.courseName,
  start: v.start == null ? null : toAgendaTime(v.start!),
  end: v.end == null ? null : toAgendaTime(v.end!),
  allDay: v.allDay,
  due: v.due == null ? null : toAgendaTime(v.due!),
);
AgendaDraft fromAgendaDraft(BridgeAgendaDraft v) => AgendaDraft(
  content: fromAgendaContent(v.content),
  rrule: v.rrule,
  exdates: v.exdates.map((v) => fromAgendaTime(v)).toList(),
);
BridgeAgendaDraft toAgendaDraft(AgendaDraft v) => BridgeAgendaDraft(
  content: toAgendaContent(v.content),
  rrule: v.rrule,
  exdates: v.exdates.map((v) => toAgendaTime(v)).toList(),
);
AgendaOverride fromAgendaOverride(BridgeAgendaOverride v) => AgendaOverride(
  recurrenceId: v.recurrenceId,
  content: fromAgendaContent(v.content),
);
AgendaCompletion fromAgendaCompletion(BridgeAgendaCompletion v) =>
    AgendaCompletion(
      recurrenceId: v.recurrenceId,
      completedAt: v.completedAt == null
          ? null
          : fromAgendaTime(v.completedAt!),
    );
AgendaItem fromAgendaItem(BridgeAgendaItem v) => AgendaItem(
  id: v.id,
  content: fromAgendaContent(v.content),
  rrule: v.rrule,
  exdates: v.exdates.map((v) => fromAgendaTime(v)).toList(),
  overrides: v.overrides.map((v) => fromAgendaOverride(v)).toList(),
  completions: v.completions.map((v) => fromAgendaCompletion(v)).toList(),
  createdAt: fromAgendaTime(v.createdAt),
  updatedAt: fromAgendaTime(v.updatedAt),
  deletedAt: v.deletedAt == null ? null : fromAgendaTime(v.deletedAt!),
  locallyModified: v.locallyModified,
);
AgendaOccurrence fromAgendaOccurrence(BridgeAgendaOccurrence v) =>
    AgendaOccurrence(
      itemId: v.itemId,
      rrule: v.rrule,
      recurrenceId: v.recurrenceId,
      content: fromAgendaContent(v.content),
      completedAt: v.completedAt == null
          ? null
          : fromAgendaTime(v.completedAt!),
      overridden: v.overridden,
    );
AgendaEditScope fromAgendaEditScope(rust.AgendaEditScope v) => switch (v) {
  rust.AgendaEditScope.this_ => AgendaEditScope.thisOccurrence,
  rust.AgendaEditScope.thisAndFuture => AgendaEditScope.thisAndFuture,
  rust.AgendaEditScope.all => AgendaEditScope.all,
};
rust.AgendaEditScope toAgendaEditScope(AgendaEditScope v) => switch (v) {
  AgendaEditScope.thisOccurrence => rust.AgendaEditScope.this_,
  AgendaEditScope.thisAndFuture => rust.AgendaEditScope.thisAndFuture,
  AgendaEditScope.all => rust.AgendaEditScope.all,
};
SchoolAgendaKey fromSchoolAgendaKey(rust.SchoolAgendaKey v) =>
    SchoolAgendaKey(source: v.source, upstreamId: v.upstreamId);
rust.SchoolAgendaKey toSchoolAgendaKey(SchoolAgendaKey v) =>
    rust.SchoolAgendaKey(source: v.source, upstreamId: v.upstreamId);
AgendaOverlayDraft fromAgendaOverlayDraft(
  SchoolAgendaKey key,
  BridgeAgendaOverlayDraft v,
) => AgendaOverlayDraft(
  key: key,
  completedAt: v.completedAt == null ? null : fromAgendaTime(v.completedAt!),
  completionOverride: v.completionOverride,
  hidden: v.hidden,
  note: v.note,
);
BridgeAgendaOverlayDraft toAgendaOverlayDraft(AgendaOverlayDraft v) =>
    BridgeAgendaOverlayDraft(
      completedAt: v.completedAt == null ? null : toAgendaTime(v.completedAt!),
      completionOverride: v.completionOverride,
      hidden: v.hidden,
      note: v.note,
    );
AgendaOverlay fromAgendaOverlay(BridgeAgendaOverlay v) => AgendaOverlay(
  value: fromAgendaOverlayDraft(fromSchoolAgendaKey(v.key), v.value),
  updatedAt: fromAgendaTime(v.updatedAt),
  deletedAt: v.deletedAt == null ? null : fromAgendaTime(v.deletedAt!),
  locallyModified: v.locallyModified,
);
TeachingWeekPattern fromTeachingWeekPattern(rust.TeachingWeekPattern v) =>
    switch (v) {
      rust.TeachingWeekPattern.every => TeachingWeekPattern.every,
      rust.TeachingWeekPattern.odd => TeachingWeekPattern.odd,
      rust.TeachingWeekPattern.even => TeachingWeekPattern.even,
    };
rust.TeachingWeekPattern toTeachingWeekPattern(TeachingWeekPattern v) =>
    switch (v) {
      TeachingWeekPattern.every => rust.TeachingWeekPattern.every,
      TeachingWeekPattern.odd => rust.TeachingWeekPattern.odd,
      TeachingWeekPattern.even => rust.TeachingWeekPattern.even,
    };
TeachingWeekInput fromTeachingWeekInput(BridgeTeachingWeekInput v) =>
    TeachingWeekInput(
      monday: v.monday,
      first: v.first,
      last: v.last,
      pattern: fromTeachingWeekPattern(v.pattern),
      weekday: v.weekday,
      hour: v.hour,
      minute: v.minute,
      second: v.second,
      skips: v.skips.map((v) => v).toList(),
    );
BridgeTeachingWeekInput toTeachingWeekInput(TeachingWeekInput v) =>
    BridgeTeachingWeekInput(
      monday: v.monday,
      first: v.first,
      last: v.last,
      pattern: toTeachingWeekPattern(v.pattern),
      weekday: v.weekday,
      hour: v.hour,
      minute: v.minute,
      second: v.second,
      skips: v.skips.map((v) => v).toList(),
    );
TeachingWeekRule fromTeachingWeekRule(BridgeTeachingWeekRule v) =>
    TeachingWeekRule(
      start: fromAgendaTime(v.start),
      rrule: v.rrule,
      exdates: v.exdates.map((v) => fromAgendaTime(v)).toList(),
    );
CacheMaintenanceFailure fromCacheFailure(CacheError v) => switch (v) {
  CacheError.unavailable => CacheMaintenanceFailure.unavailable,
  CacheError.invalidInput => CacheMaintenanceFailure.invalidInput,
  CacheError.corrupt => CacheMaintenanceFailure.corrupt,
  CacheError.unsupportedVersion => CacheMaintenanceFailure.unsupportedVersion,
  CacheError.inactive => CacheMaintenanceFailure.inactive,
  CacheError.superseded => CacheMaintenanceFailure.superseded,
  CacheError.capacity => CacheMaintenanceFailure.capacity,
  CacheError.busy => CacheMaintenanceFailure.busy,
};
CacheError toCacheFailure(CacheMaintenanceFailure v) => switch (v) {
  CacheMaintenanceFailure.unavailable => CacheError.unavailable,
  CacheMaintenanceFailure.invalidInput => CacheError.invalidInput,
  CacheMaintenanceFailure.corrupt => CacheError.corrupt,
  CacheMaintenanceFailure.unsupportedVersion => CacheError.unsupportedVersion,
  CacheMaintenanceFailure.inactive => CacheError.inactive,
  CacheMaintenanceFailure.superseded => CacheError.superseded,
  CacheMaintenanceFailure.capacity => CacheError.capacity,
  CacheMaintenanceFailure.busy => CacheError.busy,
};

BridgeAgendaItem toAgendaItem(AgendaItem item) => BridgeAgendaItem(
  id: item.id,
  content: toAgendaContent(item.content),
  rrule: item.rrule,
  exdates: item.exdates.map(toAgendaTime).toList(),
  overrides: [
    for (final o in item.overrides)
      BridgeAgendaOverride(
        recurrenceId: o.recurrenceId,
        content: toAgendaContent(o.content),
      ),
  ],
  completions: [
    for (final c in item.completions)
      BridgeAgendaCompletion(
        recurrenceId: c.recurrenceId,
        completedAt: c.completedAt == null
            ? null
            : toAgendaTime(c.completedAt!),
      ),
  ],
  createdAt: toAgendaTime(item.createdAt),
  updatedAt: toAgendaTime(item.updatedAt),
  deletedAt: item.deletedAt == null ? null : toAgendaTime(item.deletedAt!),
  locallyModified: item.locallyModified,
);
