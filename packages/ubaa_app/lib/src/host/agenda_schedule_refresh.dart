import 'package:ubaa_app/ubaa_app.dart';

List<Future<void>> refreshMissingAgendaSchedule(
  ResourceStore store,
  DateTime now,
) {
  return <Future<void>>[
    if (!store.scheduleTerms.value.hasData ||
        store.scheduleTerms.value.stale ||
        store.scheduleTerms.isStale(now))
      store.refreshCoreSlot(CoreSlotId.scheduleTerms, userInitiated: false),
    if (!store.scheduleWeeks.value.hasData ||
        store.scheduleWeeks.value.stale ||
        store.scheduleWeeks.isStale(now))
      store.refreshCoreSlot(CoreSlotId.scheduleWeeks, userInitiated: false),
    if (!store.scheduleWeek.value.hasData ||
        store.scheduleWeek.value.stale ||
        store.scheduleWeek.isStale(now))
      store.refreshCoreSlot(CoreSlotId.scheduleWeek, userInitiated: false),
  ];
}
