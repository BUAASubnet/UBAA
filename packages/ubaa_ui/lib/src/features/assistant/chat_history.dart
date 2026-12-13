part of 'chat_task.dart';

(String, AiGuideCommand) _historyPage(AiHistoryCardKind kind) => switch (kind) {
  AiHistoryCardKind.renewed => ('续借回执', AiGuideCommand.loans),
  AiHistoryCardKind.reserved => ('预约回执', AiGuideCommand.venues),
  AiHistoryCardKind.todo => ('待办', AiGuideCommand.agenda),
  AiHistoryCardKind.event => ('日程', AiGuideCommand.agenda),
  AiHistoryCardKind.exams => _readPage(AiTaskRead.exams),
  AiHistoryCardKind.schedule => _readPage(AiTaskRead.schedule),
  AiHistoryCardKind.busy => _readPage(AiTaskRead.busy),
  AiHistoryCardKind.free => _readPage(AiTaskRead.free),
  AiHistoryCardKind.loans => _readPage(AiTaskRead.loans),
  AiHistoryCardKind.venues => _readPage(AiTaskRead.venues),
};

/// 保留原历史定位。刷新只更新当前页显示的资料，不把结果带回对话或办理入口。
class ChatHistoryCard extends StatefulWidget {
  const ChatHistoryCard({
    super.key,
    required this.card,
    required this.identity,
    required this.service,
    required this.profile,
    required this.openOriginal,
  });
  final AiHistoryCard card;
  final AiHistoryCardKey identity;
  final AiService service;
  final AiModelProfile? profile;
  final VoidCallback? Function(AiGuideCommand) openOriginal;

  @override
  State<ChatHistoryCard> createState() => _ChatHistoryCardState();
}

class _ChatHistoryCardState extends State<ChatHistoryCard>
    with AutomaticKeepAliveClientMixin {
  bool _loading = false;
  String? _message;
  AiTaskCard? _fresh;

  @override
  bool get wantKeepAlive => _loading || _fresh != null || _message != null;

  Future<void> _refresh({required bool linked}) async {
    final route = ModalRoute.of(context);
    final identity = widget.identity;
    final profile = widget.profile;
    final owner = widget.service;
    if (_loading ||
        profile == null ||
        owner is! AiHistoryActions ||
        route?.isCurrent != true) {
      return;
    }
    final actions = owner as AiHistoryActions;
    setState(() => _loading = true);
    updateKeepAlive();
    String? message;
    AiTaskCard? fresh;
    try {
      if (linked) {
        final item = await actions.recheckHistoryItem(
          identity,
          expectedProfile: profile,
        );
        message = '当前事项\n${_agendaDetails(item.content)}';
      } else {
        fresh = await actions.refreshHistoryCard(
          identity,
          expectedProfile: profile,
        );
      }
    } on AiException catch (error) {
      message = error.message;
    } on Object {
      message = linked ? '未能复查原事项，请在日程中查看。' : '刷新失败，已保留上次结果。';
    }
    if (!mounted) return;
    setState(() {
      _loading = false;
      if (route?.isCurrent == true &&
          identity == widget.identity &&
          identical(owner, widget.service) &&
          identical(profile, widget.profile)) {
        if (fresh != null) _fresh = fresh;
        _message = message;
      }
    });
    updateKeepAlive();
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final card = widget.card;
    final fresh = _fresh;
    final time = fresh == null ? card.fetchedAtMs : fresh.fetchedAtMs;
    final status = fresh?.coverage ?? card.coverage;
    final (title, command) = _historyPage(card.kind);
    final open = widget.openOriginal(command);
    final allowed =
        widget.service is AiHistoryActions && widget.profile != null;
    final source = [
      if (time != null) '获取于 ${_fetched(time)}',
      if (status != null) _coverage(status),
      if (fresh?.resolvedRoute case final route?) route.label,
    ].join(' · ');
    final rows = fresh?.rows ?? card.rows;
    final loan = command == AiGuideCommand.loans;
    return _inlineCard('${fresh == null ? '历史记录' : '刷新结果'} · $title', [
      Text(source),
      if (fresh != null && fresh.sources.isNotEmpty)
        Text(fresh.sources.map(_source).join('\n')),
      _rows(rows, coverage: status, loan: loan, open: open),
      if (_message case final message?) Text(message),
      Wrap(
        spacing: 8,
        children: [
          if (allowed && card.refreshable)
            TextButton.icon(
              onPressed: _loading ? null : () => _refresh(linked: false),
              icon: const Icon(Icons.refresh, size: 18),
              label: Text(_loading ? '正在刷新…' : '刷新'),
            ),
          if (allowed && card.linked)
            TextButton.icon(
              onPressed: _loading ? null : () => _refresh(linked: true),
              icon: const Icon(Icons.refresh, size: 18),
              label: Text(_loading ? '正在复查…' : '刷新原事项'),
            ),
          if (open != null)
            TextButton(onPressed: open, child: const Text('去原页查看')),
        ],
      ),
    ], summary: () => [source, _rowSummary(rows, loan, status)].join('\n'));
  }
}
