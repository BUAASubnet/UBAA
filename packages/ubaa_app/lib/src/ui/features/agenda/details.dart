part of 'view.dart';

extension AgendaDetails on AgendaViewState {
  Future<AgendaEditScope?> chooseScope() =>
      agendaChooseEditScope(context, generation: generation);

  Future<void> complete(AgendaEntry entry, bool value) {
    final token = generation.value;
    return change(() async {
      final local = entry.local;
      if (local != null) {
        await agendaCompleteLocal(service, local, value);
      } else {
        final time = agendaTime(campusDate(clock.now()));
        final old = await service.overlay(entry.school!.key);
        if (!current(token)) return;
        await service.setOverlay(
          AgendaOverlayDraft(
            key: entry.school!.key,
            completedAt: value ? time : null,
            completionOverride: true,
            hidden: old?.value.hidden ?? entry.hidden,
            note: old?.value.note ?? entry.note,
          ),
          time,
        );
      }
    });
  }

  Future<AgendaItem?> detailItem(String id, int token) =>
      agendaLoadItem(context, service, id, isCurrent: () => current(token));

  Future<void> editEntry(AgendaEntry entry) async {
    final token = generation.value;
    final item = await detailItem(entry.local!.itemId, token);
    if (!current(token) || item == null) return;
    final scope = item.rrule == null
        ? AgendaEditScope.all
        : await chooseScope();
    if (scope != null && current(token)) {
      await edit(item: item, occurrence: entry.local, scope: scope);
    }
  }

  Future<void> deleteEntry(AgendaEntry entry) {
    final token = generation.value;
    return agendaDeleteLocalEntry(
      context,
      entry: entry,
      service: service,
      generation: generation,
      isCurrent: () => current(token),
      runChange: change,
    );
  }

  Future<void> saveNote(AgendaEntry entry, String note) async {
    final token = generation.value;
    await change(() async {
      final old = await service.overlay(entry.school!.key);
      if (!current(token)) return;
      await service.setOverlay(
        AgendaOverlayDraft(
          key: entry.school!.key,
          completedAt: old?.value.completedAt,
          completionOverride: old?.value.completionOverride ?? false,
          hidden: entry.hidden,
          note: note,
        ),
        agendaTime(campusDate(clock.now())),
      );
    });
  }

  Future<void> toggleHidden(AgendaEntry entry) async {
    final token = generation.value;
    await change(() async {
      final old = await service.overlay(entry.school!.key);
      if (!current(token)) return;
      await service.setOverlay(
        AgendaOverlayDraft(
          key: entry.school!.key,
          completedAt: old?.value.completedAt,
          completionOverride: old?.value.completionOverride ?? false,
          hidden: !entry.hidden,
          note: old?.value.note ?? entry.note,
        ),
        agendaTime(campusDate(clock.now())),
      );
    });
  }

  Widget detailContent(
    AgendaEntry entry,
    VoidCallback close, {
    bool modal = false,
  }) {
    final token = generation.value;
    void action(VoidCallback run, {bool dismiss = true}) {
      if (!current(token)) return;
      if (dismiss) close();
      run();
    }

    final openCourse = CourseHubEntries.of(
      context,
    )?.course(entry.local?.content.courseKey);
    return AgendaDetailContent(
      key: ValueKey('${agendaEntryKey(entry)}:${entry.note}'),
      entry: entry,
      conflicts: agendaEntryConflicts(entry, result?.entries ?? []),
      busy: busy,
      modal: modal,
      onClose: close,
      onEdit: () => action(() => unawaited(editEntry(entry))),
      onDelete: () => action(() => unawaited(deleteEntry(entry))),
      onComplete: () => action(
        () => unawaited(complete(entry, !entry.completed)),
        dismiss: modal,
      ),
      onSaveNote: (note) =>
          action(() => unawaited(saveNote(entry, note)), dismiss: modal),
      onHide: () => action(() => unawaited(toggleHidden(entry))),
      onOpenSchool: () => action(
        () => widget.onOpenSchool(agendaNavigation(entry.school!.navigation)),
      ),
      onOpenCourse: openCourse == null ? null : () => action(openCourse),
    );
  }

  Future<void> details(AgendaEntry entry) async {
    await showUiSheet<void>(
      context,
      builder: (sheet) =>
          bound(detailContent(entry, () => Navigator.pop(sheet), modal: true)),
    );
  }
}
