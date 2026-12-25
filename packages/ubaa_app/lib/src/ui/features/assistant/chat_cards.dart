part of 'chat_task.dart';

final _when = DateFormat('MM-dd HH:mm');
String _fetched(int ms) =>
    _when.format(campusDate(DateTime.fromMillisecondsSinceEpoch(ms)));
String _at(AgendaTime time) => _when.format(agendaValue(time)!);
String _timeRange(AgendaTime? start, AgendaTime? end) {
  if (start == null) return end == null ? '' : '截至 ${_at(end)}';
  final from = _at(start);
  if (end == null) return from;
  final to = _at(end);
  return '$from–${from.substring(0, 5) == to.substring(0, 5) ? to.substring(6) : to}';
}

const _weekdays = ['', '周一', '周二', '周三', '周四', '周五', '周六', '周日'];

DateTime? _parseBeijingStamp(String? raw) {
  if (raw == null || raw.trim().isEmpty) return null;
  final normalized = raw.trim().replaceFirst(' ', 'T');
  return DateTime.tryParse(normalized);
}

String _formatDateLabel(DateTime dt) {
  final month = dt.month.toString().padLeft(2, '0');
  final day = dt.day.toString().padLeft(2, '0');
  final weekday = _weekdays[dt.weekday];
  return '$month-$day $weekday';
}

String _formatClock(DateTime dt) =>
    '${dt.hour.toString().padLeft(2, '0')}:${dt.minute.toString().padLeft(2, '0')}';

/// 将待办/日程提案格式化为人类可读的中文时间，绝不暴露原始 ISO 字符串。
String formatAgendaProposalTime(AiAgendaProposal proposal) {
  final start = _parseBeijingStamp(proposal.start);
  final end = _parseBeijingStamp(proposal.end);
  if (proposal.isTask) {
    if (start == null) return '';
    if (start.hour == 0 && start.minute == 0) {
      final prev = start.subtract(const Duration(days: 1));
      return '截止 ${_formatDateLabel(prev)} 24:00（${_formatDateLabel(start)} 00:00）';
    }
    return '截止 ${_formatDateLabel(start)} ${_formatClock(start)}';
  }
  if (proposal.allDay && start != null) {
    if (end != null) {
      final last = end.subtract(const Duration(days: 1));
      if (last.year == start.year &&
          last.month == start.month &&
          last.day == start.day) {
        return '${_formatDateLabel(start)} 全天';
      }
      return '${_formatDateLabel(start)} 至 ${_formatDateLabel(last)} 全天';
    }
    return '${_formatDateLabel(start)} 全天';
  }
  if (start == null) return '';
  if (end == null) return '${_formatDateLabel(start)} ${_formatClock(start)}';
  final sameDay =
      start.year == end.year &&
      start.month == end.month &&
      start.day == end.day;
  if (sameDay) {
    return '${_formatDateLabel(start)} ${_formatClock(start)}–${_formatClock(end)}';
  }
  return '${_formatDateLabel(start)} ${_formatClock(start)} 至 ${_formatDateLabel(end)} ${_formatClock(end)}';
}

String formatBeijingStamp(DateTime dt) {
  final y = dt.year.toString().padLeft(4, '0');
  final m = dt.month.toString().padLeft(2, '0');
  final d = dt.day.toString().padLeft(2, '0');
  final hh = dt.hour.toString().padLeft(2, '0');
  final mm = dt.minute.toString().padLeft(2, '0');
  final ss = dt.second.toString().padLeft(2, '0');
  return '$y-$m-${d}T$hh:$mm:$ss';
}

