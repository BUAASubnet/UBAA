part of 'chat_task.dart';

(String, String?) _historyPage(AiHistoryCardKind kind) => switch (kind) {
  AiHistoryCardKind.academic => ('课程信息', 'spoc'),
  AiHistoryCardKind.assignments => ('作业', 'assignments'),
  AiHistoryCardKind.classrooms => ('空教室', 'classroom'),
  AiHistoryCardKind.seats => ('图书馆座位', 'libbook'),
  AiHistoryCardKind.bookings => ('我的预约', null),
  AiHistoryCardKind.grades => ('成绩与学分', 'grades'),
  AiHistoryCardKind.boya => ('博雅课程', 'boya'),
  AiHistoryCardKind.evaluations => ('评教', 'evaluation'),
  AiHistoryCardKind.recording => ('课堂录播', null),
  AiHistoryCardKind.operation => ('执行回执', null),
  AiHistoryCardKind.renewed => ('续借回执', 'loans'),
  AiHistoryCardKind.reserved => ('预约回执', 'venues'),
  AiHistoryCardKind.todo => ('待办', 'agenda'),
  AiHistoryCardKind.event => ('日程', 'agenda'),
  AiHistoryCardKind.exams => ('考试', 'exam'),
  AiHistoryCardKind.schedule => ('课表', 'schedule'),
  AiHistoryCardKind.busy => ('已占用时段', 'agenda'),
  AiHistoryCardKind.free => ('空闲时段', 'agenda'),
  AiHistoryCardKind.loans => ('当前借阅', 'loans'),
  AiHistoryCardKind.venues => ('场地与时段', 'venues'),
};

/// 保留原历史定位。刷新只更新当前页显示的资料，不把结果带回对话或办理入口。
class ChatHistoryCard extends StatefulWidget {
  const ChatHistoryCard({
    super.key,
    required this.card,
    this.identity,
    this.onRecording,
    required this.service,
    required this.profile,
    required this.openOriginal,
  });
  final AiHistoryCard card;
  final AiHistoryCardKey? identity;
  final ValueChanged<AiRecordingPoint>? onRecording;
  final AiService service;
  final AiModelProfile? profile;
  final VoidCallback? Function(String) openOriginal;

  @override
  State<ChatHistoryCard> createState() => _ChatHistoryCardState();
}

class _ChatHistoryCardState extends State<ChatHistoryCard>
    with AutomaticKeepAliveClientMixin {
  bool _loading = false;
  bool _expanded = false;
  String? _message;

  @override
  bool get wantKeepAlive => _loading || _message != null;

  Future<void> _refresh() async {
    final route = ModalRoute.of(context);
    final identity = widget.identity;
    final profile = widget.profile;
    final owner = widget.service;
    if (identity == null ||
        _loading ||
        profile == null ||
        owner is! AiHistoryActions ||
        route?.isCurrent != true) {
      return;
    }
    final actions = owner as AiHistoryActions;
    setState(() => _loading = true);
    updateKeepAlive();
    String? message;
    try {
      final item = await actions.recheckHistoryItem(
        identity,
        expectedProfile: profile,
      );
      message = '当前事项\n${_agendaDetails(item.content)}';
    } on AiException catch (error) {
      message = error.message;
    } on Object {
      message = '未能复查原事项，请在日程中查看。';
    }
    if (!mounted) return;
    setState(() {
      _loading = false;
      if (route?.isCurrent == true &&
          identity == widget.identity &&
          identical(owner, widget.service) &&
          identical(profile, widget.profile)) {
        _message = message;
      }
    });
    updateKeepAlive();
  }

  Widget _header(String title, String source, bool loan) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final card = widget.card;
    final rows = card.rows;
    final status = card.coverage;
    return Row(
      children: [
        Icon(_domainIcon(card.kind), size: 18, color: colors.primary),
        const SizedBox(width: 6),
        Expanded(
          child: Wrap(
            spacing: 6,
            runSpacing: 4,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(
                title,
                style: theme.textTheme.titleSmall?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
              _tag(context, '${rows.length} 条'),
              if (status != null && status != AiTaskCoverage.complete)
                _tag(context, _coverage(status)),
            ],
          ),
        ),
        ChatCopy(
          '卡片摘要',
          () => [
            title,
            source,
            if (status != null) _coverage(status),
            _rowSummary(rows, loan, status),
          ].join('\n'),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final card = widget.card;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final status = card.coverage;
    final (title, command) = _historyPage(card.kind);
    final open = command == null ? null : widget.openOriginal(command);
    final allowed =
        widget.service is AiHistoryActions && widget.profile != null;
    final source = '获取于 ${_fetched(card.fetchedAtMs)}';
    final rows = card.rows;
    final loan = command == 'loans';
    final visible = _expanded ? rows : rows.take(3);
    return Card.outlined(
      margin: const EdgeInsets.only(bottom: 12),
      color: colors.surfaceContainerLow,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(width: .6, color: colors.outlineVariant),
      ),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _header(title, source, loan),
            Text(
              source,
              style: theme.textTheme.bodySmall?.copyWith(
                color: colors.onSurfaceVariant,
              ),
            ),
            if (rows.isEmpty) Text(_rowSummary(rows, loan, status)),
            for (final (index, row) in visible.indexed) ...[
              if (index > 0)
                Divider(
                  height: 1,
                  thickness: .6,
                  color: colors.outlineVariant.withValues(alpha: .55),
                ),
              _entry(
                context,
                row,
                loan: loan,
                open: open,
                onRecording: widget.onRecording,
              ),
            ],
            if (_message case final message?) ...[
              const SizedBox(height: 6),
              Text(message),
            ],
            if (rows.length > 3 ||
                (allowed && card.linked) ||
                open != null) ...[
              const SizedBox(height: 4),
              Wrap(
                spacing: 8,
                children: [
                  if (rows.length > 3)
                    TextButton.icon(
                      onPressed: () => setState(() => _expanded = !_expanded),
                      icon: Icon(
                        _expanded ? Icons.expand_less : Icons.expand_more,
                        size: 18,
                      ),
                      label: Text(
                        _expanded ? '收起' : '展开其余 ${rows.length - 3} 条',
                      ),
                    ),
                  if (allowed && card.linked)
                    TextButton.icon(
                      onPressed: _loading ? null : _refresh,
                      icon: const Icon(Icons.refresh, size: 18),
                      label: Text(_loading ? '正在复查…' : '刷新原事项'),
                    ),
                  if (open != null)
                    TextButton(onPressed: open, child: const Text('去原页查看')),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }
}
