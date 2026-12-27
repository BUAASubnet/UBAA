part of 'view.dart';

extension _AgendaFilters on AgendaViewState {
  bool _sourceAllowed(String source, AccountScope scope) => switch (source) {
    '博雅' => featureAudience(FeatureId.bykc).matches(scope),
    '阳光打卡' => featureAudience(FeatureId.ygdk).matches(scope),
    '研讨室' => featureAudience(FeatureId.cgyy).matches(scope),
    _ => true,
  };

  void _syncFilterScope() {
    if (!_sourceAllowed(filter, AccountScopeScope.effectiveScopeOf(context))) {
      filter = '全部';
    }
  }

  Widget _buildFilters({VoidCallback? onUpdate, bool showReset = false}) {
    final scope = AccountScopeScope.effectiveScopeOf(context);
    void apply(VoidCallback action) {
      update(action);
      onUpdate?.call();
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        UiFilterSection(
          title: '事项来源',
          chips: [
            for (final source in [
              '全部',
              '课程',
              '作业',
              '博雅',
              '考试',
              '研讨室',
              '每日课程',
              '阳光打卡',
              '我的',
            ])
              if (_sourceAllowed(source, scope))
                ChoiceChip(
                  label: Text(source),
                  selected: filter == source,
                  onSelected: (_) => apply(() => filter = source),
                ),
          ],
        ),
        const SizedBox(height: 12),
        SwitchListTile.adaptive(
          contentPadding: EdgeInsets.zero,
          title: const Text('仅看待办'),
          value: todos,
          onChanged: (value) => apply(() => todos = value),
        ),
        SwitchListTile.adaptive(
          contentPadding: EdgeInsets.zero,
          title: const Text('显示已完成'),
          value: includeCompleted,
          onChanged: (value) => apply(() => includeCompleted = value),
        ),
        SwitchListTile.adaptive(
          contentPadding: EdgeInsets.zero,
          title: const Text('显示已隐藏'),
          value: includeHidden,
          onChanged: (value) => apply(() => includeHidden = value),
        ),
        if (showReset && _selectedFilterCount > 0) ...[
          const SizedBox(height: 4),
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: TextButton.icon(
              onPressed: () => apply(_resetFilters),
              icon: const Icon(Icons.restart_alt, size: 18),
              label: const Text('重置'),
            ),
          ),
        ],
      ],
    );
  }

  Future<void> _showFilters() async {
    await showUiSheet<void>(
      context,
      builder: (context) => bound(
        StatefulBuilder(
          builder: (context, refresh) => UiSheetBody(
            title: '筛选日程',
            children: [filters(onUpdate: () => refresh(() {}))],
            primaryAction: FilledButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('完成'),
            ),
            actions: [
              OutlinedButton(
                onPressed: () {
                  update(_resetFilters);
                  refresh(() {});
                },
                child: const Text('重置'),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildQuickFilters() {
    final scope = AccountScopeScope.effectiveScopeOf(context);
    final items = [
      for (final name in AgendaViewState._quickFilters)
        if (_sourceAllowed(name, scope)) name,
    ];
    final gutter = UbaaTheme.pagePadding(MediaQuery.sizeOf(context).width);
    return UiChipStrip(
      key: const ValueKey('agenda-quick-filters'),
      spacing: 6,
      padding: EdgeInsets.symmetric(horizontal: gutter),
      children: [
        for (final name in items)
          ChoiceChip(
            label: Text(name),
            selected: name == '待办'
                ? todos
                : name == '全部'
                ? filter == '全部' && !todos
                : filter == name,
            showCheckmark: false,
            visualDensity: VisualDensity.compact,
            onSelected: (_) => update(() {
              if (name == '待办') {
                todos = !todos;
              } else if (name == '全部') {
                filter = '全部';
                todos = false;
              } else {
                filter = filter == name ? '全部' : name;
              }
            }),
          ),
      ],
    );
  }
}