void showReadCardsSheet(
  BuildContext context,
  List<AiHistoryCard> cards, {
  required VoidCallback? Function(String) openOriginal,
  ValueChanged<AiRecordingPoint>? onRecording,
}) {
  if (cards.isEmpty) return;
  showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (sheetContext) {
      final theme = Theme.of(sheetContext);
      final colors = theme.colorScheme;
      final maxHeight = MediaQuery.of(sheetContext).size.height * 0.72;
      return SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: maxHeight),
          child: ListView(
            shrinkWrap: true,
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 20),
            children: [
              for (final card in cards) ...[
                Builder(
                  builder: (context) {
                    final (title, command) = _historyPage(card.kind);
                    final open = command == null ? null : openOriginal(command);
                    final loan = command == 'loans';
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Row(
                          children: [
                            Icon(
                              _domainIcon(card.kind),
                              size: 18,
                              color: colors.primary,
                            ),
                            const SizedBox(width: 6),
                            Expanded(
                              child: Wrap(
                                spacing: 6,
                                crossAxisAlignment: WrapCrossAlignment.center,
                                children: [
                                  Text(
                                    title,
                                    style: theme.textTheme.titleMedium
                                        ?.copyWith(fontWeight: FontWeight.w600),
                                  ),
                                  _tag(context, '${card.rows.length} 条'),
                                  if (card.coverage != null &&
                                      card.coverage != AiTaskCoverage.complete)
                                    _tag(context, _coverage(card.coverage!)),
                                ],
                              ),
                            ),
                            if (open != null)
                              TextButton(
                                onPressed: () {
                                  Navigator.pop(sheetContext);
                                  open();
                                },
                                child: const Text('去原页查看'),
                              ),
                          ],
                        ),
                        Text(
                          '获取于 ${_fetched(card.fetchedAtMs)}',
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: colors.onSurfaceVariant,
                          ),
                        ),
                        const SizedBox(height: 6),
                        if (card.rows.isEmpty)
                          Padding(
                            padding: const EdgeInsets.symmetric(vertical: 8),
                            child: Text(
                              _rowSummary(card.rows, loan, card.coverage),
                            ),
                          ),
                        for (final (idx, row) in card.rows.indexed) ...[
                          if (idx > 0)
                            Divider(
                              height: 1,
                              thickness: .6,
                              color: colors.outlineVariant.withValues(
                                alpha: .55,
                              ),
                            ),
                          _entry(
                            context,
                            row,
                            loan: loan,
                            open: open == null
                                ? null
                                : () {
                                    Navigator.pop(sheetContext);
                                    open();
                                  },
                            onRecording: onRecording == null
                                ? null
                                : (point) {
                                    Navigator.pop(sheetContext);
                                    onRecording(point);
                                  },
                          ),
                        ],
                        const SizedBox(height: 12),
                      ],
                    );
                  },
                ),
              ],
            ],
          ),
        ),
      );
    },
  );
}

String _agendaDetails(AgendaContent item) => [
  item.title,
  if (item.due case final due?) '截止 ${_at(due)}',
  if (item.start != null) _timeRange(item.start, item.end),
  if (item.allDay) '全天',
  ?item.location,
  ?item.notes,
].join('\n');

String? _badge(AiTaskRow row) => row.badge?.trim().isNotEmpty == true
    ? row.badge
    : switch (row.available) {
        true => '可预约',
        false => '不可预约',
        null => null,
      };

String _rowDetails(AiTaskRow row, {bool loan = false}) =>
    [
          _timeRange(row.start, row.end),
          ?row.subtitle,
          if (row.notArranged) '尚未排期',
          if (row.date case final date?
              when row.start == null && date.isNotEmpty)
            loan ? '应还 $date' : date,
          if (row.remaining case final count?) '剩余续借 $count 次',
          ?row.restriction,
        ]
        .where((part) => part.trim().isNotEmpty)
        .join(' · ')
        .replaceAllMapped(
          RegExp(r'(\d{4}-)?(\d\d-\d\d)T(\d\d:\d\d):\d\d'),
          (match) => '${match[2]} ${match[3]}',
        );

