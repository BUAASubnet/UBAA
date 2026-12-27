part of 'view.dart';

class _Stations extends StatefulWidget {
  const _Stations({required this.service});
  final CloudPrintService service;

  @override
  State<_Stations> createState() => _StationsState();
}

class _StationsState extends State<_Stations> {
  bool _loading = true;
  late Future<List<PrintStation>> _read = _startLoad();

  Future<List<PrintStation>> _startLoad() {
    _loading = true;
    final pending = Future.sync(widget.service.stations);
    void finish() {
      if (mounted && identical(_read, pending)) {
        setState(() => _loading = false);
      }
    }

    unawaited(
      pending.then<void>(
        (_) => finish(),
        onError: (Object _, StackTrace _) => finish(),
      ),
    );
    return pending;
  }

  void _reload() => setState(() => _read = _startLoad());

  Future<void> _refresh() {
    _reload();
    return _read.then<void>((_) {}, onError: (Object _) {});
  }

  @override
  void deactivate() {
    UiUtilitySyncScope.publish(context, _cloudPrintSyncKey, null);
    super.deactivate();
  }

  @override
  Widget build(BuildContext context) {
    final hasScope = UiUtilitySyncScope.hasScope(context);
    if (hasScope) {
      UiUtilitySyncScope.publish(
        context,
        _cloudPrintSyncKey,
        UiUtilitySyncState(
          onRefresh: _refresh,
          busy: _loading,
          refreshTooltip: '刷新打印点',
        ),
      );
    }
    final showInlineRefresh = !uiIsTouchPlatform(context) && !hasScope;
    return _Load(
      read: _read,
      retry: _reload,
      body: (List<PrintStation> stations) {
        if (stations.isEmpty) {
          return PullToRefresh(
            onRefresh: _refresh,
            child: const RefreshViewport(
              child: UiStatePanel(
                icon: Icons.print_disabled_outlined,
                title: '暂无可显示的打印点',
                detail: '请下拉刷新重试',
              ),
            ),
          );
        }
        final groups = <String, List<PrintStation>>{};
        for (final station in stations) {
          groups.putIfAbsent(station.group ?? '其他打印点', () => []).add(station);
        }
        return PullToRefresh(
          onRefresh: _refresh,
          child: ListView(
            physics: const AlwaysScrollableScrollPhysics(),
            padding: UbaaTheme.pageInsets(context, top: 0),
            children: [
              if (showInlineRefresh)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('设备状态'),
                  trailing: IconButton(
                    tooltip: '刷新打印点',
                    icon: const Icon(Icons.refresh),
                    onPressed: _reload,
                  ),
                ),
              for (final group in groups.entries) ...[
                if (group.key != groups.keys.first || showInlineRefresh)
                  const Divider(),
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  child: Text(
                    group.key,
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                ),
                for (final station in group.value)
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: const Icon(Icons.print_outlined),
                    title: Text(station.name),
                    subtitle: Text(
                      [
                        station.state,
                        if (station.papers.isNotEmpty)
                          station.papers.join(' / '),
                        if (station.capabilities.isNotEmpty)
                          station.capabilities.join('、'),
                      ].join(' · '),
                    ),
                  ),
              ],
            ],
          ),
        );
      },
    );
  }
}

class _Records extends StatefulWidget {
  const _Records({required this.service});
  final CloudPrintService service;

  @override
  State<_Records> createState() => _RecordsState();
}

class _RecordsState extends State<_Records> {
  late DateTimeRange _range = _initialRange();
  PrintRecordKind _kind = PrintRecordKind.print;
  int _page = 1;
  bool _loading = true;
  late Future<PrintRecords> _read = _load();

  DateTimeRange _initialRange() {
    final now = uiCampusNow();
    return DateTimeRange(
      start: DateTime(now.year, now.month, now.day - 29),
      end: DateTime(now.year, now.month, now.day),
    );
  }

  Future<PrintRecords> _load() {
    _loading = true;
    final pending = Future.sync(
      () => widget.service.records(_range.start, _range.end, _kind, _page),
    );
    void finish() {
      if (mounted && identical(_read, pending)) {
        setState(() => _loading = false);
      }
    }

    unawaited(
      pending.then<void>(
        (_) => finish(),
        onError: (Object _, StackTrace _) => finish(),
      ),
    );
    return pending;
  }

