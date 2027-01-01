part of 'view.dart';

extension _IhomeCards on _IhomeViewState {
  Widget _appealCard(BuildContext context, IhomeEntry entry) {
    final id = entry.appeal.id;
    // 详情读取只补充进度与操作状态，列表正文保持原位，避免打断选择复制。
    final appeal = entry.appeal;
    final detail = _details[id]?.data;
    final reaction = detail ?? appeal;
    final expanded = _expanded.contains(_entryKey(entry));
    final busy = _busy.contains(id), loading = _detailLoading.contains(id);
    final disabled =
        widget.connecting ||
        _loading ||
        busy ||
        loading ||
        _uncertain.contains(id);
    return Card(
      key: ValueKey(_entryKey(entry)),
      margin: const EdgeInsets.only(bottom: 8),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // 正文完整展开，由外层列表滚动，避免继承下拉刷新的滚动配置。
                SelectableText(
                  appeal.content,
                  scrollPhysics: const NeverScrollableScrollPhysics(),
                ),
                const SizedBox(height: 8),
                Text(
                  [
                    appeal.category,
                    appeal.status,
                    appeal.publishedAt,
                  ].where((s) => s.isNotEmpty).join(' · '),
                  style: Theme.of(context).textTheme.bodySmall,
                ),
                if (appeal.replies.isNotEmpty) ...[
                  const Divider(),
                  for (final reply in appeal.replies)
                    Padding(
                      padding: const EdgeInsets.only(top: 4, bottom: 4),
                      child: SelectableText(
                        reply.department.isEmpty
                            ? reply.content
                            : '${reply.department}：${reply.content}',
                        scrollPhysics: const NeverScrollableScrollPhysics(),
                      ),
                    ),
                ],
                if (entry.evaluation != null) ...[
                  const Divider(),
                  Text('我的评价：${entry.evaluation!.content}'),
                  Text(
                    '响应速度 ${entry.evaluation!.speed} · 满意度 ${entry.evaluation!.satisfaction} · 解决程度 ${entry.evaluation!.degree}',
                  ),
                ],
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
            child: Wrap(
              spacing: 8,
              runSpacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                _ihomeReaction(
                  context,
                  selected: reaction.isFollowed == true,
                  label: '关注',
                  icon: Icons.star_border,
                  selectedIcon: Icons.star,
                  count: reaction.followCount,
                  onPressed: disabled || reaction.isFollowed == null
                      ? null
                      : () => _react(reaction, IhomeReaction.follow),
                ),
                if (_config?.supportEnabled == true)
                  _ihomeReaction(
                    context,
                    selected: reaction.isSupported == true,
                    label: _config!.supportLabel,
                    icon: Icons.thumb_up_outlined,
                    selectedIcon: Icons.thumb_up,
                    count: reaction.supportCount,
                    onPressed: disabled || reaction.isSupported == null
                        ? null
                        : () => _react(reaction, IhomeReaction.support),
                  ),
                TextButton.icon(
                  onPressed: busy ? null : () => _toggle(entry),
                  icon: Icon(expanded ? Icons.expand_less : Icons.expand_more),
                  label: Text(expanded ? '收起详情' : '查看详情'),
                ),
                if (_scope == IhomeScope.mine && appeal.canEvaluate)
                  FilledButton.tonalIcon(
                    style: FilledButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                    ),
                    onPressed: widget.connecting || busy
                        ? null
                        : () => _openEvaluateAppeal(appeal),
                    icon: const Icon(Icons.rate_review_outlined, size: 18),
                    label: const Text('去评价'),
                  ),
              ],
            ),
          ),
          if (loading || _submitting.contains(id))
            const LoadingPlaceholder(compact: true),
          if (_detailErrors[id] case final error?)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: UiInlineRetry(
                message: error.message,
                error: error,
                onRetry: loading || busy ? null : () => _readDetail(id),
                label: _uncertain.contains(id) ? '刷新' : '重试',
              ),
            ),
          if (expanded && detail != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Divider(height: 1),
                  const SizedBox(height: 12),
                  Text(
                    '处理进度',
                    style: Theme.of(context).textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                  const SizedBox(height: 8),
                  if (detail.history.isEmpty) const Text('暂无处理进度'),
                  // 时间线：圆点加竖线，按上游给出的顺序排列。
                  for (final (i, history) in detail.history.indexed)
                    _ihomeHistoryStep(
                      context,
                      history.content,
                      history.createdAt,
                      last: i == detail.history.length - 1,
                    ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

/// 沿旧版使用图标切换和独立数量，视觉紧凑并保留完整点击区域。
Widget _ihomeReaction(
  BuildContext context, {
  required bool selected,
  required String label,
  required IconData icon,
  required IconData selectedIcon,
  required int? count,
  required VoidCallback? onPressed,
}) => Row(
  mainAxisSize: MainAxisSize.min,
  children: [
    IconButton(
      tooltip: selected ? '取消$label' : label,
      isSelected: selected,
      iconSize: 20,
      icon: Icon(icon),
      selectedIcon: Icon(selectedIcon),
      style: IconButton.styleFrom(
        foregroundColor: selected
            ? Theme.of(context).colorScheme.primary
            : Theme.of(context).colorScheme.onSurfaceVariant,
      ),
      onPressed: onPressed,
    ),
    if (count != null)
      Text(
        '$count',
        style: Theme.of(context).textTheme.labelMedium?.copyWith(
          color: Theme.of(context).colorScheme.onSurfaceVariant,
        ),
      ),
  ],
);

Widget _ihomeHistoryStep(
  BuildContext context,
  String body,
  String date, {
  required bool last,
}) {
  final theme = Theme.of(context);
  final colors = theme.colorScheme;
  return IntrinsicHeight(
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SizedBox(
          width: 16,
          child: Column(
            children: [
              const SizedBox(height: 6),
              Container(
                width: 8,
                height: 8,
                decoration: BoxDecoration(
                  color: colors.primary,
                  shape: BoxShape.circle,
                ),
              ),
              if (!last)
                Expanded(
                  child: Container(width: 1.5, color: colors.outlineVariant),
                ),
            ],
          ),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Padding(
            padding: EdgeInsets.only(bottom: last ? 0 : 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SelectableText(
                  body,
                  scrollPhysics: const NeverScrollableScrollPhysics(),
                ),
                if (date.isNotEmpty)
                  Text(
                    date,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: colors.onSurfaceVariant,
                    ),
                  ),
              ],
            ),
          ),
        ),
      ],
    ),
  );
}

