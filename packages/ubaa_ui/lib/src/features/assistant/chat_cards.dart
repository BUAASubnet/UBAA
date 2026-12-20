part of 'chat_task.dart';

final _when = DateFormat('yyyy-MM-dd HH:mm');
String _fetched(int ms) =>
    _when.format(campusDate(DateTime.fromMillisecondsSinceEpoch(ms)));
String _at(AgendaTime time) => _when.format(agendaValue(time)!);
String _timeRange(AgendaTime? start, AgendaTime? end) {
  if (start == null) return end == null ? '' : '截至 ${_at(end)}';
  final from = _at(start);
  if (end == null) return from;
  final to = _at(end);
  return '$from – ${from.substring(0, 10) == to.substring(0, 10) ? to.substring(11) : to}';
}

String _agendaDetails(AgendaContent item) => [
  item.title,
  if (item.due case final due?) '截止 ${_at(due)}',
  if (item.start != null) _timeRange(item.start, item.end),
  if (item.allDay) '全天',
  ?item.location,
  ?item.notes,
].join('\n');

String _rowDetails(AiTaskRow row, {bool loan = false}) => [
  ?row.subtitle,
  if (row.notArranged) '尚未排期',
  if (row.date != null && row.start == null)
    loan ? '应还 ${row.date}' : row.date!,
  if (row.start != null || row.end != null) _timeRange(row.start, row.end),
  if (row.remaining case final n?) '剩余续借 $n 次',
  if (row.badge case final badge?)
    badge
  else if (row.available case final available?)
    available ? '可预约' : '不可预约',
  ?row.restriction,
].join(' · ');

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
        _rowDetails(row, loan: loan),
      ].where((part) => part.isNotEmpty).join(' · '),
  ].join('\n');
}

Widget _inlineCard(
  String title,
  List<Widget> children, {
  Key? key,
  String Function()? summary,
}) => Card.outlined(
  key: key,
  margin: const EdgeInsets.only(bottom: 12),
  child: Padding(
    padding: const EdgeInsets.all(14),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                title,
                style: const TextStyle(fontWeight: FontWeight.w600),
              ),
            ),
            if (summary != null)
              ChatCopy(
                '卡片摘要',
                () => [title, summary()].where((s) => s.isNotEmpty).join('\n'),
              ),
          ],
        ),
        const SizedBox(height: 6),
        ...children,
      ],
    ),
  ),
);

Widget _rows(
  List<AiTaskRow> rows, {
  required bool loan,
  required AiTaskCoverage? coverage,
  VoidCallback? open,
  ValueChanged<AiRecordingPoint>? onRecording,
}) {
  if (rows.isEmpty) {
    return Text(_rowSummary(rows, loan, coverage));
  }
  Widget entry(AiTaskRow row) {
    final details = _rowDetails(row, loan: loan);
    return InkWell(
      onTap: open,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(row.title),
                  if (row.recording case final point?)
                    TextButton.icon(
                      onPressed: onRecording == null
                          ? null
                          : () => onRecording(point),
                      icon: const Icon(Icons.play_circle_outline),
                      label: Text(mediaClock(Duration(seconds: point.seconds))),
                    ),
                  if (details.isNotEmpty) Text(details),
                ],
              ),
            ),
            if (open != null) const Icon(Icons.chevron_right, size: 18),
          ],
        ),
      ),
    );
  }

  return Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      ...rows.take(3).map(entry),
      if (rows.length > 3)
        ExpansionTile(
          tilePadding: EdgeInsets.zero,
          title: Text('另有 ${rows.length - 3} 条'),
          children: rows.skip(3).map(entry).toList(),
        ),
    ],
  );
}
