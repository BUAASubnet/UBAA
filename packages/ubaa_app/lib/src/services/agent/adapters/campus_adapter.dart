part of 'catalog_adapter.dart';

extension AgentCampusAdapter on AgentCatalogAdapter {
  Future<BridgeCatalogPage> _guide(_Scope scope, _Valid valid) async {
    if (scope == _Scope.appStatus) {
      final session = writes;
      return _page([
        BridgeCatalogRow(
          key: 'campus',
          title: '当前校区',
          summary: store.accountScopeSnapshot.effectiveCampus.label,
          folder: false,
        ),
        if (session is AppSession)
          BridgeCatalogRow(
            key: 'network',
            title: '设备网络',
            summary: session.offline.value ? '离线' : '在线',
            folder: false,
          ),
        BridgeCatalogRow(
          key: 'session',
          title: '应用会话',
          summary: '已绑定当前账号，Bridge v${client.contractVersion}',
          folder: false,
        ),
      ]);
    }
    final run = guide ?? _changed();
    final card = await run(
      const AiGuidePlan(command: AiGuideCommand.publicCampus),
      valid,
    );
    if (card == null || card.unknown) _changed();
    return _page([
      if (card.note case final note?)
        BridgeCatalogRow(
          key: 'guide',
          title: card.title,
          summary: note,
          folder: false,
        ),
      for (final (index, row) in card.rows.indexed)
        _row('guide_$index', row, false),
    ]);
  }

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
    return AgentActionForm(key, route.name, title, '提交所选项目和照片', () async {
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
      _exerciseReceipts[key] = (
        action.classifyId,
        action.itemId,
        receipt.recordId,
      );
      return _checkExercise(
        BridgeCatalogRequest(target: key, route: route.name),
        job,
      );
    });
  }

  Future<_State> _checkExercise(
    BridgeCatalogRequest request,
    BusinessJob job,
  ) async {
    final receipt = _exerciseReceipts[request.target];
    if (receipt == null) return _State.unknown;
    final data = await job.read(YgdkRecordsKey(classifyId: receipt.$1));
    if (data.resolvedRoute?.name != request.route) return _State.unknown;
    final rows = data.details
        .map((row) => row.presentation)
        .whereType<YgdkRecordPresentation>();
    return rows.any(
          (row) => row.recordId == receipt.$3 && row.itemId == receipt.$2,
        )
        ? _State.verified
        : _State.unknown;
  }
}
