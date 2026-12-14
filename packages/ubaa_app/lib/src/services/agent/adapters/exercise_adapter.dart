part of 'domain_host.dart';

String _exerciseKey(BridgeExerciseRequest request) =>
    'exercise:${request.date}:${request.classifyId}:${request.itemId}';

extension ExerciseAdapter on AgentDomainHost {
  Future<AgentActionForm> _exercise(_Valid valid) async {
    final form = ui.sport ?? _changed();
    final job = _job(valid);
    final data = await job.read(CoreSlotId.ygdk);
    bool eligible(FeatureDetail row) {
      final action = row.action<YgdkSubmitAction>();
      final item = row.presentation;
      return item is YgdkItemPresentation &&
          action != null &&
          action.hasCanonicalTarget &&
          action.itemId == item.itemId;
    }

    final options = data.details.where(eligible).toList();
    if (options.isEmpty) _changed();
    final input = await form(options) ?? _changed();
    final action = input.action;
    final selected =
        options
            .where((row) => identical(row.action<YgdkSubmitAction>(), action))
            .singleOrNull ??
        _changed();
    String today() => homeDateKey(homeCampusTime(store.currentTimestamp()));
    final date = today();
    final route = data.resolvedRoute!;
    final key = 'exercise:$date:${action.classifyId}:${action.itemId}';
    Future<bool> current() async {
      final fresh = await job.read(CoreSlotId.ygdk);
      final matches = fresh.details.where(eligible).where((row) {
        final item = row.action<YgdkSubmitAction>()!;
        return item.classifyId == action.classifyId &&
            item.itemId == action.itemId &&
            row.title == selected.title;
      });
      return date == today() &&
          route == fresh.resolvedRoute &&
          matches.length == 1 &&
          await valid();
    }

    if (!await current()) _changed();
    final title =
        '${selected.title} · $date · ${input.startTime} 至 ${input.endTime} · ${input.shareToSquare ? "公开到广场" : "不公开"}';
    final baseline = BridgeExerciseRequest(
      classifyId: action.classifyId,
      itemId: action.itemId,
      date: date,
      route: route.name,
    );
    late final AgentActionForm prepared;
    prepared = AgentActionForm(key, route.name, title, '提交所选项目和照片', () async {
      if (!await current()) return _State.rejected;
      final result = await writes.ygdkSubmit(input);
      await job.receipt(Future.value(result));
      final receipt = result.ygdkReceipt;
      if (!result.success) return _status(job.outcome);
      if (receipt == null ||
          !receipt.isValid ||
          result.resolvedRoute != route) {
        return _State.unknown;
      }
      prepared.exerciseRecordId = receipt.recordId;
      return _checkExercise(baseline, job, receipt.recordId);
    }, exercise: baseline);
    return prepared;
  }

  Future<_State> _checkExercise(
    BridgeExerciseRequest request,
    BusinessJob job, [
    int? record,
  ]) async {
    record ??= request.recordId;
    if (record == null) return _State.unknown;
    final data = await job.read(
      YgdkRecordsKey(classifyId: request.classifyId!),
    );
    if (data.resolvedRoute?.name != request.route) return _State.unknown;
    return data.details
            .map((row) => row.presentation)
            .whereType<YgdkRecordPresentation>()
            .any(
              (row) => row.recordId == record && row.itemId == request.itemId,
            )
        ? _State.verified
        : _State.unknown;
  }
}