  void _go(int page) => setState(() {
    _page = page;
    _read = _load();
  });

  @override
  void deactivate() {
    UiUtilitySyncScope.publish(context, _cloudPrintSyncKey, null);
    super.deactivate();
  }

  Future<void> _chooseDates() async {
    final range = await uiShowDateRangePicker(
      context,
      firstDate: DateTime(2000),
      lastDate: _initialRange().end,
      initialDateRange: _range,
    );
    if (range == null || !mounted) return;
    _range = range;
    _go(1);
  }

  String _short(DateTime date) =>
      MaterialLocalizations.of(context).formatCompactDate(date);

  Future<void> _refresh() {
    _go(_page);
    return _read.then<void>((_) {}, onError: (Object _) {});
  }

  @override
  Widget build(BuildContext context) {
    final hasScope = UiUtilitySyncScope.hasScope(context);
    if (hasScope) {
      UiUtilitySyncScope.publish(
        context,
        _cloudPrintSyncKey,
        UiUtilitySyncState(
          onRefresh: _refresh,
          busy: _loading,
          refreshTooltip: '刷新使用记录',
        ),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        UiChipStrip(
          spacing: 8,
          padding: UbaaTheme.pageInsets(context, top: 0, bottom: 8),
          children: [
            OutlinedButton.icon(
              onPressed: _chooseDates,
              icon: const Icon(Icons.date_range_outlined),
              label: Text('${_short(_range.start)} – ${_short(_range.end)}'),
            ),
            for (final (kind, label) in [
              (PrintRecordKind.print, '打印'),
              (PrintRecordKind.copy, '复印'),
              (PrintRecordKind.scan, '扫描'),
            ])
              ChoiceChip(
                label: Text(label),
                selected: _kind == kind,
                onSelected: (_) {
                  _kind = kind;
                  _go(1);
                },
              ),
            if (!uiIsTouchPlatform(context) && !hasScope)
              IconButton(
                tooltip: '刷新使用记录',
                onPressed: _refresh,
                icon: const Icon(Icons.refresh),
              ),
          ],
        ),
        Expanded(
          child: _Load(
            read: _read,
            retry: () => _go(_page),
            body: (PrintRecords result) => result.items.isEmpty
                ? PullToRefresh(
                    onRefresh: _refresh,
                    child: const RefreshViewport(
                      child: UiStatePanel(
                        icon: Icons.history_outlined,
                        title: '该日期范围内没有记录',
                        detail: '可切换上方日期或类型查看历史使用记录',
                      ),
                    ),
                  )
                : PullToRefresh(
                    onRefresh: _refresh,
                    child: ListView.builder(
                      physics: const AlwaysScrollableScrollPhysics(),
                      padding: UbaaTheme.pageInsets(context, top: 0),
                      itemCount: result.items.length + 1,
                      itemBuilder: (context, index) {
                        if (index == result.items.length) {
                          return Center(
                            child: Wrap(
                              crossAxisAlignment: WrapCrossAlignment.center,
                              children: [
                                IconButton(
                                  tooltip: '上一页',
                                  onPressed: _page > 1
                                      ? () => _go(_page - 1)
                                      : null,
                                  icon: const Icon(Icons.chevron_left),
                                ),
                                Text('第 $_page / ${result.totalPages} 页'),
                                IconButton(
                                  tooltip: '下一页',
                                  onPressed: _page < result.totalPages
                                      ? () => _go(_page + 1)
                                      : null,
                                  icon: const Icon(Icons.chevron_right),
                                ),
                              ],
                            ),
                          );
                        }
                        final record = result.items[index];
                        return ListTile(
                          contentPadding: EdgeInsets.zero,
                          title: Text(_dateTime(record.date, record.time)),
                          subtitle: Text(
                            [
                              '${record.pages} 页',
                              if (record.paper != null) record.paper!,
                              '免费额度 ${_yuan(record.freeCents)}',
                              '校园卡 ${_yuan(record.cardCents)}',
                              '其他 ${_yuan(record.otherCents)}',
                              '合计 ${_yuan(record.freeCents + record.cardCents + record.otherCents)}',
                            ].join(' · '),
                          ),
                        );
                      },
                    ),
                  ),
          ),
        ),
      ],
    );
  }

  String _yuan(int cents) => '¥${(cents / 100).toStringAsFixed(2)}';
}
