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
      padding: const EdgeInsets.symmetric(vertical: 10),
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
            const SizedBox(height: 4),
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