class _IhomeNoticeCard extends StatefulWidget {
  const _IhomeNoticeCard({
    required this.service,
    required this.notice,
    super.key,
  });
  final IhomeService service;
  final IhomeNotice notice;
  @override
  State<_IhomeNoticeCard> createState() => _IhomeNoticeCardState();
}

class _IhomeNoticeCardState extends State<_IhomeNoticeCard> {
  Future<ReadResult<IhomeNotice>>? _future;
  bool _expanded = false;
  @override
  void didUpdateWidget(covariant _IhomeNoticeCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.notice, widget.notice) ||
        !identical(oldWidget.service, widget.service)) {
      _future = _expanded ? widget.service.notice(widget.notice.id) : null;
    }
  }

  @override
  Widget build(BuildContext context) => Card(
    margin: const EdgeInsets.only(bottom: 8),
    clipBehavior: Clip.antiAlias,
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ListTile(
          title: Text(widget.notice.title),
          // 上游没给日期时不留空副标题，标题保持垂直居中。
          subtitle: widget.notice.date.trim().isEmpty
              ? null
              : Text(widget.notice.date),
          trailing: Icon(_expanded ? Icons.expand_less : Icons.expand_more),
          onTap: () => setState(() {
            _expanded = !_expanded;
            if (_expanded) _future ??= widget.service.notice(widget.notice.id);
          }),
        ),
        if (_expanded)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
            child: FutureBuilder<ReadResult<IhomeNotice>>(
              future: _future,
              builder: (context, snapshot) {
                if (snapshot.connectionState != ConnectionState.done)
                  return const LoadingPlaceholder(compact: true);
                if (snapshot.hasError) {
                  final error = _ihomeError(snapshot.error!, '公告读取失败');
                  return UiInlineRetry(
                    message: error.message,
                    error: error,
                    onRetry: () => setState(
                      () => _future = widget.service.notice(widget.notice.id),
                    ),
                  );
                }
                return SelectableText(
                  snapshot.data!.data.content,
                  scrollPhysics: const NeverScrollableScrollPhysics(),
                );
              },
            ),
          ),
      ],
    ),
  );
}