String _coverage(AiTaskCoverage status) => switch (status) {
  AiTaskCoverage.complete => '完整',
  AiTaskCoverage.partial => '仅部分数据',
  AiTaskCoverage.stale => '资料已过期',
  AiTaskCoverage.failed => '未能读取',
  AiTaskCoverage.unsupported => '当前条件下无法查询',
};

String _rowSummary(List<AiTaskRow> rows, bool loan, AiTaskCoverage? coverage) {
  if (rows.isEmpty) {
    return coverage == AiTaskCoverage.complete ? '本次没有匹配记录' : '暂无可核实的记录';
  }
  return [
    for (final row in rows)
      [
        row.title,
        ?_badge(row),
        _rowDetails(row, loan: loan),
      ].where((part) => part.isNotEmpty).join(' · '),
  ].join('\n');
}

Widget _tag(BuildContext context, String text) {
  final theme = Theme.of(context);
  final colors = theme.colorScheme;
  final (background, foreground) = switch (text) {
    '可预约' ||
    '有座' ||
    '进行中' ||
    '已预约' ||
    '审批通过' => (colors.primaryContainer, colors.onPrimaryContainer),
    '已逾期' ||
    '未能读取' ||
    '失败' ||
    '已驳回' => (colors.errorContainer, colors.onErrorContainer),
    _ => (colors.surfaceContainerHighest, colors.onSurfaceVariant),
  };
  return Container(
    padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
    decoration: BoxDecoration(
      color: background,
      borderRadius: BorderRadius.circular(12),
    ),
    child: Text(
      text,
      style: theme.textTheme.labelSmall?.copyWith(color: foreground),
    ),
  );
}

IconData _domainIcon(AiHistoryCardKind kind) => switch (kind) {
  AiHistoryCardKind.loans ||
  AiHistoryCardKind.renewed => Icons.local_library_outlined,
  AiHistoryCardKind.recording => Icons.play_circle_outline,
  AiHistoryCardKind.seats => Icons.chair_outlined,
  AiHistoryCardKind.venues ||
  AiHistoryCardKind.reserved ||
  AiHistoryCardKind.bookings => Icons.stadium_outlined,
  AiHistoryCardKind.operation => Icons.receipt_long_outlined,
  AiHistoryCardKind.classrooms => Icons.meeting_room_outlined,
  AiHistoryCardKind.assignments ||
  AiHistoryCardKind.todo ||
  AiHistoryCardKind.evaluations => Icons.checklist_rounded,
  AiHistoryCardKind.academic ||
  AiHistoryCardKind.boya ||
  AiHistoryCardKind.grades ||
  AiHistoryCardKind.exams => Icons.school_outlined,
  AiHistoryCardKind.event ||
  AiHistoryCardKind.schedule ||
  AiHistoryCardKind.busy ||
  AiHistoryCardKind.free => Icons.calendar_today_outlined,
};

Widget _entry(
  BuildContext context,
  AiTaskRow row, {
  required bool loan,
  VoidCallback? open,
  ValueChanged<AiRecordingPoint>? onRecording,
}) {
  final theme = Theme.of(context);
  final details = _rowDetails(row, loan: loan);
  return InkWell(
    onTap: open,
    child: Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  row.title,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              if (_badge(row) case final badge?)
                ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 110),
                  child: _tag(context, badge),
                ),
              if (open != null)
                Icon(
                  Icons.chevron_right,
                  size: 18,
                  color: theme.colorScheme.onSurfaceVariant,
                ),
            ],
          ),
          if (details.isNotEmpty) ...[
            const SizedBox(height: 3),
            Text(
              details,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ],
          if (row.recording case final point?)
            FilledButton.tonalIcon(
              style: FilledButton.styleFrom(
                visualDensity: VisualDensity.compact,
              ),
              onPressed: onRecording == null ? null : () => onRecording(point),
              icon: const Icon(Icons.play_arrow_rounded, size: 18),
              label: Text(mediaClock(Duration(seconds: point.seconds))),
            ),
        ],
      ),
    ),
  );
}
